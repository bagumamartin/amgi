package import SwiftUI
import AmgiAppCore
import Foundation
import AmgiAppShared
import AmgiUI
package import AnkiKit
import AnkiClients
import AnkiBackend
import AnkiServices
import Dependencies
import AmgiTheme
import AssistantFeature

/// Browse container. One three-column `NavigationSplitView` on every
/// idiom — sources, list, detail. Compact width collapses that split into
/// a stack (Mail); regular width shows the columns side by side.
///
/// It used to be mounted inside another `NavigationSplitView` (the root
/// sidebar) with a `NavigationStack` around each of its own columns. Four
/// nested columns in one window collapsed the list to a sliver and scattered
/// toolbar items above the wrong panes, so on macOS / iPad Browse now takes
/// the window over and `exit` is the way back. Settings pushes on the
/// list column so the source sidebar stays; wrapping this split in a
/// `NavigationStack` is what took the sidebar away.
///
/// Rendering is delegated to `BrowseSourceColumn` / `BrowseListColumn` /
/// `BrowseDetailTabs`; the model owns all I/O.
package struct BrowseView: View {
    /// The search is offered to the assistant only while Browse shows.
    @State private var isOnScreen = false
    @State private var model: BrowseModel
    @State private var selectionState = BrowseSelectionState()
    @State private var showAddNote = false
    @State private var showDrafts = false
    @State private var showAddImageOcclusion = false
    @State private var showTagSheet = false
    @State private var showTagsManager = false
    @State private var showDeleteConfirm = false
    @State private var pendingSwipeDelete: NoteRecord?

    // Power tools + batch destinations
    enum Sheet: Int, Hashable {
        case findDuplicates, findReplace, changeDeck, setDueDate, reposition
        case removeTags, forget, copyNote, export, changeNotetype, filteredDeck
        case columns, savedSearchManage, previewNav, noteChecker

        var id: Int { rawValue }
    }
    @State private var activeSheet: Sheet?
    @State private var notetypeFieldNames: [String] = []
    @State private var showSaveSearchPrompt = false
    @State private var saveSearchName = ""
    @State private var saveOverwritePending = false
    @State private var renameSearchFrom: String?
    @State private var renameSearchTo = ""
    #if os(iOS)
    @State private var preferredColumn: NavigationSplitViewColumn = .sidebar
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    #endif
    /// Settings from the sidebar footer when the source list is showing,
    /// or the combined list-column profile menu when that sidebar is hidden.
    @State private var accountDestination: AccountMenuDestination?
    @State private var batchScopeOverride: BatchScope?
    @State private var showImportPicker = false
    @State private var clearedTagsNotice: String?
    @FocusState private var searchFocused: Bool

    private struct BatchScope {
        var notes: Set<NoteID>
        var cards: Set<CardID>
    }

    @Dependency(\.notetypesService) private var notetypesService
    @Dependency(\.collectionStore) private var store
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    /// Present only on macOS, where Browse replaces the root sidebar.
    private let exit: BrowseExit?
    private let onCardsRestored: () -> Void
    private let requiredActivationID: UUID?

    package init(exit: BrowseExit? = nil) {
        self.init(model: BrowseModel(), exit: exit)
    }

    /// Modal entry from deck detail. The deck source is installed before the
    /// first search, so the sheet never flashes collection-wide results.
    package init(deck: DeckInfo, initialFilter: String = "", requiredActivationID: UUID? = nil,
                 onCardsRestored: @escaping () -> Void = {}) {
        self.init(model: BrowseModel(rootDeck: deck, initialFilter: initialFilter), exit: nil,
            requiredActivationID: requiredActivationID, onCardsRestored: onCardsRestored)
    }

    init(model: BrowseModel, exit: BrowseExit? = nil, requiredActivationID: UUID? = nil,
         onCardsRestored: @escaping () -> Void = {}) {
        _model = State(initialValue: model)
        self.exit = exit
        self.requiredActivationID = requiredActivationID
        self.onCardsRestored = onCardsRestored
        #if os(iOS)
        _preferredColumn = State(initialValue: model.rootDeck != nil ? .content : .sidebar)
        #endif
    }

    package var body: some View {
        let search = isOnScreen ? model.assistantSearchContext : nil
        AnyView(dialogChrome)
            .background { keyboardCommands }
            .onAppear { isOnScreen = true }
            .onDisappear { isOnScreen = false }
            // The note open in the inspector, then the search it came from:
            // deeper in a search, the chat is about both.
            .transformPreference(AssistantScreenContextKey.self) { value in
                if let search, !value.contains(where: { $0.id == search.id }) { value.append(search) }
            }
            .task { await appear() }
            // Identity includes text, source, mode, and sort. SwiftUI cancels
            // the previous run on change *and* when leaving Search, so a
            // stale result cannot land after the user has typed further or
            // switched tabs.
            .task(id: model.searchIdentity) {
                // Clear before the debounce as well as after the engine
                // publishes ids; otherwise a previous result can remain armed
                // while the new query is still being typed.
                selectionState.resetForResultChange()
                model.clearFocus()
                await model.performSearch(debounce: .milliseconds(250))
            }
            .onChange(of: model.searchIdentity) { _, _ in
                selectionState.resetForResultChange()
                model.clearFocus()
                batchScopeOverride = nil
                activeSheet = nil
                showTagSheet = false
                showDeleteConfirm = false
            }
            .onChange(of: model.source) { _, _ in
                // Two different sidebar sources can compose to the same query
                // string (for example a saved search and typed text), so the
                // source itself is also a selection boundary.
                selectionState.resetForResultChange()
                model.clearFocus()
                batchScopeOverride = nil
                activeSheet = nil
                showTagSheet = false
                showDeleteConfirm = false
            }
            .onChange(of: model.resultIdentity) { _, _ in
                // A refresh can return the same query with a different id
                // set (mutations, imports, sync). Treat that as a new result
                // domain too, not just a source/search text edit.
                selectionState.resetForResultChange()
            }
            .task(id: store.generation) {
                await model.refreshUndoStatus()
            }
            .onOpenURL { url in
                guard url.isFileURL else { return }
                _ = routeImportURLs([url])
            }
            #if os(iOS)
            // Select-mode batch actions live on the bottom bar. Hide the tab
            // bar so it cannot cover them (Mail hides its tab bar in Edit).
            .toolbarVisibility(
                selectionState.isSelectMode || hidesTabBarBelowLanding ? .hidden : .automatic,
                for: .tabBar
            )
            #endif
            .preference(key: AssistantEntryPlacementKey.self, value: assistantEntryPlacement)
    }

    /// Ask AI alone, without Quick Capture, wherever Browse's own bottom
    /// controls could meet the entry: iPad and Mac, and the iPhone screens
    /// below the landing (no tab bar, so no accessory row there).
    private var assistantEntryPlacement: AssistantEntryPlacement {
        #if os(iOS)
        horizontalSizeClass == .compact && !hidesTabBarBelowLanding ? .standard : .assistantOnly
        #else
        .assistantOnly
        #endif
    }

    /// Each layer of this screen — chrome, layout, the three split columns —
    /// is erased to `AnyView`. Unerased, every getter on the path carries the
    /// whole nested modifier type of the layers inside it, and a Debug build
    /// copies those resilient SwiftUI values onto the stack with dynamically
    /// sized allocations at each step. On iPad that exhausted the 1 MB
    /// main-thread stack while opening Browse (Mac's 8 MB stack hid it).
    private var layout: AnyView {
        AnyView(splitColumns)
    }

    // MARK: - Split

    /// Compact iPhone shows one column at a time. Search attached to the
    /// split lands on the list/detail column, so the source tree has no
    /// field. Put it on the sidebar and list columns instead. Regular
    /// width keeps one field on the split (Mail).
    private var usesColumnSearch: Bool {
        #if os(iOS)
        horizontalSizeClass != .regular
        #else
        false
        #endif
    }

    /// iPad three-column: the source sidebar is gone, so the combined
    /// profile + Settings control moves to the notes column — same idea as
    /// the adaptable tab bar collapsing.
    private var isBrowseSidebarHidden: Bool {
        #if os(iOS)
        columnVisibility == .doubleColumn || columnVisibility == .detailOnly
        #else
        false
        #endif
    }

    @ViewBuilder
    private var splitColumns: some View {
        if usesColumnSearch {
            splitView.navigationSplitViewStyle(.balanced)
        } else {
            #if os(iOS)
            ZStack {
                if accountDestination == nil {
                    withBrowseSearch(splitView.navigationSplitViewStyle(.balanced))
                } else {
                    // Same three-column split as browse — swapping to a
                    // two-column split treats `.doubleColumn` as "show the
                    // sidebar" and forces it open.
                    splitView.navigationSplitViewStyle(.balanced)
                }
                if accountDestination != nil, isBrowseSidebarHidden {
                    NavigationStack {
                        BrowseAccountDestination(destination: $accountDestination)
                    }
                    .amgiScreenCanvas()
                }
            }
            #else
            withBrowseSearch(splitView.navigationSplitViewStyle(.balanced))
            #endif
        }
    }

    @ViewBuilder
    private var splitView: some View {
        #if os(iOS)
        NavigationSplitView(
            columnVisibility: $columnVisibility,
            preferredCompactColumn: $preferredColumn
        ) {
            AnyView(sidebarPane)
        } content: {
            if accountDestination != nil, !isBrowseSidebarHidden {
                NavigationStack {
                    BrowseAccountDestination(destination: $accountDestination)
                }
            } else {
                AnyView(listPane)
            }
        } detail: {
            if accountDestination == nil {
                AnyView(detailPane)
            }
        }
        #else
        NavigationSplitView {
            AnyView(sidebarPane)
        } content: {
            AnyView(listPane)
        } detail: {
            AnyView(detailPane)
        }
        #endif
    }

    @ViewBuilder
    private var sidebarPane: some View {
        let column = BrowseSourceColumn(
            model: model,
            exit: exit,
            selection: selectionState,
            onSelectSource: {
                #if os(iOS)
                preferredColumn = .content
                #endif
            },
            onPresentSheet: { sheet, notes, cards in
                batchScopeOverride = BatchScope(notes: notes, cards: cards)
                if sheet == .export {
                    let noteIDs = Array(notes)
                    let cardIDs = Array(cards)
                    let scope: ExportScope = cardIDs.isEmpty
                        ? .notes(noteIDs, label: "Selected notes")
                        : .cards(cardIDs, label: "Selected cards")
                    ExportRequestRouter.shared.request(
                        scope: scope,
                        sourceName: "Browse",
                        itemCount: cardIDs.isEmpty ? noteIDs.count : cardIDs.count
                    )
                    selectionState.resetForResultChange()
                    batchScopeOverride = nil
                    activeSheet = nil
                } else {
                    activeSheet = sheet
                }
            },
            onPresentTagSheet: { notes, cards in
                batchScopeOverride = BatchScope(notes: notes, cards: cards)
                showTagSheet = true
            },
            onOpenNote: { id in
                Task {
                    await model.focus(noteID: id)
                    #if os(iOS)
                    preferredColumn = .detail
                    #endif
                }
            },
            collectionGeneration: store.generation
        )
        .appSidebarWidth()
        .navigationTitle("Browse")
        #if os(iOS)
        .toolbarRole(usesColumnSearch ? .automatic : .editor)
        #endif
        .toolbar { sidebarToolbar }
        #if os(macOS)
        column.accountSidebarFooter(open: $accountDestination)
        #else
        if usesColumnSearch {
            withBrowseSearch(column.accountMenu())
        } else if isBrowseSidebarHidden {
            column
        } else {
            column.accountSidebarFooter(open: $accountDestination)
        }
        #endif
    }

    @ViewBuilder
    private var listPane: some View {
        let pane = BrowseListColumn(
            model: model,
            selectionState: $selectionState,
            onSwipeDelete: { pendingSwipeDelete = $0 },
            onOpenDetail: {
                #if os(iOS)
                preferredColumn = .detail
                #endif
            },
            onRequestColumns: { activeSheet = .columns }
        )
        .splitListColumnWidth()
        .navigationTitle(sourceTitle)
        .navigationBarTitleDisplayMode(.inline)
        #if os(iOS)
        .toolbarRole(.editor)
        .navigationBarBackButtonHidden(selectionState.isSelectMode)
        .toolbarVisibility(
            selectionState.isSelectMode ? .hidden : .automatic,
            for: .tabBar
        )
        .toolbarVisibility(
            selectionState.isSelectMode ? .visible : .automatic,
            for: .bottomBar
        )
        #endif
        .toolbar { listToolbarContent }
        .dropDestination(for: String.self) { items, _ in
            dropTags(items)
        }
        .dropDestination(for: URL.self) { urls, _ in
            routeImportURLs(urls)
        }
        .fileImporter(
            isPresented: $showImportPicker,
            allowedContentTypes: AnkiImportFormat.supportedContentTypes
        ) { result in
            if case .success(let url) = result {
                ImportRequestRouter.shared.request(url)
            }
        }
        if usesColumnSearch {
            withBrowseSearch(pane)
        } else {
            #if os(iOS)
            if isBrowseSidebarHidden, !selectionState.isSelectMode {
                pane.accountMenuControl(
                    open: $accountDestination,
                    showsName: false
                )
            } else {
                pane
            }
            #else
            pane
            #endif
        }
    }

    private var previewNav: BrowsePreviewNav? {
        let ids = Array(model.ids.prefix(max(model.loadedCount, model.windowEnd, 1)))
        guard !ids.isEmpty else { return nil }
        let current: Int64? = model.mode == .cards
            ? model.focusedCardID?.rawValue
            : model.focusedNoteID
        // In notes mode the stepped-through ids are notes, not cards.
        let itemNoun = model.mode == .cards ? L10n.text("Card") : L10n.text("Note")
        return BrowsePreviewNav(ids: ids, currentID: current, itemNoun: itemNoun) { next in
            if model.mode == .cards {
                await model.focus(cardID: next)
            } else {
                await model.focus(noteID: next)
            }
        }
    }

    private var detailPane: some View {
        Group {
            if model.focusedNote != nil || model.focusedCard != nil {
                BrowseDetailTabs(
                    note: model.focusedNote,
                    notetypeName: model.focusedNote.flatMap { model.notetypeNames[$0.mid] },
                    infoCard: model.focusedCard,
                    firstCardID: model.focusedCardID,
                    deckID: model.activeDeck?.id,
                    onSaved: { Task { await model.performSearch() } },
                    onClose: {
                        model.clearFocus()
                        #if os(iOS)
                        preferredColumn = .content
                        #endif
                    },
                    previewNav: previewNav,
                    onShowDuplicates: { ids in
                        guard let query = BrowseSearchGrammar.noteIDs(ids), !query.isEmpty else { return }
                        // Duplicate warnings are collection-wide. Do not leave
                        // the current deck/tag source silently filtering the
                        // reveal set down to one scope.
                        model.source = .allDecks
                        model.searchText = query
                        activeSheet = nil
                    }
                )
                .id(model.focusedNote?.id ?? NoteID(0))
            } else {
                ContentUnavailableView(
                    "No Selection",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text(L10n.format("Select a %@ to view its details.", [L10n.key(rowNoun)]))
                )
                .navigationTitle("Details")
                #if os(iOS)
                .toolbarRole(.editor)
                #endif
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    /// iPhone: the tab bar belongs to Browse's landing screen (the source
    /// list) only. Screens pushed below it — a deck's notes, a note's
    /// details — hide it, as Mail and Notes do, so their own bottom
    /// controls never sit under it. Decided here, on the whole split: the
    /// collapsed split ignores a tab-bar visibility set inside a column.
    private var hidesTabBarBelowLanding: Bool {
        #if os(iOS)
        horizontalSizeClass == .compact && preferredColumn != .sidebar
        #else
        false
        #endif
    }

    // MARK: - Titles & search chrome

    private var rowNoun: String {
        model.mode == .notes ? "note" : "card"
    }

    /// Names what the list is scoped to, mirroring the sidebar selection.
    private var sourceTitle: String {
        model.title(for: model.source)
    }

    private var batchNotes: Set<NoteID> {
        batchScopeOverride?.notes ?? selectionState.selectedNoteIDs
    }

    private var batchCards: Set<CardID> {
        batchScopeOverride?.cards ?? selectionState.selectedCardIDs
    }

    private var selectModeTitle: String {
        #if os(macOS)
        selectionState.isSelectMode ? "Exit Edit Mode" : "Enter Edit Mode"
        #else
        selectionState.isSelectMode ? "Done Selecting" : "Select"
        #endif
    }

    private func routeImportURLs(_ urls: [URL]) -> Bool {
        guard let url = urls.first(where: {
            !$0.hasDirectoryPath && AnkiImportFormat(url: $0) != nil
        }) else {
            return false
        }
        ImportRequestRouter.shared.request(url)
        return true
    }

    private func dropTags(_ items: [String]) -> Bool {
        let tags = items.compactMap { item -> String? in
            guard item.hasPrefix(BrowseSource.tagDragPrefix) else { return nil }
            return String(item.dropFirst(BrowseSource.tagDragPrefix.count))
        }
        guard !tags.isEmpty else { return false }

        var notes = selectionState.selectedNoteIDs
        var cards = selectionState.selectedCardIDs
        if notes.isEmpty && cards.isEmpty {
            // Empty Select-mode is a no-op. A macOS peek (single click)
            // does not populate the batch sets, so fall back to the focused
            // row — that's the note the inspector is showing.
            if selectionState.isSelectMode { return false }
            if let nid = model.focusedNote?.id {
                notes = [nid]
            } else if let cid = model.focusedCardID {
                cards = [cid]
            } else {
                return false
            }
        }
        Task {
            for tag in tags {
                await model.addSidebarTagToSelection(tag, noteIDs: notes, cardIDs: cards)
            }
        }
        return true
    }

    private var searchPlacement: SearchFieldPlacement {
        #if os(macOS)
        return .toolbar
        #else
        return horizontalSizeClass == .compact
            ? .navigationBarDrawer(displayMode: .always)
            : .toolbar
        #endif
    }

    private var searchPrompt: String {
        switch model.source {
        case .allDecks:
            usesColumnSearch
                ? L10n.text("Search decks and notes…")
                : (model.mode == .notes
                    ? L10n.text("Search all notes…")
                    : L10n.text("Search all cards…"))
        default:
            L10n.format("Search in %@…", [sourceTitle])
        }
    }

    private func withBrowseSearch<V: View>(_ view: V) -> some View {
        view
            .searchable(
                text: $model.searchText,
                placement: searchPlacement,
                prompt: searchPrompt
            )
            .searchFocused($searchFocused)
            .onSubmit(of: .search) { model.commitSearchHistory() }
            .searchSuggestions {
                // Completions of the word being typed, from the user's own
                // notes, ahead of recent searches.
                ForEach(model.searchCompletions, id: \.self) { query in
                    Button {
                        model.searchText = query
                        model.commitSearchHistory()
                    } label: {
                        Label(query, systemImage: "magnifyingglass")
                    }
                    .searchCompletion(query)
                }
                ForEach(recentSuggestions, id: \.self) { query in
                    Button {
                        model.searchText = query
                        model.commitSearchHistory()
                    } label: {
                        Label(query, systemImage: "clock.arrow.circlepath")
                    }
                    .searchCompletion(query)
                }
            }
    }

    /// Mail's recents: all of them in an empty field, then only the ones
    /// that still extend what's typed — never a fixed list over live results.
    private var recentSuggestions: [String] {
        let typed = model.searchText.trimmingCharacters(in: .whitespaces).lowercased()
        let recents = typed.isEmpty
            ? model.recentQueries
            : model.recentQueries.filter {
                let query = $0.lowercased()
                return query != typed && query.contains(typed)
            }
        // Completions lead while typing; recents fill in without repeating them.
        let completions = Set(model.searchCompletions)
        return Array(recents.filter { !completions.contains($0) }.prefix(typed.isEmpty ? 8 : 3))
    }

    // MARK: - Keyboard

    /// Desktop browser keys: ⌃N/⌃P step through results (Anki's own),
    /// ⌘Home/⌘End jump to the first and last, ⌘F focuses search. Plain
    /// arrows and Home/End stay with the list and the note editor. Zero-size
    /// buttons so the shortcuts work wherever Browse is on screen.
    @ViewBuilder
    private var keyboardCommands: some View {
        Group {
            Button("Next Result") { Task { await stepResult(by: 1) } }
                .keyboardShortcut("n", modifiers: .control)
            Button("Previous Result") { Task { await stepResult(by: -1) } }
                .keyboardShortcut("p", modifiers: .control)
            Button("First Result") { Task { await focusResult(at: 0) } }
                .keyboardShortcut(.home, modifiers: .command)
            Button("Last Result") { Task { await focusResult(at: model.ids.count - 1) } }
                .keyboardShortcut(.end, modifiers: .command)
            Button("Find") { searchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    private var focusedResultIndex: Int? {
        let current: Int64? = model.mode == .notes ? model.focusedNoteID : model.focusedCardID?.rawValue
        return current.flatMap { model.ids.firstIndex(of: $0) }
    }

    private func stepResult(by delta: Int) async {
        let next = focusedResultIndex.map { $0 + delta } ?? (delta > 0 ? 0 : model.ids.count - 1)
        await focusResult(at: next)
    }

    private func focusResult(at index: Int) async {
        guard model.ids.indices.contains(index) else { return }
        await model.loadMoreIfNeeded(index: index)
        let id = model.ids[index]
        if model.mode == .notes {
            await model.focus(noteID: id)
        } else {
            await model.focus(cardID: id)
        }
    }

    // MARK: - Loading

    private func appear() async {
        await model.loadDecks()
        // Drill-in from a deck detail screen or an amgi://browse deep link.
        if model.rootDeck == nil, let request = BrowseLauncher.shared.consumeRequest() {
            if let deckID = request.deckID,
               let deck = model.allDecks.first(where: { $0.id.rawValue == deckID }) {
                model.source = .deck(deck.id)
            } else if let seed = request.query, !seed.isEmpty {
                if seed.hasPrefix("deck:"), let name = seed.dropFirst(5).trimmedQuoted,
                   let deck = model.allDecks.first(where: { $0.name == name }) {
                    model.source = .deck(deck.id)
                } else {
                    model.searchText = seed
                }
            }
        }
        await model.loadInitial()
        await model.refreshUndoStatus()
        await refreshNotetypeFields()
        #if os(iOS)
        // Compact NavigationSplitView follows List selection into the notes
        // column. Keep the source tree first unless this session is already
        // scoped (deck-detail sheet, deep link).
        if model.rootDeck != nil || model.source != .allDecks {
            preferredColumn = .content
        } else {
            preferredColumn = .sidebar
        }
        #endif
    }

    /// Union of field names across the effective scope (desktop Find &
    /// Replace / Find Duplicates picker source) — never just the first
    /// hydrated note's fields.
    private func refreshNotetypeFields() async {
        let names = await model.fieldNamesForScope(
            noteIDs: Array(selectionState.selectedNoteIDs),
            cardIDs: Array(selectionState.selectedCardIDs)
        )
        notetypeFieldNames = names
    }

    // MARK: - Dialogs & sheets
    //
    // Layered into small computed views on purpose: one chained expression
    // blows past the Swift type-checker's time budget. These wrap `layout`
    // so both compact (collapsed split) and regular (side-by-side) raise
    // the same sheets.

    private var dialogChrome: some View {
        AnyView(sheetChrome)
            .alert(
                clearedTagsNotice ?? "",
                isPresented: Binding(
                    get: { clearedTagsNotice != nil },
                    set: { if !$0 { clearedTagsNotice = nil } }
                )
            ) {
                Button("OK", role: .cancel) { clearedTagsNotice = nil }
            }
            .confirmationDialog(
                "Delete this note?",
                isPresented: Binding(
                    get: { pendingSwipeDelete != nil },
                    set: { if !$0 { pendingSwipeDelete = nil } }
                ),
                presenting: pendingSwipeDelete
            ) { note in
                Button("Delete", role: .destructive) {
                    Task {
                        await model.delete(note.id)
                        pendingSwipeDelete = nil
                    }
                }
                Button("Cancel", role: .cancel) {
                    pendingSwipeDelete = nil
                }
            } message: { _ in
                Text("You can undo this from More.")
            }
            .confirmationDialog(
                "Delete \(selectionState.count) note\(selectionState.count == 1 ? "" : "s")?",
                isPresented: $showDeleteConfirm
            ) {
                Button("Delete", role: .destructive) {
                    deleteSelected()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("You can undo this from More.")
            }
            .alert("Save current search", isPresented: $showSaveSearchPrompt) {
                TextField("Name", text: $saveSearchName)
                Button("Save") {
                    let name = saveSearchName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty,
                       model.savedSearches.searches.contains(where: { $0.name == name }) {
                        // Collision: confirm overwrite explicitly (desktop parity).
                        saveOverwritePending = true
                    } else {
                        model.saveCurrentQuery(as: name)
                        saveSearchName = ""
                    }
                }
                Button("Cancel", role: .cancel) { saveSearchName = "" }
            } message: {
                Text("Saved searches sync to every device via your collection config — other compatible apps see them too.")
            }
            .confirmationDialog(
                "“\(saveSearchName)” already exists. Overwrite it?",
                isPresented: $saveOverwritePending,
                titleVisibility: .visible
            ) {
                Button("Overwrite", role: .destructive) {
                    model.saveCurrentQuery(as: saveSearchName)
                    saveSearchName = ""
                    saveOverwritePending = false
                }
                Button("Cancel", role: .cancel) { saveOverwritePending = false }
            }
            .alert(
                "Couldn't finish that",
                isPresented: Binding(
                    get: { model.errorMessage != nil },
                    set: { if !$0 { model.errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) { model.errorMessage = nil }
            } message: {
                Text(model.errorMessage ?? "")
            }
    }

    private var sheetChrome: some View {
        layout
        .sheet(isPresented: $showAddNote) {
            AddNoteView {
                Task { await model.performSearch() }
            }
            .amgiSheetSize(.large)
        }
        .sheet(isPresented: $showDrafts) {
            NoteDraftsView(deckIDs: model.activeDeck.map { [$0.id.rawValue] })
                .amgiSheetSize(.form)
        }
        .sheet(isPresented: $showAddImageOcclusion) {
            AddImageOcclusionNoteView { Task { await model.performSearch() } }
                .amgiSheetSize(.form)
        }
        .sheet(isPresented: $showTagSheet) {
            BatchTagSheet(
                noteIDs: model.cachedNotesForSelection(
                    noteIDs: batchNotes,
                    cardIDs: batchCards
                ),
                cardIDs: batchCards,
                browseModel: model
            ) {
                Task {
                    selectionState.resetForResultChange()
                    batchScopeOverride = nil
                    await model.performSearch()
                }
            }
            .amgiSheetSize(.compact)
        }
        .sheet(isPresented: $showTagsManager) {
            NavigationStack {
                TagsView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showTagsManager = false }
                        }
                    }
            }
            .amgiSheetSize(.form)
        }
        .sheet(item: Binding<Sheet?>(
            get: { activeSheet },
            set: { activeSheet = $0 }
        )) { sheet in
            sheetBody(sheet)
                .amgiSheetSize(Self.sheetSize(for: sheet))
        }
    }

    /// macOS sheet size class per batch-action sheet.
    private static func sheetSize(for sheet: Sheet) -> AmgiSheetSize {
        switch sheet {
        case .noteChecker, .findDuplicates:
            return .large
        case .findReplace, .copyNote, .changeNotetype, .filteredDeck, .columns, .savedSearchManage:
            return .form
        case .changeDeck, .setDueDate, .reposition, .removeTags, .forget:
            return .compact
        case .export, .previewNav:
            return .form
        }
    }

    @ViewBuilder
    private func sheetBody(_ sheet: Sheet) -> some View {
        switch sheet {
        case .noteChecker:
            NoteCheckerView(
                scopeTitle: model.searchText.trimmingCharacters(in: .whitespaces).isEmpty
                    ? sourceTitle
                    : "“\(model.searchText.trimmingCharacters(in: .whitespaces))” in \(sourceTitle)",
                run: { await model.checkNotes() },
                onShow: { ids in
                    model.mode = .notes
                    openDuplicateGroup(ids)
                }
            )
        case .findDuplicates:
            FindDuplicatesView(
                notetypeFields: notetypeFieldNames,
                runExactScan: { field, text, noteIDs, cardIDs in
                    await model.exactDuplicateGroups(
                        field: field,
                        searchText: text,
                        scopeNoteIDs: noteIDs,
                        scopeCardIDs: cardIDs
                    )
                },
                runNearScan: { noteIDs, cardIDs in
                    await model.nearDuplicateGroups(
                        scopeNoteIDs: noteIDs,
                        scopeCardIDs: cardIDs
                    )
                },
                scopeNoteIDs: batchNotes,
                scopeCardIDs: batchCards,
                openGroup: { ids in openDuplicateGroup(ids.map { NoteID($0) }) },
                onTagDuplicates: { groups, noteIDs, cardIDs in
                    await model.tagDuplicateGroups(
                        groups,
                        tag: "duplicate",
                        scopeNoteIDs: noteIDs,
                        scopeCardIDs: cardIDs
                    )
                }
            )
        case .findReplace:
            FindReplaceSheet(
                fieldNames: notetypeFieldNames,
                selectionCount: batchNotes.count + (batchNotes.isEmpty ? batchCards.count : 0),
                resultCount: model.ids.count,
                onApply: { search, replacement, regex, matchCase, fieldName, tagsTarget, selectedOnly in
                    await model.findAndReplace(
                        search: search, replacement: replacement, regex: regex,
                        matchCase: matchCase, fieldName: fieldName, tagsTarget: tagsTarget,
                        scopeNoteIds: Array(batchNotes),
                        scopeCardIds: Array(batchCards),
                        selectedScopeOnly: selectedOnly
                    )
                }
            )
        case .changeDeck:
            ChangeDeckSheet(decks: model.allDecks) { deckId in
                let (notes, cards) = consumeBatchScope()
                Task { await model.changeDeckSelected(notes, cardIDs: Array(cards), deckId: deckId) }
            }
        case .setDueDate:
            SetDueDateSheet(initialExpression: model.lastSetDueExpression) { expression in
                let (notes, cards) = consumeBatchScope()
                Task { await model.setDueDateSelected(notes, cardIDs: Array(cards), expression: expression) }
            }
        case .reposition:
            RepositionSheet { start, step, randomize, shift in
                let (notes, cards) = consumeBatchScope()
                Task {
                    await model.repositionSelectedNotes(
                        notes, cardIDs: Array(cards),
                        start: start, step: step, randomize: randomize, shift: shift
                    )
                }
            }
        case .removeTags:
            RemoveTagsSheet(allTags: model.allTags) { tag in
                let (notes, cards) = consumeBatchScope()
                let resolved = await model.resolveTargetNotes(
                    cardIDs: Array(cards),
                    noteIDs: Array(notes)
                )
                Task { await model.removeTag(tag, from: Set(resolved)) }
            }
        case .forget:
            ForgetSheet { restorePosition, resetCounts in
                let (notes, cards) = consumeBatchScope()
                Task {
                    await model.forgetSelected(
                        notes, cardIDs: Array(cards),
                        restorePosition: restorePosition, resetCounts: resetCounts
                    )
                }
            }
        case .copyNote:
            CopyNoteSheet(
                noteIDs: Array(batchNotes),
                cardIDs: Array(batchCards),
                model: model
            )
        case .export:
            EmptyView()
        case .changeNotetype:
            ChangeNotetypeSheet(
                noteIDs: Array(batchNotes),
                cardIDs: Array(batchCards),
                model: model
            )
        case .filteredDeck:
            FilteredDeckSheet(query: model.buildQuery())
        case .columns:
            BrowserColumnsSheet(model: model)
        case .savedSearchManage:
            SavedSearchManageSheet(model: model)
        case .previewNav:
            EmptyView()
        }
    }

    private func openDuplicateGroup(_ noteIds: [NoteID]) {
        // Comma-separated `nid:` per the bundled parser (`check_id_list`:
        // digits and commas only — never `nid:(1 2)`).
        let fragment = BrowseSearchGrammar.noteIDs(noteIds) ?? ""
        model.searchText = fragment
        activeSheet = nil
    }

    // MARK: - Toolbars (Apple Mail Parity)

    @ToolbarContentBuilder
    private var sidebarToolbar: some ToolbarContent {
        if model.rootDeck != nil {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") { dismiss() }
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            SyncToolbarButton()
            Menu {
                Button {
                    showTagsManager = true
                } label: {
                    Label("Manage Tags…", systemImage: "tag")
                }
                Button {
                    Task {
                        if let removed = await model.clearUnusedTags() {
                            clearedTagsNotice = removed == 0
                                ? "Every tag is in use."
                                : "Removed \(removed) unused \(removed == 1 ? "tag" : "tags")."
                        }
                    }
                } label: {
                    Label("Clear Unused Tags", systemImage: "tag.slash")
                }
                Button {
                    activeSheet = .savedSearchManage
                } label: {
                    Label("Manage Saved Searches…", systemImage: "heart.text.square")
                }
                Button {
                    activeSheet = .filteredDeck
                } label: {
                    Label("Create Filtered Deck…", systemImage: "square.stack.3d.down.right")
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("Browse sources")
        }
    }

    @ToolbarContentBuilder
    private var listToolbarContent: some ToolbarContent {
        #if os(iOS)
        if selectionState.isSelectMode {
            selectModeNavigationItems
        } else {
            listDefaultTrailingItems
        }
        #else
        listDefaultTrailingItems
        #endif
        if selectionState.showsBatchActions {
            #if os(iOS)
            if horizontalSizeClass == .compact {
                selectionBottomToolbar
            } else {
                selectionRegularToolbar
            }
            #else
            selectionRegularToolbar
            #endif
        }
    }

    #if os(iOS)
    @ToolbarContentBuilder
    private var selectModeNavigationItems: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(allResultsSelected ? "Deselect All" : "Select All") {
                toggleSelectAllResults()
            }
            .disabled(model.ids.isEmpty)
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") {
                selectionState.exitSelectMode()
            }
            .fontWeight(.semibold)
            .tint(palette.accent)
        }
    }
    #endif

    @ToolbarContentBuilder
    private var listDefaultTrailingItems: some ToolbarContent {
        // On iPad every toolbar item's content is erased to `AnyView`:
        // unerased, the toolbar's generic type nests every menu, section
        // and button, and resolving that metadata recursed deep enough to
        // overflow the iPad's main-thread stack on navigating to Browse
        // (the Mac's larger stack hid it). On macOS the concrete `Menu`
        // must stay: a type-erased Menu in a toolbar misroutes item taps
        // (clicking "Add Note" ran "Add Image Occlusion").
        ToolbarItem(placement: .topBarTrailing) {
            #if os(iOS)
            AnyView(addMenu)
            #else
            addMenu
            #endif
        }
        ToolbarItem(placement: .topBarTrailing) {
            #if os(iOS)
            AnyView(toolsMenu)
            #else
            toolsMenu
            #endif
        }
    }

    private var addMenu: some View {
        Menu {
            Button("Add Note") { showAddNote = true }
            Button("Add Image Occlusion") { showAddImageOcclusion = true }
            Divider()
            Button("Import…", systemImage: "square.and.arrow.down") {
                showImportPicker = true
            }
        } label: {
            Image(systemName: "plus")
        }
        .accessibilityLabel("Add or import")
    }

    private var toolsMenu: some View {
        Menu {
            Section {
                Button {
                    Task { await model.undoLast() }
                } label: {
                    Label(model.undoMenuTitle, systemImage: "arrow.uturn.backward")
                }
                .disabled(!model.canUndo)
                .keyboardShortcut("z", modifiers: .command)
                Button {
                    Task { await model.redoLast() }
                } label: {
                    Label(model.redoMenuTitle, systemImage: "arrow.uturn.forward")
                }
                .disabled(!model.canRedo)
                .keyboardShortcut("z", modifiers: [.command, .shift])
            }
            toolsSection
            selectionSection
            saveSearchSection
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("Browse tools")
    }

    @ViewBuilder
    private var toolsSection: some View {
        Button {
            activeSheet = .columns
        } label: {
            Label("Columns…", systemImage: "tablecells")
        }
        Button {
            showDrafts = true
        } label: {
            Label("Drafts", systemImage: "doc.text")
        }
        Button {
            Task { await refreshNotetypeFields() }
            activeSheet = .findDuplicates
        } label: {
            Label("Find Duplicates…", systemImage: "square.on.square.dashed")
        }
        Button {
            Task { await refreshNotetypeFields() }
            activeSheet = .findReplace
        } label: {
            Label("Find & Replace…", systemImage: "arrow.2.squarepath")
        }
        Button {
            activeSheet = .noteChecker
        } label: {
            Label("Check Notes…", systemImage: "checklist")
        }
        Button {
            activeSheet = .filteredDeck
        } label: {
            Label("Create Filtered Deck…", systemImage: "square.stack.3d.down.right")
        }
        Button {
            activeSheet = .savedSearchManage
        } label: {
            Label("Manage Saved Searches…", systemImage: "heart.text.square")
        }
    }

    @ViewBuilder
    private var selectionSection: some View {
        Section("Selection") {
            Button {
                if selectionState.isSelectMode {
                    selectionState.exitSelectMode()
                } else {
                    selectionState.enterSelectMode()
                }
            } label: {
                Label(selectModeTitle, systemImage: selectionState.isSelectMode ? "checkmark.circle.fill" : "checkmark.circle")
            }
            .disabled(model.ids.isEmpty)
            .keyboardShortcut("e", modifiers: .command)
            Button {
                selectAllResults()
            } label: {
                Label("Select All Results", systemImage: "checkmark.square")
            }
            .disabled(model.ids.isEmpty)
            .keyboardShortcut("a", modifiers: .command)
            Button {
                invertSelection()
            } label: {
                Label("Invert Selection", systemImage: "arrow.left.arrow.right")
            }
            .disabled(model.ids.isEmpty)
            .keyboardShortcut("a", modifiers: [.command, .shift])
            Button {
                Task { await revealSiblings() }
            } label: {
                Label("Select Sibling Cards", systemImage: "square.on.square")
            }
            .disabled(selectionState.isEmpty)
            Button {
                model.searchText = "deck:current"
            } label: {
                Label("Current Deck", systemImage: "book")
            }
        }
    }

    @ViewBuilder
    private var saveSearchSection: some View {
        Section("Saved searches") {
            ForEach(model.savedSearches.searches) { saved in
                Button {
                    model.source = .saved(saved.name)
                } label: {
                    Label(saved.name, systemImage: "heart")
                }
            }
            if !model.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                Button("Save current search…") {
                    saveSearchName = ""
                    showSaveSearchPrompt = true
                }
            }
        }
    }

    /// Compact iPhone/iPad-width selection mode keeps the familiar bottom
    /// action bar. It is intentionally not used on a regular Mac/iPad split,
    /// where a bottom bar consumes the detail pane's vertical space and
    /// makes the window feel like a phone.
    @ToolbarContentBuilder
    private var selectionBottomToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .bottomBar) {
            Button {
                suspendSelected()
            } label: {
                Label("Suspend", systemImage: "pause.circle")
            }
            .disabled(selectionState.isEmpty)

            flagMenu

            Button {
                showTagSheet = true
            } label: {
                Label("Tags", systemImage: "tag")
            }
            .disabled(selectionState.isEmpty)
        }
        if #available(iOS 26.0, macOS 26.0, *) {
            ToolbarSpacer(.flexible, placement: .bottomBar)
        }
        ToolbarItem(placement: .bottomBar) {
            batchOverflowMenu
        }
    }

    /// Regular-width split layouts put batch commands in the window toolbar.
    /// The three visible commands mirror the compact bar; everything else
    /// remains in the overflow menu so a narrow desktop window never grows a
    /// second phone-sized action shelf.
    @ToolbarContentBuilder
    private var selectionRegularToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                suspendSelected()
            } label: {
                Label("Suspend", systemImage: "pause.circle")
            }
            .disabled(selectionState.isEmpty)

            flagMenu

            Button {
                showTagSheet = true
            } label: {
                Label("Tags", systemImage: "tag")
            }
            .disabled(selectionState.isEmpty)
        }
        ToolbarItem(placement: .topBarTrailing) {
            batchOverflowMenu
        }
    }

    /// Flags rendered with their semantic hues (Anki's seven brand colors —
    /// constants on purpose; card states stay palette-driven).
    private var flagMenu: AnyView {
        AnyView(Menu {
            flagButton(value: 1, label: "Red", color: BrowseFlagSwatch.color(for: 1) ?? .red)
            flagButton(value: 2, label: "Orange", color: BrowseFlagSwatch.color(for: 2) ?? .orange)
            flagButton(value: 3, label: "Green", color: BrowseFlagSwatch.color(for: 3) ?? .green)
            flagButton(value: 4, label: "Blue", color: BrowseFlagSwatch.color(for: 4) ?? .blue)
            flagButton(value: 5, label: "Pink", color: BrowseFlagSwatch.color(for: 5) ?? .pink)
            flagButton(value: 6, label: "Turquoise", color: BrowseFlagSwatch.color(for: 6) ?? .cyan)
            flagButton(value: 7, label: "Purple", color: BrowseFlagSwatch.color(for: 7) ?? .purple)
            Divider()
            Button {
                applyFlag(0)
            } label: {
                Label("Clear flag", systemImage: "flag.slash")
            }
        } label: {
            Label("Flag", systemImage: "flag")
        }
        .disabled(selectionState.isEmpty))
    }

    private func flagButton(value: UInt32, label: String, color: Color) -> some View {
        Button {
            applyFlag(value)
        } label: {
            HStack {
                Image(systemName: "flag.fill").foregroundStyle(color)
                Text(label)
            }
        }
    }

    /// Remaining batch actions in one scrollable menu — no nested `Menu`s,
    /// and nothing that's already on the bar (Suspend / Flag / Tags).
    private var batchOverflowMenu: AnyView {
        AnyView(Menu {
            Section {
                Button {
                    let notes = batchNotes, cards = batchCards
                    Task { await model.addToShelf(noteIDs: notes, cardIDs: cards) }
                } label: {
                    Label("Add to Shelf", systemImage: "tray.and.arrow.down")
                }
                if model.source == .shelf {
                    Button {
                        let notes = batchNotes, cards = batchCards
                        Task { await model.removeFromShelf(noteIDs: notes, cardIDs: cards) }
                    } label: {
                        Label("Remove from Shelf", systemImage: "tray.and.arrow.up")
                    }
                }
            }
            Section {
                Button {
                    unsuspendSelected()
                } label: {
                    Label("Unsuspend / Unbury", systemImage: "play.circle")
                }
                Button {
                    burySelected()
                } label: {
                    Label("Bury Until Tomorrow", systemImage: "archivebox")
                }
                Button {
                    activeSheet = .forget
                } label: {
                    Label("Forget…", systemImage: "arrow.counterclockwise")
                }
                Button {
                    activeSheet = .reposition
                } label: {
                    Label("Reposition New Cards…", systemImage: "list.number")
                }
                Button {
                    activeSheet = .setDueDate
                } label: {
                    Label("Set Due Date…", systemImage: "calendar")
                }
                Button {
                    activeSheet = .changeDeck
                } label: {
                    Label("Change Deck…", systemImage: "rectangle.stack")
                }
            }

            Section("Grade Now") {
                ForEach([(Rating.again, "Again"), (.hard, "Hard"), (.good, "Good"), (.easy, "Easy")],
                        id: \.1) { rating, label in
                    Button(label) { applyGradeNow(rating) }
                }
            }

            Section {
                Button {
                    let notes = selectionState.selectedNoteIDs
                    let cards = selectionState.selectedCardIDs
                    Task { await model.toggleMarkSelected(notes, cardIDs: Array(cards)) }
                } label: {
                    Label("Mark", systemImage: "star")
                }
                Button {
                    activeSheet = .removeTags
                } label: {
                    Label("Remove Tags", systemImage: "tag.slash")
                }
                Button {
                    activeSheet = .copyNote
                } label: {
                    Label("Create Copy…", systemImage: "doc.on.doc")
                }
                Button {
                    let notes = Array(selectionState.selectedNoteIDs)
                    let cards = Array(selectionState.selectedCardIDs)
                    let scope: ExportScope = cards.isEmpty
                        ? .notes(notes, label: "Selected notes")
                        : .cards(cards, label: "Selected cards")
                    ExportRequestRouter.shared.request(
                        scope: scope,
                        sourceName: "Browse",
                        itemCount: cards.isEmpty ? notes.count : cards.count
                    )
                } label: {
                    Label("Export Selected…", systemImage: "square.and.arrow.up")
                }
                Button {
                    activeSheet = .changeNotetype
                } label: {
                    Label("Change Note Type…", systemImage: "arrow.triangle.2.circlepath.doc")
                }
            }

            Section {
                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuIndicator(.hidden)
        .disabled(selectionState.isEmpty)
        .accessibilityLabel("More actions"))
    }

    private func consumeBatchScope() -> (Set<NoteID>, Set<CardID>) {
        let notes = batchNotes
        let cards = batchCards
        // A sidebar mass action is a different scope from the list selection;
        // clear the latter after capturing its explicit override as well.
        selectionState.resetForResultChange()
        batchScopeOverride = nil
        return (notes, cards)
    }

    private func applyGradeNow(_ rating: Rating) {
        let notes = selectionState.selectedNoteIDs
        let cards = selectionState.selectedCardIDs
        selectionState.exitSelectMode()
        Task { await model.gradeNowSelectedNotes(notes, cardIDs: Array(cards), rating: rating) }
    }

    // MARK: - Selection actions

    /// Capture the current selection, drop out of select mode for snappy
    /// feedback, then run the batch mutation on the model.
    private func suspendSelected() {
        let notes = selectionState.selectedNoteIDs
        let cards = selectionState.selectedCardIDs
        selectionState.exitSelectMode()
        Task { await model.suspendSelected(notes, cardIDs: Array(cards)) }
    }

    private func unsuspendSelected() {
        let notes = selectionState.selectedNoteIDs
        let cards = Array(selectionState.selectedCardIDs)
        selectionState.exitSelectMode()
        Task {
            let restored = await AnkiBackend.$requiredCollectionActivationID.withValue(requiredActivationID) {
                await model.unSuspendSelected(notes, cardIDs: cards)
            }
            if restored { onCardsRestored() }
        }
    }

    private func burySelected() {
        let notes = selectionState.selectedNoteIDs
        let cards = selectionState.selectedCardIDs
        selectionState.exitSelectMode()
        Task { await model.burySelected(notes, cardIDs: Array(cards)) }
    }

    private func applyFlag(_ value: UInt32) {
        let notes = selectionState.selectedNoteIDs
        let cards = selectionState.selectedCardIDs
        selectionState.exitSelectMode()
        Task { await model.flagSelected(notes, cardIDs: Array(cards), value: value) }
    }

    private func deleteSelected() {
        let notes = selectionState.selectedNoteIDs
        let cards = selectionState.selectedCardIDs
        selectionState.exitSelectMode()
        Task {
            let resolved = await model.resolveTargetNotes(
                cardIDs: Array(cards),
                noteIDs: Array(notes)
            )
            await model.deleteSelected(Set(resolved))
        }
    }

    // MARK: - Selection commands (P2)

    private func selectAllResults() {
        switch model.mode {
        case .notes:
            selectionState.selectedNoteIDs = Set(model.allResultNoteIDs)
            selectionState.selectedCardIDs = []
        case .cards:
            selectionState.selectedCardIDs = Set(model.allResultCardIDs)
            selectionState.selectedNoteIDs = []
        }
        selectionState.isSelectMode = true
    }

    private var allResultsSelected: Bool {
        switch model.mode {
        case .notes:
            let all = model.allResultNoteIDs
            return !all.isEmpty && selectionState.selectedNoteIDs.count == all.count
        case .cards:
            let all = model.allResultCardIDs
            return !all.isEmpty && selectionState.selectedCardIDs.count == all.count
        }
    }

    private func toggleSelectAllResults() {
        if allResultsSelected {
            selectionState.clearSelectionKeepingMode()
        } else {
            selectAllResults()
        }
    }

    private func invertSelection() {
        switch model.mode {
        case .notes:
            let all = Set(model.allResultNoteIDs)
            selectionState.selectedNoteIDs = all.subtracting(selectionState.selectedNoteIDs)
            selectionState.selectedCardIDs = []
        case .cards:
            let all = Set(model.allResultCardIDs)
            selectionState.selectedCardIDs = all.subtracting(selectionState.selectedCardIDs)
            selectionState.selectedNoteIDs = []
        }
        selectionState.isSelectMode = true
    }

    /// Desktop "select notes / reveal siblings": expand the current note
    /// selection to all sibling cards (cards mode) for inspection.
    private func revealSiblings() async {
        let notes = Array(selectionState.selectedNoteIDs)
        var cards = Array(selectionState.selectedCardIDs)
        if !notes.isEmpty {
            let siblings = await model.siblingCards(of: notes)
            cards = Array(Set(cards + siblings))
        } else if !cards.isEmpty {
            let derived = await model.noteIDsOfCards(cards)
            let siblings = await model.siblingCards(of: derived)
            cards = Array(Set(siblings))
        }
        guard !cards.isEmpty else { return }
        if model.mode == .cards {
            selectionState.selectedCardIDs = Set(cards)
        } else {
            // Notes mode stays note-scoped; siblings are a card-mode concept.
            model.mode = .cards
            selectionState.selectedCardIDs = Set(cards)
            selectionState.selectedNoteIDs = []
        }
        selectionState.isSelectMode = true
    }
}

private extension Substring {
    /// Unwraps a quoted fragment like `"A::B"` → A::B.
    var trimmedQuoted: String? {
        let s = trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        return s.isEmpty ? nil : s
    }
}

#if os(iOS)
/// Settings (or Profiles) as the trailing column of a two-column Browse
/// split. Back clears the destination so the three-column browse returns.
private struct BrowseAccountDestination: View {
    @Binding var destination: AccountMenuDestination?
    @Environment(\.accountMenuProvider) private var provider

    var body: some View {
        if let destination, let provider {
            provider.destination(for: destination)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            self.destination = nil
                        } label: {
                            Label("Browse", systemImage: "chevron.backward")
                        }
                    }
                }
        }
    }
}
#endif

