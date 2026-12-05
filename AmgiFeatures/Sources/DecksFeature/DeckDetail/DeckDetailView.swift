import AssistantFeature
import SwiftUI
import AmgiAppCore
import AmgiAppShared
import AmgiTheme
import AppIntents
import AmgiUI
import AnkiKit
import AnkiClients
import Dependencies
import BrowseFeature
import ReviewFeature
import StatsFeature
import Sharing

/// Owns the `DeckDetailModel` (data state) and a single `Destination?`
/// that drives every modal axis: full-screen review, sheets, alerts,
/// and the file importer.
///
/// Presentation is delegated to `AmgiUI.DeckDetailScreen` — this file
/// is a thin assembler that builds a `DeckDetailViewData` DTO from the
/// model and dispatches `DeckDetailScreen.Action` callbacks.
struct DeckDetailView: View {
    let deck: DeckInfo

    @Environment(\.palette) private var palette
    @Dependency(\.collectionStore) private var store
    @Shared(.appStorage(NavigationPreferences.deckSortOrder)) private var sortOrderRaw: String = DeckSortOrder.mostUsed.rawValue
    @State private var model: DeckDetailModel
    @State private var destination: DeckDetailDestination?
    @State private var newSubdeckName = ""
    @State private var limitDelta = ""
    @State private var pendingSubdeck: DeckInfo?
    @State private var renameSubdeckTarget: DeckSubdeckRowData?
    @State private var iconSubdeckTarget: DeckSubdeckRowData?
    @State private var deleteSubdeckTarget: DeckSubdeckRowData?
    @State private var deleteError: String?

    /// Set when this screen is a pane inside Library's iPad layout, which
    /// shows subdecks in the same pane instead of pushing over the list.
    private let onOpenSubdeck: ((DeckInfo) -> Void)?

    init(deck: DeckInfo, onOpenSubdeck: ((DeckInfo) -> Void)? = nil) {
        self.deck = deck
        self.onOpenSubdeck = onOpenSubdeck
        _model = State(initialValue: DeckDetailModel(deck: deck))
    }

    private func openSubdeck(_ subdeck: DeckInfo) {
        if let onOpenSubdeck {
            onOpenSubdeck(subdeck)
        } else {
            pendingSubdeck = subdeck
        }
    }

    private var currentSortOrder: DeckSortOrder {
        DeckSortOrder(rawValue: sortOrderRaw) ?? .mostUsed
    }

    private var sortOrderBinding: Binding<DeckSortOrder> {
        Binding(
            get: { currentSortOrder },
            set: { newOrder in
                $sortOrderRaw.withLock { $0 = newOrder.rawValue }
                if newOrder == .mostUsed {
                    Task { await model.ensureUsageRanks() }
                }
            }
        )
    }

    private var shortTitle: String {
        Self.leafName(from: deck.name)
    }

    private var deckEntityIdentifier: EntityIdentifier? {
        guard AutomationPreferences.spotlightDeckNames else { return nil }
        let profile = AccountStore.shared.selectedContext
        return DeckEntity(context: profile, deckID: deck.id, name: deck.name)
            .map { EntityIdentifier(for: $0) }
    }

    private var draftDeckIDs: Set<Int64> {
        var ids: Set<Int64> = [deck.id.rawValue]
        collectDeckIDs(model.childDecks, into: &ids)
        return ids
    }

    private func collectDeckIDs(_ nodes: [DeckTreeNode], into ids: inout Set<Int64>) {
        for node in nodes {
            ids.insert(node.id.rawValue)
            collectDeckIDs(node.children, into: &ids)
        }
    }

    /// Leaf segment of a "Parent::Child" deck path — must be passed to
    /// `DeckTileGlyph.resolve` (see `deckName:` below) instead of the full
    /// path, or emoji detection/letter abbreviation/tint hash all break for
    /// subdecks. Extracted for direct testing (AmgiAppTests).
    static func leafName(from fullName: String) -> String {
        String(fullName.split(separator: "::", omittingEmptySubsequences: true).last ?? Substring(fullName))
    }

