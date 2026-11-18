public import AppIntents
import AmgiAppCore
public import AmgiAppShared
public import AnkiKit
import Foundation

// MARK: - Pure argument builders

/// Pure builders for the tool core's manifest-tool arguments. Kept free of
/// actors and the engine so the tests can drive them directly.
public enum ToolIntentArgs {
    public static func search(query: String, limit: Int = 25) -> ToolJSON {
        .object(["query": .string(query), "limit": .number(Double(limit))])
    }

    public static func deckCounts(deckName: String) -> ToolJSON {
        .object(["deck": .string(deckName)])
    }

    public static func deckTree() -> ToolJSON {
        .object([:])
    }

    public static func note(id: Int64) -> ToolJSON {
        .object(["note_id": .number(Double(id))])
    }

    public static func addTags(noteIDs: [Int64], tags: [String]) -> ToolJSON {
        .object([
            "note_ids": .array(noteIDs.map { .number(Double($0)) }),
            "tags": .array(tags.map { .string($0) }),
        ])
    }

    public static func setCardFlags(cardIDs: [Int64], flag: Int) -> ToolJSON {
        .object([
            "card_ids": .array(cardIDs.map { .number(Double($0)) }),
            "flag": .number(Double(flag)),
        ])
    }

    public static func createDeck(name: String) -> ToolJSON {
        .object(["name": .string(name)])
    }

    public static func undoLastAction() -> ToolJSON {
        .object([:])
    }

    public static func updateNoteFields(noteID: Int64, fields: [String: String]) -> ToolJSON {
        .object([
            "note_id": .number(Double(noteID)),
            "fields": .object(fields.mapValues { .string($0) }),
        ])
    }

    public static func addNote(
        deck: String,
        notetype: String,
        fields: [String: String],
        tags: [String]? = nil
    ) -> ToolJSON {
        var object: [String: ToolJSON] = [
            "deck": .string(deck),
            "notetype": .string(notetype),
            "fields": .object(fields.mapValues { .string($0) }),
        ]
        if let tags {
            object["tags"] = .array(tags.map { .string($0) })
        }
        return .object(object)
    }
}

// MARK: - Pure response parsers

/// Pure parsers for the tool core's structured responses, so the mapping
/// from wire JSON to intent results is testable without the engine.
public enum ToolIntentParsing {
    public struct NoteHit: Sendable, Equatable {
        public var noteID: Int64
        public var sortField: String
    }

    public struct DeckCountsHit: Sendable, Equatable {
        public var name: String
        public var counts: DeckCounts
    }

    /// `search_notes` structured output → note hits.
    public static func noteHits(from response: AgentToolCallResponse) -> [NoteHit] {
        guard let notes = response.structured["notes"]?.array else { return [] }
        return notes.compactMap { hit in
            guard let id = hit["note_id"]?.int else { return nil }
            return NoteHit(noteID: id, sortField: hit["sort_field"]?.string ?? "")
        }
    }

    /// `search_cards` structured output → total match count.
    public static func cardTotal(from response: AgentToolCallResponse) -> Int {
        Int(response.structured["total"]?.number ?? 0)
    }

    /// `deck_counts` structured output → name + counts.
    public static func deckCounts(from response: AgentToolCallResponse) -> DeckCountsHit? {
        guard let name = response.structured["name"]?.string else { return nil }
        let counts = DeckCounts(
            newCount: Int(response.structured["new_count"]?.number ?? 0),
            learnCount: Int(response.structured["learn_count"]?.number ?? 0),
            reviewCount: Int(response.structured["review_count"]?.number ?? 0)
        )
        return DeckCountsHit(name: name, counts: counts)
    }

    /// `deck_tree` structured output → today's due counts summed over the
    /// top-level decks (each top-level node already includes its children).
    public static func treeTotals(from response: AgentToolCallResponse) -> DeckCounts {
        var total = DeckCounts.zero
        for deck in response.structured["decks"]?.array ?? [] {
            total = DeckCounts(
                newCount: total.newCount + Int(deck["new_count"]?.number ?? 0),
                learnCount: total.learnCount + Int(deck["learn_count"]?.number ?? 0),
                reviewCount: total.reviewCount + Int(deck["review_count"]?.number ?? 0)
            )
        }
        return total
    }