// MARK: - Preview

#if DEBUG
@MainActor
private func previewBrowseModel() -> BrowseModel {
    let model = BrowseModel()
    let seeded: [(Int64, String, String)] = [
        (1, "vocab", "안녕하세요 — hello"),
        (2, "marked grammar", "Bonjour le monde"),
        (3, "", "The quick brown fox jumps over the lazy dog"),
    ]
    let mods: [Int64: Int64] = [1: 1_700_000_300, 2: 1_700_000_200, 3: 1_700_000_100]
    var records: [Int64: NoteRecord] = [:]
    var ids: [Int64] = []
    for seed in seeded {
        let (id, tags, text) = seed
        records[id] = NoteRecord(
            id: NoteID(id), guid: "g\(id)", mid: NotetypeID(1), mod: mods[id] ?? 0,
            tags: tags, flds: "", sfld: text, csum: 0
        )
        ids.append(id)
    }
    model.seedPreview(ids: ids, records: records)
    model.allTags = ["vocab", "grammar", "marked"]
    return model
}

#Preview("Browse list") {
    NavigationStack {
        BrowseListColumn(
            model: previewBrowseModel(),
            selectionState: .constant(BrowseSelectionState()),
            onSwipeDelete: { _ in }
        )
        .navigationTitle("All Decks")
        .navigationBarTitleDisplayMode(.inline)
    }
}
#endif

extension BrowseView.Sheet: Identifiable {}