    private var currentAlert: DeckDetailAlert? {
        if case .alert(let a) = destination { return a }
        return nil
    }

    private var alertTitle: String {
        guard let alert = currentAlert else { return "" }
        switch alert {
        case .empty: return L10n.format("Empty %@?", [shortTitle])
        case .error: return L10n.text("Something went wrong")
        case .info: return L10n.text("Done")
        case .subdeck: return L10n.text("Create Subdeck")
        case .extendLimit(let kind):
            return L10n.format("Increase Today's %@ Limit", [L10n.key(kind.noun)])
        }
    }

    private var viewState: DeckDetailViewState {
        guard model.hasLoaded else { return .loading }
        let isEmpty = model.counts.total == 0 && model.childDecks.isEmpty
        let subtitle: String = {
            if let snap = model.statsSnapshot, !snap.subtitle.isEmpty { return snap.subtitle }
            return isEmpty
                ? L10n.text("No cards yet · Add some to start studying")
                : L10n.text("Tap Study to start a session")
        }()
        let insights = model.statsSnapshot?.insights ?? .empty
        return .loaded(DeckDetailViewData(
            title: shortTitle,
            subtitle: subtitle,
            tone: DeckTonePalette.tone(for: deck.name),
            // Leaf-only name — must match what Library passes to
            // DeckTileGlyph.resolve (DeckRowViewData.name) so the glyph
            // and tint agree for the same deck. `deck.name` here is the
            // full "Parent::Child" path for subdecks; DeckTileGlyph does
            // no "::" stripping of its own (it operates on a deck *name*,
            // not a path), so passing the full path breaks emoji
            // detection, the letter abbreviation, and the tint hash.
            deckName: shortTitle,
            tileCounts: DeckDetailTileData(
                newCount: model.counts.newCount,
                learnCount: model.counts.learnCount,
                reviewCount: model.counts.reviewCount
            ),
            isFiltered: deck.isFiltered,
            isEmpty: isEmpty,
            subdecks: DeckSorting.subdeckRows(
                model.childDecks,
                order: currentSortOrder,
                ranks: model.usageRanks
            ).map { node in
                var row = Self.subdeckRow(
                    from: node,
                    isArchived: model.archivedSubdeckIDs.contains(node.id)
                )
                row.iconName = model.subdeckIcons[node.id.rawValue]
                return row
            },
            insights: insights,
            isActionInFlight: model.actionInFlight,
            iconName: model.iconName
        ))
    }

    var body: some View {
        contentWithToolbar
            // Publishes this deck as the on-screen entity for Siri /
            // Apple Intelligence (deck names are covered by their own
            // Spotlight opt-in, which the entity's display honors).
            .appEntityIdentifierIfAvailable(deckEntityIdentifier)
            .modifier(SheetCoverModifier(
                destination: $destination,
                onReviewDismiss: {
                    destination = nil
                    // Review-end from this screen's own cover: invalidate so
                    // the generation-keyed loads here AND in Library/Study
                    // behind us all refresh (answers mutate the queues).
                    store.invalidateAll()
                },
                sheetContent: { sheet in AnyView(sheetContent(for: sheet)) }
            ))
            .modifier(AlertImporterModifier(
                destination: $destination,
                currentAlert: currentAlert,
                alertTitle: alertTitle,
                alertActions: { AnyView(alertActions(for: $0)) },
                alertMessage: { AnyView(alertMessage(for: $0)) },
                onImportResult: { result in
                    if case .success(let url) = result {
                        ImportRequestRouter.shared.request(url)
                    }
                    destination = nil
                }
            ))
            .overlay(alignment: .bottom) { RebuildFeedbackBanner(feedback: model.rebuildFeedback) }
            .animation(AmgiMotion.momentum, value: model.rebuildFeedback)
            // Keyed on the store's generation so mutations (subdeck create,
            // rebuild/empty, import) reload this screen via Invalidation.
            .preference(key: AssistantScreenContextKey.self, value: [AssistantContext.deck(id: deck.id.rawValue, name: deck.name)])
            .task(id: store.generation) {
                await model.loadCounts()
                await model.loadChildren()
                // Suggestions are RPC-backed; runs after children render so
                // subdeck tiles populate progressively.
                await model.refineSubdeckIcons()
                model.loadStats()
            }
            // Warm the card WebView while the user reads this screen — the
            // WebKit process pool takes seconds to spawn, and paying that
            // cost after the Study tap leaves the first card blank. No-op if
            // the app-root idle prewarm already filled the pool.
            .task {
                CardWebViewPrewarmer.shared.prewarmIfNeeded()
            }
    }