    /// `get_note` structured output → the note's card ids.
    public static func cardIDs(from response: AgentToolCallResponse) -> [Int64] {
        (response.structured["card_ids"]?.array ?? []).compactMap { $0.int }
    }

    /// `get_note` structured output → field name → value.
    public static func fields(from response: AgentToolCallResponse) -> [String: String] {
        var out: [String: String] = [:]
        for field in response.structured["fields"]?.array ?? [] {
            if let name = field["name"]?.string {
                out[name] = field["value"]?.string ?? ""
            }
        }
        return out
    }

    /// `create_deck` committed output → the new deck id, when present.
    public static func createdDeckID(from response: AgentToolCallResponse) -> Int64? {
        response.structured["deck_id"]?.int
    }
}

// MARK: - Flag color

/// The Anki flag palette as an App Enum, so Siri can name a color instead of
/// a number. `none` clears the flag (0).
public enum FlagColor: String, AppEnum {
    case none, red, orange, green, blue, pink, cyan, purple

    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Flag Color")

    public static let caseDisplayRepresentations: [FlagColor: DisplayRepresentation] = [
        .none: DisplayRepresentation(title: "None", image: .init(systemName: "flag.slash")),
        .red: DisplayRepresentation(title: "Red", image: .init(systemName: "flag.fill")),
        .orange: DisplayRepresentation(title: "Orange", image: .init(systemName: "flag.fill")),
        .green: DisplayRepresentation(title: "Green", image: .init(systemName: "flag.fill")),
        .blue: DisplayRepresentation(title: "Blue", image: .init(systemName: "flag.fill")),
        .pink: DisplayRepresentation(title: "Pink", image: .init(systemName: "flag.fill")),
        .cyan: DisplayRepresentation(title: "Cyan", image: .init(systemName: "flag.fill")),
        .purple: DisplayRepresentation(title: "Purple", image: .init(systemName: "flag.fill")),
    ]

    /// The engine's flag value: 0 clears, 1–7 are the colors.
    public var flagValue: Int {
        switch self {
        case .none: return 0
        case .red: return 1
        case .orange: return 2
        case .green: return 3
        case .blue: return 4
        case .pink: return 5
        case .cyan: return 6
        case .purple: return 7
        }
    }
}

// MARK: - Errors

enum ToolIntentError: LocalizedError {
    case emptyQuery
    case emptyTags
    case emptyDeckName
    case toolUnavailable(String)
    case declined
    case noActiveReview
    case reviewFailed(String)
    case profileChanged

    var errorDescription: String? {
        switch self {
        case .emptyQuery: "Enter something to search for."
        case .emptyTags: "Enter at least one tag."
        case .emptyDeckName: "Enter a name for the deck."
        case .toolUnavailable(let name):
            "The \(name) action is not available with this collection right now."
        case .declined: "The change was not applied."
        case .noActiveReview:
            "There is no review open in Ijuka right now. Start a review in the app first."
        case .reviewFailed(let message): "The review could not save that answer: \(message)"
        case .profileChanged: "The active profile changed. Try the action again."
        }
    }
}

// MARK: - Runner helper

/// Runs manifest tools through the shared `AgentToolRunner`: reads call the
/// core once; writes plan first and commit only after an in-Siri
/// confirmation (the intent equivalent of the assistant's approveProposal).
@MainActor
enum ToolIntentRunner {
    static func runRead(
        _ runner: AgentToolRunner,
        manifest: AgentToolManifest,
        tool: String,
        args: ToolJSON
    ) async throws -> AgentToolCallResponse {
        guard let entry = manifest.entry(named: tool) else {
            throw ToolIntentError.toolUnavailable(tool)
        }
        let result = try await runner.run(entry: entry, args: args, tier: .read) { _, _ in true }
        return result.response
    }

