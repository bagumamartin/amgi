import AmgiAppCore
import AmgiEmbeddings
import AmgiAppShared
import AmgiCardWeb
import AmgiReviewCore
import AnkiBackend
import AnkiClients
import AnkiKit
import AnkiProtoBridge
import AnkiServices
import Dependencies
import Foundation

/// One line of what the assistant actually did, written by Swift from the
/// real result — never by the model. The chat shows these verbatim, so a
/// reply can't claim a save that didn't happen. The lines are generated from
/// the typed ``AssistantToolOutcome`` of the tool call that produced them.
struct AssistantStep: Codable, Hashable, Identifiable, Sendable {
    enum State: String, Codable, Sendable { case running, done, failed, declined }
    /// A tool's activity line, or the model's own words between tool calls
    /// ("Let me look that up…"). Both belong to the collapsed trace, never
    /// to the reply. Optional so chats saved before it decode as `.tool`.
    enum Kind: String, Codable, Sendable { case tool, narration }
    var id = UUID()
    var icon: String
    var text: String
    var state: State
    var kind: Kind? = nil

    var isNarration: Bool { kind == .narration }
}

/// Cards the model proposed, held for the user to edit before anything is
/// written.
struct FlashcardDraft: Identifiable, Sendable {
    struct Card: Identifiable, Hashable, Sendable {
        var id = UUID()
        var front: String
        var back: String
        var included = true
    }
    struct Deck: Identifiable, Hashable, Sendable {
        let id: Int64
        let name: String
    }
    let id = UUID()
    var cards: [Card]
    var deckID: Int64
    let decks: [Deck]
    let notetypeName: String
    var includedCount: Int { cards.filter { $0.included && !$0.front.isBlank }.count }
}

/// Field-level corrections to the note the chat is about, held for review.
struct NoteFixDraft: Identifiable, Sendable {
    struct Field: Identifiable, Hashable, Sendable {
        let id: Int
        let name: String
        let before: String
        var after: String
        var included = true
    }
    let id = UUID()
    let noteID: Int64
    var fields: [Field]
    var changedCount: Int { fields.filter { $0.included && $0.after != $0.before }.count }
}

/// The chat's context and the device-side half of the assistant's tools:
/// resolving what a chip points at, retrieval over cards and books, opening
/// screens, and the review-sheet flows. The model-facing tool list is
/// generated from the core's manifest plus ``DeviceTools``; only the
/// device-only tools run through this class.
///
/// The previous design handed a ~3B on-device model raw IDs to carry across a
/// four-call chain (list decks → list note types → read fields → add). It
/// misfired on greetings and reported saves that had been rejected.
@MainActor
final class AssistantToolbox {
    let profile: ProfileContext
    /// What the chat is about. The first card-like context is the one
    /// "fix this card" edits; the first deck is where new cards go.
    var contexts: [AssistantContext]
    var noteID: Int64? { contexts.first { $0.type == .note || $0.type == .review }?.noteID }
    var deckID: Int64? { contexts.first { $0.type == .deck }?.deckID ?? contexts.lazy.compactMap(\.deckID).first }
    /// Inserts or replaces a step (matched by id) on the turn in progress.
    var report: (AssistantStep) -> Void = { _ in }
    /// Presents the draft and resumes with the user's edits, or `nil` when
    /// they decline.
    var review: (FlashcardDraft) async -> FlashcardDraft? = { _ in nil }
    var reviewFix: (NoteFixDraft) async -> NoteFixDraft? = { _ in nil }
    /// Called after the chat's note was edited, so a screen showing it
    /// (Review) can re-render.
    var noteSaved: () -> Void = {}
    var open: (AssistantRoute) -> Void = { _ in }
    /// Sources found during the turn in progress.
    var sources: [AssistantSource] = []
    /// Whether the turn runs on a cloud model, which gets more retrieval.
    var isCloud = false
    /// Which media that model reads; viewCardMedia is offered when any.
    var takesImages = false
    var takesPDFs = false
    var takesAudio = false
    var takesAnyMedia: Bool { takesImages || takesPDFs || takesAudio }
    /// The active collection's media folder.
    var mediaRoot: () -> URL? = { nil }
    /// Set when the turn in progress saved something — the head celebrates.
    var savedCount = 0
    /// The capability tier tool calls run at (`write`, or `full` when the
    /// user enables it in Settings › AI Assistant).
    var tier: AgentToolTier = .write
    /// Calls the tools service (service 201). Wired by the engine; device
    /// write flows commit their changes through here.
    var callCoreTool: @Sendable (AgentToolCallRequest) async throws -> AgentToolCallResponse = { _ in
        throw AgentToolError.unavailable
    }
    /// The user said no to cards in this turn. Small models re-propose after
    /// a refusal; one "no" per turn is final.
    private var declinedThisTurn = false

    @Dependency(\.deckClient) private var decks
    @Dependency(\.noteClient) private var notes
    @Dependency(\.notetypesClient) private var notetypes
    @Dependency(\.collectionStore) private var store
    @Dependency(\.ankiBackend) private var backend

    init(profile: ProfileContext, contexts: [AssistantContext]) {
        self.profile = profile
        self.contexts = contexts
    }

    func beginTurn() {
        sources = []
        savedCount = 0
        declinedThisTurn = false
    }

    // MARK: Find notes

    /// Retrieval reach for a turn. Cloud models get more, longer excerpts;
    /// the on-device model's window is ~4k tokens.
    private var hitLimit: Int { isCloud ? 8 : 5 }
    private var excerptLength: Int { isCloud ? 1200 : 320 }

    /// The book a reader chip points at, if any.
    var readerBookID: String? {
        for context in contexts {
            guard let id = context.sourceID else { continue }
            switch context.type {
            case .book, .passage: return id
            case .chapter, .page: return id.split(separator: "#", maxSplits: 1).first.map(String.init) ?? id
            default: continue
            }
        }
        return nil
    }