    private var contentWithToolbar: some View {
        DeckDetailScreen(
            state: viewState,
            sortOrder: sortOrderBinding,
            heatmapSlot: { EmptyView() }, // R03 will inject its chart here.
            onAction: handle
        )
        .navigationTitle(shortTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .navigationDestination(item: $pendingSubdeck) { sub in
            DeckDetailView(deck: sub)
        }
        .sheet(item: $renameSubdeckTarget) { row in
            RenameDeckSheet(deckId: DeckID(row.id), currentName: row.fullName) {
                renameSubdeckTarget = nil
            }
            .amgiSheetSize(.compact)
        }
        .sheet(item: $iconSubdeckTarget) { row in
            DeckIconEditorSheet(deckId: row.id, deckName: row.name) {
                iconSubdeckTarget = nil
            }
            .amgiSheetSize(.form)
        }
        .alert(
            "Delete \"\(deleteSubdeckTarget?.name ?? "")\"?",
            isPresented: Binding(
                get: { deleteSubdeckTarget != nil },
                set: { if !$0 { deleteSubdeckTarget = nil } }
            )
        ) {
            Button("Delete", role: .destructive) {
                guard let target = deleteSubdeckTarget else { return }
                deleteSubdeckTarget = nil
                Task {
                    if let error = await model.deleteSubdeck(DeckID(target.id)) {
                        deleteError = error
                    }
                }
            }
            Button("Cancel", role: .cancel) { deleteSubdeckTarget = nil }
        } message: {
            Text("This will permanently delete the deck and all its cards.")
        }
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { deleteError != nil },
                set: { if !$0 { deleteError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteError ?? "")
        }
    }

    // MARK: - Action dispatch

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        // Contextual trailing chrome, in the same order on every platform:
        // Sync · Create Subdeck · ⋯. Mac has the room to lift the deck's
        // frequent commands — Deck Options and Export — out of the menu,
        // between the two; the rest stay behind ⋯. Add, Stats and Browse
        // are the row under the study buttons everywhere.
        ToolbarItemGroup(placement: .topBarTrailing) {
            SyncToolbarButton()
            if !deck.isFiltered {
                Button {
                    newSubdeckName = ""
                    destination = .alert(.subdeck)
                } label: {
                    Label("Create Subdeck", systemImage: "folder.badge.plus")
                }
                .help("Create a subdeck")
            }
            #if os(macOS)
            if !deck.isFiltered {
                deckOptionsButton
                    .help("Deck options")
            }
            exportDeckButton
                .help("Export this deck")
            #endif
            Menu {
                Button {
                    destination = .sheet(.addNote)
                } label: {
                    Label("Add Note", systemImage: "square.and.pencil")
                }
                Button {
                    destination = .sheet(.drafts)
                } label: {
                    Label("Drafts", systemImage: "doc.text")
                }
                #if os(iOS)
                if !deck.isFiltered {
                    deckOptionsButton
                }
                #endif
                Divider()
                Button {
                    destination = .importer
                } label: {
                    Label("Import Files…", systemImage: "square.and.arrow.down")
                }
                #if os(iOS)
                exportDeckButton
                #endif
            } label: {
                #if os(iOS)
                // No hand-drawn material circle: on iOS 26 the toolbar draws
                // its own Liquid Glass capsule behind the item, and a material
                // inside it nests a second surface within the first.
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                #else
                Label("More", systemImage: "ellipsis")
                #endif
            }
            // A toolbar menu is already a button; the chevron macOS adds
            // only widens it.
            .menuIndicator(.hidden)
            .accessibilityLabel("More")
        }
    }