    /// Runs a write tool: the core plans, the caller's `confirm` closure asks
    /// the user (via the intent's `requestConfirmation`) with the plan text,
    /// and only an approval commits. `confirm` returns false to decline.
    static func runWrite(
        _ runner: AgentToolRunner,
        manifest: AgentToolManifest,
        tool: String,
        args: ToolJSON,
        confirmation: String,
        confirm: @MainActor @Sendable (String) async throws -> Bool
    ) async throws -> AgentToolRunResult {
        guard let entry = manifest.entry(named: tool) else {
            throw ToolIntentError.toolUnavailable(tool)
        }
        let result = try await runner.run(entry: entry, args: args, tier: .write) { plan, _ in
            do {
                return try await confirm("\(confirmation)\n\(plan.text)")
            } catch {
                return false
            }
        }
        if result.declined { throw ToolIntentError.declined }
        return result
    }
}

/// The in-Siri approval prompt every write intent passes as `confirm`.
extension AppIntent {
    @MainActor
    func confirmToolChange(_ prompt: String) async throws -> Bool {
        try await requestConfirmation(actionName: .continue, dialog: "\(prompt)")
        return true
    }
}

// MARK: - Find cards

public struct FindCardsIntent: AppIntent {
    public init() {}

    public static let title: LocalizedStringResource = "Find Cards"
    public static let description = IntentDescription(
        "Searches your flashcards and notes and returns the matching notes."
    )
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Query", requestValueDialog: "What should I look for?")
    public var query: String

    public static var parameterSummary: some ParameterSummary {
        Summary("Find cards matching \(\.$query)")
    }

    @available(iOS 26.0, macOS 26.0, *)
    public static var supportedModes: IntentModes { .background }

    @MainActor
    public func perform() async throws -> some IntentResult & ReturnsValue<[NoteEntity]> & ProvidesDialog {
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanQuery.isEmpty else { throw ToolIntentError.emptyQuery }

        let profile = AccountStore.shared.selectedContext
        let runner = AgentToolRunner()
        let manifest = try await runner.listManifest()

        let cardsResponse = try await ToolIntentRunner.runRead(
            runner, manifest: manifest, tool: "search_cards",
            args: ToolIntentArgs.search(query: cleanQuery)
        )
        let notesResponse = try await ToolIntentRunner.runRead(
            runner, manifest: manifest, tool: "search_notes",
            args: ToolIntentArgs.search(query: cleanQuery)
        )
        try requireUnchangedProfile(profile)

        let cardTotal = ToolIntentParsing.cardTotal(from: cardsResponse)
        let hits = ToolIntentParsing.noteHits(from: notesResponse)

        let entities: [NoteEntity]
        if AutomationPreferences.exposesNoteTitles {
            entities = hits.compactMap { hit in
                guard !hit.sortField.isEmpty else { return nil }
                return NoteEntity(
                    id: ScopedEntityIdentifier.make(
                        profileID: profile.id,
                        kind: .note,
                        localID: hit.noteID
                    ),
                    title: hit.sortField,
                    profileID: profile.id,
                    profileName: profile.displayName
                ).systemSafeEntity()
            }
        } else {
            entities = []
        }

        let dialog = toolDialog(
            hits.isEmpty && cardTotal == 0
                ? "No cards or notes matched \(cleanQuery)."
                : "Found \(hits.count) note\(hits.count == 1 ? "" : "s") and \(cardTotal) card\(cardTotal == 1 ? "" : "s") matching \(cleanQuery)."
        )
        return .result(value: entities, dialog: dialog)
    }
}

// MARK: - Deck stats

public struct DeckStatsIntent: AppIntent {
    public init() {}