    /// What `scope` means for the chat's chips. "auto" searches the attached
    /// book or deck when there is one, else everything.
    private func retrievalFilter(_ scope: String?) async throws -> (RetrievalFilter, grouped: Bool, label: String?) {
        switch scope?.lowercased() ?? "auto" {
        case "collection", "everything", "all": return (.all, true, nil)
        case "cards", "notes": return (RetrievalFilter(sourcePrefixes: ["note:"]), true, nil)
        case "books", "library": return (RetrievalFilter(sourcePrefixes: ["book:"]), false, nil)
        default:
            if let bookID = readerBookID {
                let title = contexts.first { $0.type == .book }?.title ?? contexts.first { $0.subtitle.isEmpty == false && $0.type != .deck }?.subtitle
                return (RetrievalFilter(sourcePrefixes: [CollectionRetrievalCoordinator.bookSource(bookID)]), false, title)
            }
            if let deck = contexts.first(where: { $0.type == .deck }), let id = deck.deckID {
                let notes = try await noteSources(inDeck: id)
                return (RetrievalFilter(sources: notes), true, deck.title)
            }
            return (.all, true, nil)
        }
    }

    /// The deck's notes, children included, as index sources. `did:` alone
    /// matches the deck without its subdecks.
    private func noteSources(inDeck id: Int64) async throws -> Set<String> {
        let all = try await decks.fetchAll()
        guard let name = all.first(where: { $0.id.rawValue == id })?.name else { return [] }
        let ids = all.filter { $0.name == name || $0.name.hasPrefix(name + "::") }.map { String($0.id.rawValue) }
        let notes = try await self.notes.searchIds("did:" + ids.joined(separator: ","), nil)
        return Set(notes.map { CollectionRetrievalCoordinator.noteSource($0.rawValue) })
    }

    private func source(from hit: RetrievalHit) -> AssistantSource { source(from: hit.segment) }
    private func source(from segment: RetrievalSegment) -> AssistantSource {
        AssistantSource(
            id: segment.id, sourceID: segment.sourceID, title: segment.title,
            excerpt: String(segment.text.prefix(4000)), anchor: segment.anchor,
            url: segment.sourceURL, modality: segment.modality.rawValue
        )
    }

    private func listing(_ found: [AssistantSource]) -> String {
        found.enumerated().map { index, source in
            let place = Self.place(source.anchor).map { " (\($0))" } ?? ""
            return "[\(index + 1)] \(source.title)\(place): \(source.excerpt.prefix(excerptLength))"
        }.joined(separator: "\n")
    }

    private func hitsPayload(_ found: [AssistantSource]) -> JSONValue {
        .array(found.map { source in
            [
                "title": .string(source.title),
                "excerpt": .string(source.excerpt),
                "source": .string(source.sourceID),
            ]
        })
    }

    /// A reader-facing location for an index anchor, when it has one.
    private static func place(_ anchor: String) -> String? {
        let parts = anchor.split(separator: ":")
        guard parts.count >= 2, parts[0] == "page" else { return nil }
        return "page \(parts[1])"
    }

    func findNotes(_ question: String, scope: String? = nil) async -> AssistantToolOutcome {
        var step = AssistantStep(icon: "magnifyingglass", text: L10n.text("Searching your notes"), state: .running)
        report(step)
        do {
            try checkProfile()
            guard ReviewSessionActivity.shared.beginExternalRead() else { throw CancellationError() }
            defer { ReviewSessionActivity.shared.endExternalRead() }
            let (filter, grouped, label) = try await retrievalFilter(scope)
            if let label { step.text = L10n.text("Searching \(label)"); report(step) }
            let hits = try await CollectionRetrievalCoordinator.shared.search(question, limit: hitLimit, filter: filter, groupBySource: grouped)
            let found = hits.map { source(from: $0) }
            sources.append(contentsOf: found)
            step.text = found.isEmpty ? L10n.text("No matching notes") : L10n.text("Found \(found.count) related notes")
            step.state = .done
            report(step)
            let text = found.isEmpty
                ? "No results: nothing in the collection matches. Say so plainly."
                : listing(found)
            return AssistantToolOutcome(
                kind: .ok, tool: "findNotes", text: text,
                structured: ["hits": hitsPayload(found)], icon: "magnifyingglass"
            )
        } catch {
            return fail(&step, error, tool: "findNotes", icon: "magnifyingglass")
        }
    }

    // MARK: Related cards

    /// Cards closest in meaning to the attached card — or to `text`, or to
    /// the attached passage. For connecting ideas and spotting duplicates.
    func relatedCards(_ text: String?) async -> AssistantToolOutcome {
        var step = AssistantStep(icon: "point.3.connected.trianglepath.dotted", text: L10n.text("Finding related cards"), state: .running)
        report(step)
        do {
            try checkProfile()
            guard ReviewSessionActivity.shared.beginExternalRead() else { throw CancellationError() }
            defer { ReviewSessionActivity.shared.endExternalRead() }
            let cardsOnly = RetrievalFilter(sourcePrefixes: ["note:"])
            let wanted = text?.trimmed ?? ""
            var hits: [RetrievalHit] = []
            if wanted.isEmpty, let id = noteID {
                hits = try await CollectionRetrievalCoordinator.shared.related(toNote: id, limit: hitLimit, filter: cardsOnly)
            }
            if hits.isEmpty {
                let query = wanted.isEmpty ? (contexts.first { !$0.reference.isEmpty && $0.type != .collection && $0.type != .deck }?.reference ?? "") : wanted
                guard !query.isEmpty else {
                    throw AgentToolError.invalidInput(field: "text", reason: "attach a card or passage, or say what to compare")
                }
                var filter = cardsOnly
                if wanted.isEmpty, let id = noteID { filter.excludedSources.insert(CollectionRetrievalCoordinator.noteSource(id)) }
                hits = try await CollectionRetrievalCoordinator.shared.search(String(query.prefix(1500)), limit: hitLimit, filter: filter)
            }
            let found = hits.map { source(from: $0) }
            sources.append(contentsOf: found)
            step.text = found.isEmpty ? L10n.text("No related cards") : L10n.text("Found \(found.count) related cards")
            step.state = .done
            report(step)
            let text = found.isEmpty
                ? "No results: no other card is related. Say so plainly."
                : "Most similar first. Near-identical wording means a likely duplicate.\n" + listing(found)
            return AssistantToolOutcome(
                kind: .ok, tool: "relatedCards", text: text,
                structured: ["hits": hitsPayload(found)],
                icon: "point.3.connected.trianglepath.dotted"
            )
        } catch {
            return fail(&step, error, tool: "relatedCards", icon: "point.3.connected.trianglepath.dotted")
        }
    }