    private var deckOptionsButton: some View {
        Button {
            destination = .sheet(.showDeckOptions)
        } label: {
            Label("Deck Options…", systemImage: "slider.horizontal.3")
        }
    }

    private var exportDeckButton: some View {
        Button {
            runExport()
        } label: {
            Label("Export Deck…", systemImage: "square.and.arrow.up")
        }
    }
}

private extension DeckDetailView {
    /// From the root's cover where there is one, so resizing the window
    /// (which rebuilds this screen) can't end the review.
    func presentReview(_ id: DeckID) {
        if !ReviewPresenter.shared.present(id) { destination = .review(id) }
    }

    func handle(_ action: DeckDetailScreen<EmptyView>.Action) {
        switch action {
        case .studyNow:
            presentReview(deck.id)
        case .customStudy:
            destination = .sheet(.customStudy)
        case .addNote:
            destination = .sheet(.addNote)
        case .stats:
            destination = .sheet(.stats)
        case .browse:
            destination = .sheet(.browse)
        case .rebuild:
            Task { await runRebuild() }
        case .emptyDeck:
            destination = .alert(.empty)
        case .subdeckSelected(let row):
            // Push by setting pendingSubdeck — navigationDestination(item:)
            // below picks it up and pushes onto the parent stack. We use
            // an item-bound push rather than the parent's value-bound
            // navigationDestination(for: DeckInfo.self) so this Container
            // owns the dismissal contract for the row tap.
            openSubdeck(DeckInfo(
                id: DeckID(row.id),
                name: row.fullName,
                counts: DeckCounts(
                    newCount: row.newCount,
                    learnCount: row.learnCount,
                    reviewCount: row.reviewCount
                ),
                isFiltered: row.isFiltered
            ))
        case .renameSubdeck(let row):
            renameSubdeckTarget = row
        case .changeSubdeckIcon(let row):
            iconSubdeckTarget = row
        case .deleteSubdeck(let row):
            deleteSubdeckTarget = row
        }
    }