    public static let title: LocalizedStringResource = "Deck Stats"
    public static let description = IntentDescription(
        "Reports today's due counts for one deck or the whole collection."
    )
    public static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "Deck", default: nil)
    public var deck: DeckEntity?

    public static var parameterSummary: some ParameterSummary {
        Summary("Show stats for \(\.$deck)")
    }

    @available(iOS 26.0, macOS 26.0, *)
    public static var supportedModes: IntentModes { .background }

    @MainActor
    public func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog & ShowsSnippetIntent {
        let profile = AccountStore.shared.selectedContext
        let runner = AgentToolRunner()
        let manifest = try await runner.listManifest()

        let deckName: String?
        let counts: DeckCounts
        if let deck {
            // deck_counts takes a name or a numeric id; the id is unambiguous.
            let deckID = try deck.resolvedDeckID(currentProfileID: profile.id)
            let response = try await ToolIntentRunner.runRead(
                runner, manifest: manifest, tool: "deck_counts",
                args: ToolIntentArgs.deckCounts(deckName: String(deckID.rawValue))
            )
            guard let hit = ToolIntentParsing.deckCounts(from: response) else {
                throw ToolIntentError.toolUnavailable("deck_counts")
            }
            deckName = hit.name
            counts = hit.counts
        } else {
            let response = try await ToolIntentRunner.runRead(
                runner, manifest: manifest, tool: "deck_tree",
                args: ToolIntentArgs.deckTree()
            )
            deckName = nil
            counts = ToolIntentParsing.treeTotals(from: response)
        }
        try requireUnchangedProfile(profile)

        let scope = deckName ?? "your collection"
        let dialog = toolDialog(counts.total == 0
            ? "Nothing due in \(scope) — all caught up."
            : "\(scope): \(counts.total) due — \(counts.newCount) new, \(counts.learnCount) learning, \(counts.reviewCount) review.")
        return .result(
            value: counts.total,
            dialog: dialog,
            snippetIntent: DeckStatsSnippetIntent(
                due: counts.total,
                newCount: counts.newCount,
                learnCount: counts.learnCount,
                reviewCount: counts.reviewCount,
                deckName: deckName
            )
        )
    }
}

// MARK: - Add tags

public struct AddTagsIntent: AppIntent {
    public init() {}

    public static let title: LocalizedStringResource = "Add Tags"
    public static let description = IntentDescription("Adds tags to one or more notes.")
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Notes")
    public var notes: [NoteEntity]

    @Parameter(title: "Tags", requestValueDialog: "Which tags should I add?")
    public var tags: [String]

    public static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$tags) to \(\.$notes)")
    }

    @available(iOS 26.0, macOS 26.0, *)
    public static var supportedModes: IntentModes { .background }

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let profile = AccountStore.shared.selectedContext
        let cleanTags = tags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleanTags.isEmpty else { throw ToolIntentError.emptyTags }
        let noteIDs = try notes.map { try $0.resolvedNoteID(currentProfileID: profile.id) }
        guard !noteIDs.isEmpty else { throw ToolIntentError.emptyQuery }

        let runner = AgentToolRunner()
        let manifest = try await runner.listManifest()
        let result = try await ToolIntentRunner.runWrite(
            runner, manifest: manifest, tool: "add_tags",
            args: ToolIntentArgs.addTags(noteIDs: noteIDs.map(\.rawValue), tags: cleanTags),
            confirmation: "Add \(cleanTags.joined(separator: ", ")) to \(noteIDs.count) note\(noteIDs.count == 1 ? "" : "s")?",
            confirm: { try await self.confirmToolChange($0) }
        )
        try requireUnchangedProfile(profile)
        Task { await SystemSpotlightIndexer.shared.scheduleNoteRefresh() }
        return .result(dialog: toolDialog(result.response.text.isEmpty ? "Tags added." : result.response.text))
    }
}

// MARK: - Flag cards of a note

public struct FlagCardIntent: AppIntent {
    public init() {}

    public static let title: LocalizedStringResource = "Flag Cards"
    public static let description = IntentDescription(
        "Sets a flag color on every card of a note."
    )
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Note")
    public var note: NoteEntity

    @Parameter(title: "Flag", default: .red)
    public var flag: FlagColor

    public static var parameterSummary: some ParameterSummary {
        Summary("Flag \(\.$note) cards \(\.$flag)")
    }

    @available(iOS 26.0, macOS 26.0, *)
    public static var supportedModes: IntentModes { .background }

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let profile = AccountStore.shared.selectedContext
        let noteID = try note.resolvedNoteID(currentProfileID: profile.id)