    // MARK: Gaps

    /// Index segments the attached chapter, page or book is made of.
    private var readerTarget: RetrievalFilter? {
        for context in contexts {
            guard let id = context.sourceID else { continue }
            let parts = id.split(separator: "#", maxSplits: 1).map(String.init)
            let book = CollectionRetrievalCoordinator.bookSource(parts[0])
            switch context.type {
            case .chapter where parts.count == 2:
                return RetrievalFilter(idPrefixes: ["\(book):chapter:\(parts[1]):passage:"])
            case .page where parts.count == 2 && parts[1].hasPrefix("p"):
                guard let page = Int(parts[1].dropFirst()) else { continue }
                return RetrievalFilter(idPrefixes: ["\(book):page:\(page - 1):text:"])
            case .book, .passage:
                return RetrievalFilter(idPrefixes: ["\(book):"])
            default: continue
            }
        }
        return nil
    }

    /// The parts of the attached reading that no card resembles yet.
    func findGaps() async -> AssistantToolOutcome {
        var step = AssistantStep(icon: "rectangle.dashed", text: L10n.text("Checking what your cards cover"), state: .running)
        report(step)
        do {
            try checkProfile()
            guard let target = readerTarget else {
                throw AgentToolError.invalidInput(field: "context", reason: "open a chapter, page or book first")
            }
            guard ReviewSessionActivity.shared.beginExternalRead() else { throw CancellationError() }
            defer { ReviewSessionActivity.shared.endExternalRead() }
            let gaps = try await CollectionRetrievalCoordinator.shared.uncovered(target, limit: isCloud ? 8 : 4)
            let found = gaps.map { source(from: $0.segment) }
            sources.append(contentsOf: found)
            step.text = found.isEmpty ? L10n.text("This reading isn't indexed yet") : L10n.text("Found \(found.count) uncovered passages")
            step.state = found.isEmpty ? .failed : .done
            report(step)
            guard !found.isEmpty else {
                return AssistantToolOutcome(
                    kind: .ok, tool: "findGaps",
                    text: "No results: this reading has not been indexed yet. Tell the user it will be searchable once indexing in Settings › AI Assistant finishes.",
                    structured: ["gaps": []], icon: "rectangle.dashed"
                )
            }
            let lines: [String] = gaps.indices.map { index in
                let similarity = String(format: "%.2f", gaps[index].nearest)
                return "[\(index + 1)] closest card similarity \(similarity): \(found[index].excerpt.prefix(excerptLength))"
            }
            return AssistantToolOutcome(
                kind: .ok, tool: "findGaps",
                text: "Passages least covered by the user's cards, least first. Similarity below about 0.5 usually means no card covers it.\n" + lines.joined(separator: "\n"),
                structured: ["gaps": hitsPayload(found)], icon: "rectangle.dashed"
            )
        } catch {
            return fail(&step, error, tool: "findGaps", icon: "rectangle.dashed")
        }
    }

    // MARK: Book passages

    /// For a cloud turn about a whole book (a chip that carries none of its
    /// text — the reader's or the detail page's): the passages of that book closest to the prompt, as reference
    /// material. Quiet — the model sees them as context, the chat as sources.
    func bookPassages(for prompt: String) async -> [AssistantContext] {
        guard isCloud, let book = contexts.first(where: { $0.type == .book }), let id = book.sourceID,
              (try? checkProfile()) != nil, ReviewSessionActivity.shared.beginExternalRead() else { return [] }
        defer { ReviewSessionActivity.shared.endExternalRead() }
        let filter = RetrievalFilter(sourcePrefixes: [CollectionRetrievalCoordinator.bookSource(id)])
        guard let hits = try? await CollectionRetrievalCoordinator.shared.search(prompt, limit: 6, filter: filter, groupBySource: false), !hits.isEmpty else { return [] }
        sources.append(contentsOf: hits.map { source(from: $0) })
        return hits.map { hit in
            AssistantContext(
                title: L10n.text("Excerpt from \(book.title)"), reference: String(hit.segment.text.prefix(2400)),
                kind: AssistantContext.Kind.passage.rawValue, subtitle: Self.place(hit.segment.anchor) ?? book.title, sourceID: hit.segment.id
            )
        }
    }

    // MARK: Make flashcards