    @ViewBuilder
    func sheetContent(for sheet: DeckDetailSheet) -> some View {
        switch sheet {
        case .addNote:
            // AddNoteModel invalidates the store on save; the generation-keyed
            // .task reloads this screen. Nothing extra to do here.
            AddNoteView(preselectedDeckId: deck.id) {}
                .amgiSheetSize(.large)
        case .drafts:
            NoteDraftsView(deckIDs: draftDeckIDs)
                .amgiSheetSize(.form)
        case .customStudy:
            CustomStudyView(
                deck: deck,
                onChanges: { store.apply($0) },
                onOpenSession: { session in
                    destination = nil
                    openSubdeck(session)
                },
                onStudySession: { session in
                    // The root's cover can't present over this sheet: close
                    // it first, then start once its dismissal has run.
                    guard ReviewPresenter.shared.host != nil else {
                        destination = .review(session.id)
                        return
                    }
                    destination = nil
                    Task {
                        try? await Task.sleep(for: .milliseconds(450))
                        presentReview(session.id)
                    }
                }
            )
            .amgiSheetSize(.form)
        case .stats:
            NavigationStack {
                StatsDashboardView(deck: deck, locksDeckScope: true)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { destination = nil }
                        }
                    }
            }
            .amgiSheetSize(.large)
        case .browse:
            BrowseView(deck: deck)
                .amgiSheetSize(.large)
        case .showDeckOptions:
            NavigationStack {
                DeckConfigView(deckId: deck.id, deckName: deck.name) {
                    destination = nil
                    // Limits/config changes reshape due counts everywhere.
                    store.apply(CollectionChanges(deck: true, studyQueues: true))
                }
            }
            .amgiSheetSize(.large)
        }
    }

    @ViewBuilder
    func alertActions(for alert: DeckDetailAlert) -> some View {
        switch alert {
        case .empty:
            Button("Empty", role: .destructive) {
                Task { await runEmpty() }
            }
            Button("Cancel", role: .cancel) {}
        case .error, .info:
            Button("OK", role: .cancel) {}
        case .subdeck:
            TextField("Subdeck name", text: $newSubdeckName)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.words)
            Button("Create") {
                let name = newSubdeckName
                Task { await runCreateSubdeck(name: name) }
            }
            .disabled(newSubdeckName.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) {
                newSubdeckName = ""
            }
        case .extendLimit(let kind):
            TextField("Extra cards", text: $limitDelta)
                .keyboardType(.numberPad)
            Button("Increase") {
                let delta = limitDelta
                Task { await runExtendLimit(kind, delta: delta) }
            }
            .disabled(Self.parseDelta(limitDelta) == nil)
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder
    func alertMessage(for alert: DeckDetailAlert) -> some View {
        switch alert {
        case .empty:
            Text("Cards will be returned to their home decks.")
        case .error(let msg), .info(let msg):
            Text(msg)
        case .subdeck:
            Text("\(L10n.text("Will be created as")) \(deck.name)::<name>")
        case .extendLimit(let kind):
            Text(L10n.format("Extra %@ cards to show today, on top of this deck's daily limit. Resets tomorrow.", [L10n.key(kind.noun).lowercased(with: L10n.locale)]))
        }
    }

    // MARK: Action bridges (model results → destination state)

    // Rebuild/empty already invalidate in the model; the generation-keyed
    // .task reloads counts, children, and stats — no manual chaining here.
    func runRebuild() async {
        if let err = await model.rebuild() {
            destination = .alert(.error(err))
        }
    }

    func runEmpty() async {
        if let err = await model.empty() {
            destination = .alert(.error(err))
        }
    }

    func runExport() {
        ExportRequestRouter.shared.request(
            scope: .deck(deck.id, name: deck.name),
            sourceName: "Library",
            itemCount: deck.counts.total
        )
    }

    /// Anki's own prefills for the same two custom-study fields. We don't
    /// read the deck's remembered `extend_new`/`extend_review` back, so
    /// these stay constant rather than tracking the last value used.
    static let defaultNewDelta = "10"
    static let defaultReviewDelta = "50"

    /// Positive whole number, or nil — the Increase button keys off this,
    /// so "", "-3", "1.5" and "abc" all leave it disabled.
    static func parseDelta(_ text: String) -> Int32? {
        guard let value = Int32(text.trimmingCharacters(in: .whitespaces)), value > 0 else { return nil }
        return value
    }

    func runExtendLimit(_ kind: DeckLimitKind, delta: String) async {
        guard let amount = Self.parseDelta(delta) else { return }
        if let err = await model.extendLimit(kind, by: amount) {
            destination = .alert(.error(err))
        }
    }

    func runCreateSubdeck(name: String) async {
        if let err = await model.createSubdeck(rawName: name) {
            destination = .alert(.error(err))
        } else {
            newSubdeckName = ""
            destination = nil
        }
    }

    // MARK: - Mapping

    static func subdeckRow(from node: DeckTreeNode, isArchived: Bool = false) -> DeckSubdeckRowData {
        DeckSubdeckRowData(
            id: node.id.rawValue,
            name: node.name,
            fullName: node.fullName,
            newCount: node.counts.newCount,
            learnCount: node.counts.learnCount,
            reviewCount: node.counts.reviewCount,
            isFiltered: node.isFiltered,
            isArchived: isArchived
        )
    }
}

// MARK: - Preview

#if DEBUG
#Preview {
    // Construct the view inside `withDependencies` so the model captures the
    // preview clients at init; the seeded `.task` load then renders deterministically.
    withDependencies {
        $0.deckClient = .previewValue
        $0.statsClient = .previewValue
    } operation: {
        NavigationStack {
            DeckDetailView(deck: .sample)
        }
    }
}
#endif