        let runner = AgentToolRunner()
        let manifest = try await runner.listManifest()
        let noteResponse = try await ToolIntentRunner.runRead(
            runner, manifest: manifest, tool: "get_note",
            args: ToolIntentArgs.note(id: noteID.rawValue)
        )
        let cardIDs = ToolIntentParsing.cardIDs(from: noteResponse)
        guard !cardIDs.isEmpty else {
            return .result(dialog: "That note has no cards to flag.")
        }

        let result = try await ToolIntentRunner.runWrite(
            runner, manifest: manifest, tool: "set_card_flags",
            args: ToolIntentArgs.setCardFlags(cardIDs: cardIDs, flag: flag.flagValue),
            confirmation: "Flag all \(cardIDs.count) card\(cardIDs.count == 1 ? "" : "s") of this note \(flag.rawValue)?",
            confirm: { try await self.confirmToolChange($0) }
        )
        try requireUnchangedProfile(profile)
        return .result(dialog: toolDialog(result.response.text.isEmpty ? "Cards flagged \(flag.rawValue)." : result.response.text))
    }
}

// MARK: - Create deck

public struct CreateDeckIntent: AppIntent {
    public init() {}

    public static let title: LocalizedStringResource = "Create Deck"
    public static let description = IntentDescription("Creates a new deck, including parent decks.")
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Name", requestValueDialog: "What should the deck be called?")
    public var name: String

    public static var parameterSummary: some ParameterSummary {
        Summary("Create deck \(\.$name)")
    }

    @available(iOS 26.0, macOS 26.0, *)
    public static var supportedModes: IntentModes { .background }

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let profile = AccountStore.shared.selectedContext
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { throw ToolIntentError.emptyDeckName }

        let runner = AgentToolRunner()
        let manifest = try await runner.listManifest()
        let result = try await ToolIntentRunner.runWrite(
            runner, manifest: manifest, tool: "create_deck",
            args: ToolIntentArgs.createDeck(name: cleanName),
            confirmation: "Create the deck \"\(cleanName)\"?",
            confirm: { try await self.confirmToolChange($0) }
        )
        try requireUnchangedProfile(profile)

        Task {
            await SystemSpotlightIndexer.shared.scheduleDeckRefresh()
            await SystemSpotlightIndexer.shared.scheduleNoteRefresh()
        }

        return .result(
            dialog: toolDialog(result.response.text.isEmpty ? "Created \(cleanName)." : result.response.text)
        )
    }
}

// MARK: - Undo last action

public struct UndoLastIntent: AppIntent {
    public init() {}

    public static let title: LocalizedStringResource = "Undo Last Action"
    public static let description = IntentDescription("Undoes the last change made to the collection.")
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    public static var parameterSummary: some ParameterSummary {
        Summary("Undo the last action")
    }

    @available(iOS 26.0, macOS 26.0, *)
    public static var supportedModes: IntentModes { .background }

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let profile = AccountStore.shared.selectedContext
        let runner = AgentToolRunner()
        let manifest = try await runner.listManifest()
        let result = try await ToolIntentRunner.runWrite(
            runner, manifest: manifest, tool: "undo_last_action",
            args: ToolIntentArgs.undoLastAction(),
            confirmation: "Undo the last change to your collection?",
            confirm: { try await self.confirmToolChange($0) }
        )
        try requireUnchangedProfile(profile)
        let undone = result.response.structured["undone"]?.bool ?? true
        let label = result.response.structured["label"]?.string
        let dialog = undone
            ? (label.map { "Undid: \($0)." } ?? "Undid the last action.")
            : "There was nothing to undo."
        return .result(dialog: toolDialog(dialog))
    }
}

@MainActor
private func requireUnchangedProfile(_ expected: ProfileContext) throws {
    guard AccountStore.shared.selectedContext == expected else {
        throw ToolIntentError.profileChanged
    }
}

/// Wraps a dynamic tool-response string in an `IntentDialog` (string
/// interpolation only converts literals, not `String` values).
func toolDialog(_ text: String) -> IntentDialog {
    IntentDialog(
        full: LocalizedStringResource(stringLiteral: text),
        supporting: LocalizedStringResource(stringLiteral: text)
    )
}