    /// The cards the model proposed, reviewed by the user, then committed
    /// through the core's `add_note` tool: plan each note (the core's
    /// proposal), then commit with the plan token.
    func makeFlashcards(_ proposed: [(front: String, back: String)], deckHint: String?) async -> AssistantToolOutcome {
        let icon = "rectangle.stack.badge.plus"
        guard !declinedThisTurn else {
            return .init(
                kind: .declined, tool: "makeFlashcards",
                text: L10n.text("You already declined cards in this message. Do not propose cards again."),
                icon: icon
            )
        }
        var step = AssistantStep(icon: icon, text: L10n.text("Drafting \(proposed.count) cards"), state: .running)
        report(step)
        do {
            try checkProfile()
            let cards = proposed
                .map { FlashcardDraft.Card(front: $0.front.trimmed, back: $0.back.trimmed) }
                .filter { !$0.front.isBlank }
            guard !cards.isEmpty else {
                throw AgentToolError.invalidInput(field: "cards", reason: "no card text was given")
            }
            let allDecks = try await decks.fetchAll()
                .map { FlashcardDraft.Deck(id: $0.id.rawValue, name: $0.name) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            guard !allDecks.isEmpty else {
                throw AgentToolError.invalidInput(field: "deck", reason: "create a deck first")
            }
            let deckID = resolveDeck(hint: deckHint, in: allDecks)
            let (notetypeID, notetypeName, fieldNames) = try await basicNotetype()

            step.text = L10n.text("Waiting for you to review \(cards.count) cards")
            report(step)
            let draft = FlashcardDraft(cards: cards, deckID: deckID, decks: allDecks, notetypeName: notetypeName)
            guard let approved = await review(draft) else {
                step.text = L10n.text("You chose not to add these cards")
                step.state = .declined
                report(step)
                declinedThisTurn = true
                return .init(
                    kind: .declined, tool: "makeFlashcards",
                    text: L10n.text("The user chose not to add the cards. Nothing was saved."),
                    icon: icon
                )
            }
            let keep = approved.cards.filter { $0.included && !$0.front.isBlank }
            guard !keep.isEmpty else {
                step.text = L10n.text("No cards were selected")
                step.state = .declined
                report(step)
                declinedThisTurn = true
                return .init(
                    kind: .declined, tool: "makeFlashcards",
                    text: L10n.text("The user removed every card. Nothing was saved."),
                    icon: icon
                )
            }
            try checkProfile()
            // New notes never touch the card under review, so this runs
            // during a review too, serialized with its answers.
            guard ReviewSessionActivity.shared.beginMutation() else {
                throw AgentToolError.unavailable
            }
            defer { ReviewSessionActivity.shared.endMutation() }
            let deckName = allDecks.first { $0.id == approved.deckID }?.name ?? ""
            var saved = 0
            var lastError: (any Error)?
            for card in keep {
                do {
                    var fields: [String: ToolJSON] = [:]
                    for (index, name) in fieldNames.enumerated() {
                        let value = index == 0 ? card.front : (index == 1 ? card.back : "")
                        fields[name] = .string(value)
                    }
                    let args: ToolJSON = [
                        "deck": .string(deckName),
                        "notetype": .string(notetypeName),
                        "fields": .object(fields),
                    ]
                    let plan = try await callCoreTool(.init(tool: "add_note", args: args, tier: tier))
                    guard let token = plan.planToken else {
                        throw AgentToolError.engine(code: "no_plan_token", message: plan.text)
                    }
                    _ = try await callCoreTool(.init(tool: "add_note", args: args, tier: tier, commit: true, planToken: token))
                    saved += 1
                } catch {
                    lastError = error
                    break
                }
            }
            guard saved > 0 else { throw lastError ?? AgentToolError.unavailable }
            store.apply(CollectionChanges(card: true, note: true, studyQueues: true))
            savedCount += saved
            step.text = L10n.text("Added \(saved) cards to \(deckName)")
            step.state = .done
            report(step)
            return .init(
                kind: .committed, tool: "makeFlashcards",
                text: L10n.text("\(saved) cards were added to the deck \"\(deckName)\"."),
                structured: ["saved": .number(Double(saved)), "deck": .string(deckName)],
                icon: icon
            )
        } catch {
            return fail(&step, error, tool: "makeFlashcards", icon: icon)
        }
    }

    // MARK: Card media

    /// Loads the media a note's fields reference — images, audio, PDFs —
    /// so the model can see or hear them. Text tools only ever return the
    /// `<img src>` / `[sound:…]` filename. Kinds the model doesn't take are
    /// reported, not sent.
    func viewCardMedia(noteID: Int64?, filenames: [String] = []) async -> AssistantToolOutcome {
        let tool = "viewCardMedia"
        let icon = "photo.on.rectangle"
        if !filenames.isEmpty {
            var references: [(source: String, kind: AssistantAttachment.Kind)] = []
            var skipped: [String] = []
            for name in filenames {
                if let kind = AssistantCardMedia.kind(ofFilename: name) {
                    references.append((name, kind))
                } else {
                    skipped.append("\(name): not an image, audio file or PDF.")
                }
            }
            let accepts: [AssistantAttachment.Kind: Bool] = [.image: takesImages, .pdf: takesPDFs, .audio: takesAudio]
            let (files, notes) = await Self.loadMedia(references, root: mediaRoot(), accepts: accepts)
            let left = skipped + notes
            var text = files.isEmpty
                ? "None of those files could be attached."
                : "Attached right after these tool results: " + files.map { "\($0.kind.rawValue) \($0.name)" }.joined(separator: ", ") + "."
            if !left.isEmpty { text += " " + left.joined(separator: " ") }
            return .init(
                kind: files.isEmpty ? .failed : .ok, tool: tool,
                text: text,
                structured: [
                    "attached": .array(files.map { ["name": .string($0.name), "kind": .string($0.kind.rawValue)] }),
                    "not_attached": .array(left.map { .string($0) }),
                ],
                error: files.isEmpty ? .unavailable : nil,
                icon: icon,
                images: files
            )
        }
        guard let id = noteID ?? self.noteID else {
            return .init(kind: .failed, tool: tool, error: .invalidInput(field: "note_id", reason: "Give the id of the note whose media to view."), icon: icon)
        }
        guard let note = try? await notes.fetch(NoteID(id)) else {
            return .init(kind: .failed, tool: tool, error: .notFound, icon: icon)
        }
        let references = note.flds.components(separatedBy: "\u{1f}").flatMap { AssistantCardMedia.mediaReferences(in: $0) }
        guard !references.isEmpty else {
            return .init(kind: .ok, tool: tool, text: "Note \(id) has no images, audio or PDFs in its fields.", icon: icon)
        }
        let root = mediaRoot()
        let accepts: [AssistantAttachment.Kind: Bool] = [.image: takesImages, .pdf: takesPDFs, .audio: takesAudio]
        let (files, notes) = await Self.loadMedia(references, root: root, accepts: accepts)
        var text = files.isEmpty
            ? "None of note \(id)'s media could be attached."
            : "Attached from note \(id), right after these tool results: " + files.map { "\($0.kind.rawValue) \($0.name)" }.joined(separator: ", ") + "."
        if !notes.isEmpty { text += " " + notes.joined(separator: " ") }
        return .init(
            kind: files.isEmpty ? .failed : .ok, tool: tool,
            text: text,
            structured: [
                "note_id": .number(Double(id)),
                "attached": .array(files.map { ["name": .string($0.name), "kind": .string($0.kind.rawValue)] }),
                "not_attached": .array(notes.map { .string($0) }),
            ],
            error: files.isEmpty ? .unavailable : nil,
            icon: icon,
            images: files
        )
    }

    @concurrent private static func loadMedia(
        _ references: [(source: String, kind: AssistantAttachment.Kind)],
        root: URL?, accepts: [AssistantAttachment.Kind: Bool]
    ) async -> ([AssistantAttachment], [String]) {
        var files: [AssistantAttachment] = []
        var notes: [String] = []
        for (source, kind) in references {
            guard accepts[kind] == true else {
                notes.append("\(source): this model doesn't take \(kind.rawValue).")
                continue
            }
            guard files.count < AssistantAttachment.limit else {
                notes.append("\(source): not attached; at most \(AssistantAttachment.limit) files per call.")
                continue
            }
            guard let file = AssistantCardMedia.localFile(source, mediaRoot: root),
                  FileManager.default.fileExists(atPath: file.path) else {
                notes.append("\(source): not in this device's media folder (missing, or not synced yet).")
                continue
            }
            do {
                switch kind {
                case .image: files.append(try AssistantAttachment.image(Data(contentsOf: file), name: source))
                case .pdf: files.append(try AssistantAttachment.pdf(Data(contentsOf: file), name: source))
                case .audio: files.append(try AssistantAttachment.audio(at: file, name: source))
                }
            } catch {
                notes.append("\(source): couldn't be read as \(kind.rawValue) (unsupported format or too large).")
            }
        }
        return (files, notes)
    }

    // MARK: Fix this card

    // MARK: Context

    /// Fills in what a context only names: a card's fields and a readable
    /// title, a deck's workload, the collection's decks. Quiet — no steps.
    func resolve(_ context: AssistantContext) async -> AssistantContext {
        var resolved = context
        switch context.type {
        case .note, .review:
            guard let id = context.noteID, let note = try? await notes.fetch(NoteID(id)),
                  let type = try? await notetypes.get(note.mid) else { return context }
            let values = note.flds.components(separatedBy: "\u{1f}")
            let fields = values.map { AssistantCardMedia.field($0) }
            resolved.imageSources = fields.flatMap(\.sources)
            resolved.reference = zip(type.fields.map(\.name), fields)
                .map { "\($0): \(String($1.text.prefix(1200)))" }
                .joined(separator: "\n")
            let front = values.first.map { CardText.plainText($0).trimmed } ?? ""
            if !front.isEmpty {
                resolved.title = String(front.prefix(60)) + (front.count > 60 ? "…" : "")
            }
            let resolvedDeck = await deckName(context.deckID ?? 0)
            let formattedDeck = (resolvedDeck.flatMap { $0.isEmpty ? nil : AssistantContext.formattedDeckPath($0) })
                ?? (context.subtitle.isEmpty ? nil : AssistantContext.formattedDeckPath(context.subtitle))
            resolved.subtitle = formattedDeck ?? (context.type == .review ? "" : type.name)
        case .deck:
            guard let id = context.deckID, let tree = try? await decks.fetchTree(),
                  let node = Self.flatten(tree).first(where: { $0.id.rawValue == id }) else { return context }
            let lines = Self.flatten([node]).prefix(20).map { "\($0.fullName): \($0.counts.newCount) new, \($0.counts.learnCount) learning, \($0.counts.reviewCount) to review" }
            resolved.reference = "Deck \(node.fullName). Due today:\n" + lines.joined(separator: "\n")
        case .collection:
            guard let tree = try? await decks.fetchTree() else { return context }
            let all = Self.flatten(tree)
            let lines = all.prefix(30).map { "\($0.fullName): \($0.counts.newCount) new, \($0.counts.learnCount) learning, \($0.counts.reviewCount) to review" }
            resolved.reference = "The user's flashcard collection has \(all.count) decks. Due today:\n" + lines.joined(separator: "\n")
            resolved.subtitle = all.count == 1 ? L10n.text("1 deck") : L10n.text("\(all.count) decks")
        case .library, .today:
            guard let tree = try? await decks.fetchTree() else { return context }
            let all = Self.flatten(tree)
            let total = tree.reduce(0) { $0 + $1.counts.newCount + $1.counts.learnCount + $1.counts.reviewCount }
            if context.type == .library {
                let lines = all.prefix(40).map { "\($0.fullName): \($0.counts.newCount) new, \($0.counts.learnCount) learning, \($0.counts.reviewCount) to review" }
                resolved.reference = "The user is on their Library screen: the list of all \(all.count) decks. Due today, \(total) cards:\n" + lines.joined(separator: "\n")
                let decks = all.count == 1 ? L10n.text("1 deck") : L10n.text("\(all.count) decks")
                resolved.subtitle = total == 0 ? decks : L10n.text("\(decks) · \(total) due")
            } else {
                let due = all.filter { $0.counts.newCount + $0.counts.learnCount + $0.counts.reviewCount > 0 && $0.children.isEmpty }
                let lines = due.prefix(30).map { "\($0.fullName): \($0.counts.newCount) new, \($0.counts.learnCount) learning, \($0.counts.reviewCount) to review" }
                resolved.reference = "The user is on their Study screen, looking at today's queue: \(total) cards due" + (lines.isEmpty ? "." : " across these decks:\n" + lines.joined(separator: "\n"))
                resolved.subtitle = total == 0 ? L10n.text("All caught up") : L10n.text("\(total) due today")
            }
        case .book, .chapter, .page, .passage, .stats, .search, .shelf:
            break
        }
        return resolved
    }

    /// Every deck, for the context picker.
    // MARK: Where the user is

    /// What the model needs to resolve "today", "this deck", "this
    /// subdeck", "this session" whether or not a chip is attached: the time,
    /// the screen, the live review session, and the deck tree around the
    /// deck in focus (its parents, siblings and subdecks). Built fresh for
    /// every message. `compact` keeps it within Apple's small window.
    func ambient(screen: [AssistantContext], compact: Bool) async -> String {
        var lines: [String] = []
        let now = Date()
        let zone = TimeZone.current
        let stamp = now.formatted(Date.FormatStyle(date: .complete, time: .shortened).locale(Locale(identifier: "en_GB")))
        let offset = zone.secondsFromGMT(for: now) / 3600
        lines.append("Now: \(stamp), time zone \(zone.identifier) (UTC\(offset >= 0 ? "+" : "")\(offset)). \"Today\" for due cards and reviews is the study day, which starts at the collection's rollover hour (4 am unless the user changed it).")

        let screenLines = screen.map(Self.screenLine).filter { !$0.isEmpty }
        lines.append("On screen: " + (screenLines.isEmpty ? "nothing specific" : screenLines.joined(separator: "; ")))

        let snapshot = ReviewContextTool.snapshot(for: profile)
        let tree = (try? await decks.fetchTree()) ?? []
        let all = Self.flatten(tree)
        func name(_ id: Int64?) -> String? { id.flatMap { id in all.first { $0.id.rawValue == id }?.fullName } }
        if let snapshot, !snapshot.isFinished || screen.contains(where: { $0.type == .review }) {
            lines.append("Live review session:\n" + ReviewContextTool.summary(
                snapshot, currentDeckName: name(snapshot.currentDeckId), answers: compact ? 0 : 10
            ))
        }

        // The deck in focus: the one on screen, else the reviewed card's own
        // deck, else the review's scope.
        let focusID = screen.first(where: { $0.type == .deck })?.deckID
            ?? (screen.contains { $0.type == .review } ? (snapshot?.currentDeckId ?? snapshot?.deckId) : nil)
            ?? screen.first(where: { $0.type == .stats })?.deckID
        if let focusID, focusID != 0, let path = Self.path(to: focusID, in: tree) {
            lines.append(Self.treeAround(path, compact: compact))
        } else if !tree.isEmpty {
            let shown = tree.prefix(compact ? 10 : 40)
            lines.append("Top-level decks (due today: new/learning/review):\n" + shown.map { "- \($0.name) (\(Self.counts($0)))" }.joined(separator: "\n")
                + (tree.count > shown.count ? "\n- … \(tree.count - shown.count) more" : ""))
        }
        return lines.joined(separator: "\n")
    }

    private static func screenLine(_ context: AssistantContext) -> String {
        let place = context.subtitle.isEmpty ? "" : " (\(context.subtitle))"
        switch context.type {
        case .deck: return "the deck \"\(context.title)\"\(place)"
        case .review: return "reviewing a card\(place)"
        case .note: return "the note \"\(context.title)\" open in the browser"
        case .collection, .library: return "the Library (all decks)"
        case .today: return "the Study screen (what is due today)"
        case .stats: return "Statistics\(place)"
        case .search: return "a search for \(context.title)"
        case .shelf: return "the reading shelf"
        case .book, .chapter, .page, .passage: return "reading: \(context.title)\(place)"
        }
    }

    private static func counts(_ node: DeckTreeNode) -> String {
        "\(node.counts.newCount)/\(node.counts.learnCount)/\(node.counts.reviewCount)"
    }

    /// Root-to-deck chain of nodes.
    static func path(to id: Int64, in nodes: [DeckTreeNode]) -> [DeckTreeNode]? {
        for node in nodes {
            if node.id.rawValue == id { return [node] }
            if let rest = path(to: id, in: node.children) { return [node] + rest }
        }
        return nil
    }

    /// The focus deck with its ancestors, siblings and subdecks, ids
    /// included so tools can be called on any of them.
    static func treeAround(_ path: [DeckTreeNode], compact: Bool) -> String {
        guard let deck = path.last else { return "" }
        func line(_ node: DeckTreeNode, _ depth: Int, mark: String = "") -> String {
            String(repeating: "  ", count: depth) + "- \(node.name) [id \(node.id.rawValue)] (\(counts(node)))\(mark)"
        }
        var out = ["Deck in focus: \(deck.fullName) (id \(deck.id.rawValue)). Its place in the tree (due today: new/learning/review; counts include subdecks):"]
        for (depth, ancestor) in path.dropLast().enumerated() {
            out.append(line(ancestor, depth, mark: depth == path.count - 2 ? " ← parent" : ""))
        }
        let depth = path.count - 1
        let siblings = path.count > 1 ? path[path.count - 2].children : [deck]
        let limit = compact ? 8 : 40
        for sibling in siblings.prefix(limit) {
            if sibling.id == deck.id {
                out.append(line(sibling, depth, mark: " ← THIS DECK"))
                for child in sibling.children.prefix(limit) {
                    out.append(line(child, depth + 1, mark: " (subdeck)"))
                    if !compact {
                        for grandchild in child.children.prefix(12) { out.append(line(grandchild, depth + 2)) }
                    }
                }
            } else {
                out.append(line(sibling, depth, mark: path.count > 1 ? " (sibling)" : ""))
            }
        }
        if siblings.count > limit { out.append(String(repeating: "  ", count: depth) + "- … \(siblings.count - limit) more") }
        return out.joined(separator: "\n")
    }

    func allDecks() async -> [AssistantContext] {
        let all = (try? await decks.fetchAll()) ?? []
        return all.map { AssistantContext.deck(id: $0.id.rawValue, name: $0.name) }
            .sorted { $0.subtitle + $0.title < $1.subtitle + $1.title }
    }

    func deckFullName(_ id: Int64?) async -> String? {
        guard let id else { return nil }
        return await deckName(id)
    }

    private func deckName(_ id: Int64) async -> String? {
        guard id != 0 else { return nil }
        return try? await decks.fetchAll().first { $0.id.rawValue == id }?.name
    }

    func fixThisCard(_ fixes: [(field: String, text: String)]) async -> AssistantToolOutcome {
        let icon = "pencil"
        guard !declinedThisTurn else {
            return .init(
                kind: .declined, tool: "fixThisCard",
                text: L10n.text("You already declined a change in this message."),
                icon: icon
            )
        }
        var step = AssistantStep(icon: icon, text: L10n.text("Preparing a correction"), state: .running)
        report(step)
        do {
            try checkProfile()
            guard let id = noteID else {
                throw AgentToolError.invalidInput(field: "context", reason: L10n.text("Open the card you want to fix, then ask again"))
            }
            guard let activation = backend.collectionActivationID else { throw AssistantError.profileChanged }
            guard let note = try await notes.fetch(NoteID(id)) else {
                throw AgentToolError.invalidInput(field: "note_id", reason: L10n.text("This card no longer exists"))
            }
            let names = try await notetypes.get(note.mid).fields.map(\.name)
            let current = note.flds.components(separatedBy: "\u{1f}")
            var fields = names.enumerated().map { index, name in
                let before = index < current.count ? current[index] : ""
                return NoteFixDraft.Field(id: index, name: name, before: before, after: before)
            }
            for (position, fix) in fixes.enumerated() {
                guard let index = Self.fieldIndex(for: fix.field, position: position, in: names) else { continue }
                // The model sees plain text. Echoing a field back unchanged
                // must not strip its formatting.
                let text = fix.text.trimmed
                if text != CardText.plainText(fields[index].before).trimmed { fields[index].after = text }
            }
            let changed = fields.filter { $0.after != $0.before && !$0.after.isBlank }
            guard !changed.isEmpty else {
                step.text = L10n.text("The suggested text matched the card")
                step.state = .failed
                report(step)
                return .init(
                    kind: .failed, tool: "fixThisCard",
                    error: .invalidInput(field: "fixes", reason: "the text sent is what the card already says; send the NEW text the user asked for")
                )
            }

            step.text = L10n.text("Waiting for you to review the correction")
            report(step)
            guard let approved = await reviewFix(NoteFixDraft(noteID: id, fields: changed)) else {
                step.text = L10n.text("You kept the card as it was")
                step.state = .declined
                report(step)
                declinedThisTurn = true
                return .init(
                    kind: .declined, tool: "fixThisCard",
                    text: L10n.text("The user kept the card unchanged. Nothing was saved."),
                    icon: icon
                )
            }
            guard approved.changedCount > 0 else {
                step.text = L10n.text("No changes were selected")
                step.state = .declined
                report(step)
                declinedThisTurn = true
                return .init(
                    kind: .declined, tool: "fixThisCard",
                    text: L10n.text("The user deselected every change. Nothing was saved."),
                    icon: icon
                )
            }
            try checkProfile()
            guard ReviewSessionActivity.shared.beginMutation() else {
                throw AgentToolError.unavailable
            }
            defer { ReviewSessionActivity.shared.endMutation() }
            try await Self.saveCorrection(approved, expected: note, fieldNames: names, activation: activation)
            store.apply(CollectionChanges(card: true, note: true, studyQueues: false))
            savedCount += 1
            noteSaved()
            let count = approved.changedCount
            step.text = count == 1 ? L10n.text("Updated 1 field") : L10n.text("Updated \(count) fields")
            step.state = .done
            report(step)
            return .init(
                kind: .committed, tool: "fixThisCard",
                text: count == 1 ? L10n.text("The card was updated (1 field).") : L10n.text("The card was updated (\(count) fields)."),
                structured: ["updated_fields": .number(Double(count))],
                icon: icon
            )
        } catch {
            return fail(&step, error, tool: "fixThisCard", icon: icon)
        }
    }

    /// Matches the model's field label to a real field: by name, then by the
    /// usual question/answer words, then by order.
    private static func fieldIndex(for label: String, position: Int, in names: [String]) -> Int? {
        let wanted = label.trimmed.lowercased()
        if let exact = names.firstIndex(where: { $0.lowercased() == wanted }) { return exact }
        if let partial = names.firstIndex(where: { $0.lowercased().contains(wanted) || wanted.contains($0.lowercased()) }), !wanted.isEmpty {
            return partial
        }
        if ["front", "question", "prompt", "term"].contains(wanted) { return names.isEmpty ? nil : 0 }
        if ["back", "answer", "definition"].contains(wanted) { return names.count > 1 ? 1 : nil }
        return position < names.count ? position : nil
    }

    /// Revalidate and save without allowing another RPC between the two.
    /// Approval can stay open across syncs, other windows, and profile switches.
    @concurrent static func saveCorrection(
        _ approved: NoteFixDraft, expected: NoteRecord, fieldNames: [String], activation: UUID
    ) async throws {
        @Dependency(\.ankiBackend) var backend
        @Dependency(\.notesService) var notes
        try backend.withLifecycleAccess {
            try Task.checkCancellation()
            guard backend.collectionActivationID == activation else { throw AssistantError.profileChanged }
            var note = try notes.getNote(expected.id)
            let names = try backend.invoke(.notetype(for: note.mid)).fields.map(\.name)
            var values = note.flds.components(separatedBy: "\u{1f}")
            guard approved.noteID == expected.id.rawValue,
                  note.guid == expected.guid, note.mid == expected.mid, note.flds == expected.flds,
                  names == fieldNames, values.count == names.count,
                  approved.fields.allSatisfy({ field in
                      values.indices.contains(field.id)
                          && field.name == names[field.id] && field.before == values[field.id]
                  }) else {
                throw AgentToolError.invalidInput(
                    field: "note",
                    reason: L10n.text("This card changed while you were reviewing the correction. Ask again to review the latest version.")
                )
            }
            for field in approved.fields where field.included {
                values[field.id] = field.after
            }
            note.flds = values.joined(separator: "\u{1f}")
            try notes.saveNote(note)
        }
    }

    // MARK: Open

    func open(destination: String, target: String?) async -> AssistantToolOutcome {
        let icon = "arrow.up.forward.app"
        do {
            try checkProfile()
            let text: String
            switch destination {
            case "review":
                let all = try await decks.fetchAll().map { FlashcardDraft.Deck(id: $0.id.rawValue, name: $0.name) }
                let id = resolveDeck(hint: target, in: all)
                report(AssistantStep(icon: "play.rectangle", text: L10n.text("Opening review"), state: .done))
                open(.review(id))
                text = L10n.text("Opened review.")
            case "browse":
                report(AssistantStep(icon: "rectangle.and.text.magnifyingglass", text: L10n.text("Opening Browse"), state: .done))
                open(.browse(target ?? ""))
                text = L10n.text("Opened Browse.")
            case "stats":
                report(AssistantStep(icon: "chart.bar", text: L10n.text("Opening Stats"), state: .done))
                open(.section("stats"))
                text = L10n.text("Opened Stats.")
            default:
                report(AssistantStep(icon: "books.vertical", text: L10n.text("Opening Library"), state: .done))
                open(.section("library"))
                text = L10n.text("Opened the Library.")
            }
            return .init(kind: .ok, tool: "openScreen", text: text, icon: icon)
        } catch {
            var step = AssistantStep(icon: icon, text: "", state: .failed)
            return fail(&step, error, tool: "openScreen", icon: icon)
        }
    }

    // MARK: Helpers

    /// A failed outcome: the typed error for the model, a failed step for the
    /// chat — no string prefixes.
    private func fail(_ step: inout AssistantStep, _ error: any Error, tool: String, icon: String) -> AssistantToolOutcome {
        let toolError = error as? AgentToolError
        let reason = toolError?.errorDescription ?? (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
        step.text = reason
        step.state = .failed
        report(step)
        return AssistantToolOutcome(
            kind: .failed, tool: tool, text: reason, error: toolError, icon: icon
        )
    }

    private func checkProfile() throws {
        guard profile.isCurrent(AccountStore.shared.selectedContext) else { throw AssistantError.profileChanged }
        try Task.checkCancellation()
    }

    /// The deck the user named; else the deck they opened the assistant
    /// from; else the first non-default deck. The review sheet lets them
    /// change it, so a near miss costs a tap, not a wrong save.
    private func resolveDeck(hint: String?, in all: [FlashcardDraft.Deck]) -> Int64 {
        if let hint = hint?.trimmed, !hint.isEmpty {
            if let exact = all.first(where: { $0.name.caseInsensitiveCompare(hint) == .orderedSame }) { return exact.id }
            if let close = all.first(where: { Self.matches($0.name, hint) }) { return close.id }
        }
        if let scoped = deckID, all.contains(where: { $0.id == scoped }) { return scoped }
        return (all.first { $0.name != "Default" } ?? all[0]).id
    }

    private static func matches(_ name: String, _ hint: String) -> Bool {
        let leaf = name.components(separatedBy: "::").last ?? name
        return leaf.localizedCaseInsensitiveContains(hint) || hint.localizedCaseInsensitiveContains(leaf)
    }

    private static func flatten(_ nodes: [DeckTreeNode]) -> [DeckTreeNode] {
        nodes.flatMap { [$0] + flatten($0.children) }
    }

    /// "Basic" when it exists, otherwise the first note type with at least a
    /// front and a back.
    private func basicNotetype() async throws -> (NotetypeID, String, [String]) {
        let types = try await notetypes.listAll()
        let ordered = types.filter { $0.name == "Basic" } + types.filter { $0.name != "Basic" }
        for entry in ordered {
            let type = try await notetypes.get(entry.id)
            if type.fields.count >= 2 { return (type.id, type.name, type.fields.map(\.name)) }
        }
        throw AgentToolError.invalidInput(field: "notetype", reason: "no note type with a front and back exists")
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var isBlank: Bool { trimmed.isEmpty }
}
