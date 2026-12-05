// AmgiApp/Sources/Browse/BrowseListColumn.swift
import SwiftUI
import AmgiAppCore
import AmgiAppShared
import AppIntents
import AmgiUI
import AnkiKit
import AnkiClients
import Dependencies
import AmgiTheme

/// Middle column: the notes/cards list plus its own header bar.
///
/// Mode and sort live in the header rather than the window toolbar. As
/// `.principal` toolbar items they rendered above whichever column SwiftUI
/// felt like, and the mode picker was duplicated inside the sort menu.
///
/// Selection is platform-shaped: macOS uses a multi-select `List(selection:)`
/// (⌘-click / ⇧-click, like Mail and desktop Anki), while iOS uses
/// single-selection to drive the collapsed split view's push. Long-press
/// applies a per-row context menu (same as the source column). Batch select
/// is an explicit mode from the overflow Select item.
struct BrowseListColumn: View {
    @Environment(\.palette) private var palette
    @Bindable var model: BrowseModel
    @Binding var selectionState: BrowseSelectionState
    let onSwipeDelete: (NoteRecord) -> Void
    /// Compact NavigationStack only: after focusing a row, push the detail
    /// route. Nil on the split-view path, where `List(selection:)` already
    /// drives the inspector column.
    var onOpenDetail: (() -> Void)? = nil
    /// Reveal a detail column after an explicit row action. On macOS this is
    /// also used when the inspector was hidden by the user.
    var onRequestDetails: (() -> Void)? = nil
    /// Opens the "Columns…" picker (the configured engine column set). The
    /// Table display reaches it from its header context menu on macOS.
    var onRequestColumns: (() -> Void)? = nil

    #if os(macOS)
    @State private var multiSelection: Set<Int64> = []
    #else
    /// Table display selection on iOS: a tap focuses the row and pushes
    /// detail, same as a Rows-mode tap. macOS uses the multi-selection above.
    @State private var tableSelection: Set<Int64> = []
    #endif
    @AppStorage("browse.display") private var displayRaw = BrowseDisplay.rows.rawValue
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var gridWidth: CGFloat = 0

    /// Stored display, resolved against the current width: a persisted
    /// `.table` on compact width (iPhone) falls back to `.rows`.
    private var display: BrowseDisplay {
        BrowseDisplay(rawValue: displayRaw)?.resolved(for: horizontalSizeClass) ?? .rows
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let error = model.searchError {
                searchErrorBanner(error)
            }
            Divider()
            statefulContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .amgiScreenCanvas()
        #if os(macOS)
        .onChange(of: multiSelection) { _, new in applySelection(new) }
        .onChange(of: model.mode) { _, _ in
            multiSelection = []
            selectionState.resetForResultChange()
            model.loadViewPrefs()
            model.persistViewPrefs()
            Task { await model.activateConfiguredColumns() }
        }
        .onChange(of: model.sortOrder) { _, _ in
            multiSelection = []
            selectionState.resetForResultChange()
            model.persistViewPrefs()
        }
        .onChange(of: model.searchIdentity) { _, _ in
            multiSelection = []
            selectionState.resetForResultChange()
        }
        .onChange(of: model.source) { _, _ in
            multiSelection = []
            selectionState.resetForResultChange()
        }
        .onChange(of: model.resultIdentity) { _, _ in
            multiSelection = []
        }
        .onChange(of: selectionState) { old, new in
            // Batch actions clear the view-owned state. Clear the native
            // multi-selection too, otherwise the next List update can
            // immediately republish the old rows. A one-row peek is kept
            // because it intentionally leaves Select mode.
            if old.isSelectMode && !new.isSelectMode {
                multiSelection = []
            } else if new.isEmpty && multiSelection.count > 1 {
                multiSelection = []
            }
        }
        #else
        .onChange(of: model.mode) { _, _ in
            selectionState.resetForResultChange()
            model.loadViewPrefs()
            model.persistViewPrefs()
            Task { await model.activateConfiguredColumns() }
        }
        .onChange(of: model.sortOrder) { _, _ in
            selectionState.resetForResultChange()
            model.persistViewPrefs()
        }
        .onChange(of: model.searchIdentity) { _, _ in
            selectionState.resetForResultChange()
        }
        .onChange(of: model.source) { _, _ in
            selectionState.resetForResultChange()
        }
        .onChange(of: model.resultIdentity) { _, _ in
            selectionState.resetForResultChange()
        }
        #endif
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            Picker("Show", selection: $model.mode) {
                ForEach(BrowseModel.Mode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel("Show notes or cards")

            Spacer(minLength: 8)

            if model.isLoading {
                ProgressView()
                    .controlSize(.small)
            } else {
                // One line, falling back to the bare number: in a tight
                // column the count is offered almost no width, and wrapping
                // text grows a glyph-per-line column tall enough to stretch
                // the whole header.
                ViewThatFits(in: .horizontal) {
                    Text(countLabel)
                    Text(model.ids.count, format: .number.locale(L10n.locale))
                }
                .amgiFont(.caption)
                .monospacedDigit()
                .foregroundStyle(palette.textSecondary)
                .lineLimit(1)
                .accessibilityLabel(selectionSummary)
            }

            #if os(macOS)
            Button {
                if selectionState.isSelectMode {
                    selectionState.exitSelectMode()
                } else {
                    selectionState.enterSelectMode()
                }
            } label: {
                Label(
                    selectionState.isSelectMode ? "Exit Edit Mode" : "Enter Edit Mode",
                    systemImage: selectionState.isSelectMode ? "checkmark.circle.fill" : "checkmark.circle"
                )
                .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help(selectionState.isSelectMode ? "Done selecting" : "Select notes")
            .accessibilityLabel(selectionState.isSelectMode ? "Exit edit mode" : "Enter edit mode")
            .keyboardShortcut("e", modifiers: .command)
            .disabled(model.ids.isEmpty)
            #endif

            Menu {
                Picker("View as", selection: $displayRaw) {
                    ForEach(BrowseDisplay.offered(for: horizontalSizeClass)) { mode in
                        Label(mode.title, systemImage: mode.systemImage).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label("View as", systemImage: display.systemImage)
                    .labelStyle(.iconOnly)
            }
            .fixedSize()
            .help("Rows, waterfall, grid, or table")

            Menu {
                Picker("Sort by", selection: $model.sortOrder) {
                    ForEach(BrowseModel.SortOrder.allCases) { order in
                        Text(order.label).tag(order)
                    }
                }
                Divider()
                Button {
                    model.toggleSortDirection()
                } label: {
                    Label(
                        model.effectiveSortReverse ? "Sort descending" : "Sort ascending",
                        systemImage: model.effectiveSortReverse ? "arrow.down" : "arrow.up"
                    )
                }
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
                    .labelStyle(.iconOnly)
            }
            .fixedSize()
            .help("Sort (column and direction persist per mode)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var countLabel: String {
        let count = model.ids.count
        let base: String
        if model.mode == .notes {
            base = count == 1 ? L10n.text("1 note") : L10n.format("%lld notes", [count])
        } else {
            base = count == 1 ? L10n.text("1 card") : L10n.format("%lld cards", [count])
        }
        if selectionState.isEmpty { return base }
        return "\(base) · \(L10n.format("%lld selected", [selectionState.count]))"
    }

    private var selectionSummary: String {
        let count = model.ids.count
        if selectionState.isEmpty { return L10n.format("%lld results", [count]) }
        return L10n.format("%lld results, %lld selected", [count, selectionState.count])
    }

    private func searchErrorBanner(_ error: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(palette.warning)
            Text(error)
                .amgiFont(.caption)
                .foregroundStyle(palette.textPrimary)
                .lineLimit(2)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(palette.warning.opacity(0.12))
    }

    // MARK: - Selection

    /// macOS multi-select feeds the batch toolbar; a lone selection focuses
    /// the detail column instead. Keeping the inspector pinned to the last
    /// single selection avoids it flickering through a ⇧-click range.
    /// Cards mode publishes card IDs directly (upstream parity) so sibling
    /// cards are never pulled in; notes mode publishes note IDs.
    #if os(macOS)
    private func applySelection(_ ids: Set<Int64>) {
        // A single click is a peek, not a batch scope: publishing it would
        // silently narrow Find & Replace (which falls back to all results
        // when nothing is selected) to that one row.
        switch model.mode {
        case .notes:
            selectionState.selectedNoteIDs = ids.count > 1 || selectionState.isSelectMode
                ? Set(ids.map { NoteID($0) })
                : []
            selectionState.selectedCardIDs = []
        case .cards:
            selectionState.selectedCardIDs = ids.count > 1 ? Set(ids.map { CardID($0) }) : Set(ids.map { CardID($0) })
            selectionState.selectedNoteIDs = []
            // Single-card peek must still arm card scope (sibling-card
            // toolbar hid before because it required >1 *note* id).
            if ids.count == 1, let only = ids.first {
                Task {
                    await focusRow(only)
                    onRequestDetails?()
                }
                return
            }
        }
        if ids.count == 1, let only = ids.first {
            Task {
                await focusRow(only)
                onRequestDetails?()
            }
        }
    }
    #endif

    private func focusRow(_ idRaw: Int64) async {
        switch model.mode {
        case .notes: await model.focus(noteID: idRaw)
        case .cards: await model.focus(cardID: idRaw)
        }
    }

    /// Select-mode toggle for one result row, shared by every row
    /// presentation (Rows and Table). Keeps the native macOS selection in
    /// sync with `selectionState`.
    private func toggleRowSelection(_ idRaw: Int64) {
        switch model.mode {
        case .notes:
            let noteID = NoteID(idRaw)
            if selectionState.isSelectMode {
                selectionState.toggle(noteID)
                #if os(macOS)
                if selectionState.contains(noteID) {
                    multiSelection.insert(idRaw)
                } else {
                    multiSelection.remove(idRaw)
                }
                #endif
            } else {
                selectionState.enterSelectMode(preselect: noteID)
                #if os(macOS)
                multiSelection.insert(idRaw)
                #endif
            }
        case .cards:
            let cardID = CardID(idRaw)
            if selectionState.isSelectMode {
                selectionState.toggle(card: cardID)
                #if os(macOS)
                if selectionState.contains(card: cardID) {
                    multiSelection.insert(idRaw)
                } else {
                    multiSelection.remove(idRaw)
                }
                #endif
            } else {
                selectionState.enterSelectMode(preselectCard: cardID)
                #if os(macOS)
                multiSelection = [idRaw]
                #endif
            }
        }
    }

    /// iOS-only: the hand-rolled checkmark list. macOS never enters it —
    /// ⌘-click on the native list is the desktop idiom.
    private var showsCheckmarks: Bool {
        #if os(macOS)
        false
        #else
        selectionState.isSelectMode
        #endif
    }

    /// The row is highlighted by the native multi-selection on macOS; its
    /// trailing actions must stay legible on the accent fill.
    private func isRowSelected(_ idRaw: Int64) -> Bool {
        #if os(macOS)
        return multiSelection.contains(idRaw)
        #else
        return false
        #endif
    }

    // MARK: - Content

    @ViewBuilder
    private var statefulContent: some View {
        // The table has no "Suggested" section; it would draw an empty pane
        // for a search that has suggestions alone.
        let showsSuggestions = display != .table && !model.visibleSuggestedIDs.isEmpty
        if model.ids.isEmpty && !showsSuggestions && !model.isLoading {
            emptyState
        } else {
            itemList
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        let query = model.searchText.trimmingCharacters(in: .whitespaces)
        if query.isEmpty {
            ContentUnavailableView(
                "No \(model.mode.title)",
                systemImage: "tray",
                description: Text("This selection has no \(model.mode.title.lowercased()) yet.")
            )
        } else {
            ContentUnavailableView.search(text: query)
        }
    }

    @ViewBuilder
    private var itemList: some View {
        switch display {
        case .rows: rowList
        case .grid, .waterfall: tileScroll
        case .table: tableView
        }
    }

    @ViewBuilder
    private var rowList: some View {
        #if os(macOS)
        List(selection: $multiSelection) { listRows }
            .scrollContentBackground(.hidden)
        #else
        List { listRows }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
        #endif
    }

    @ViewBuilder
    private var listRows: some View {
        let suggested = model.visibleSuggestedIDs
        if suggested.isEmpty {
            directRows
        } else {
            // Mail's search layout: what matched, then what is close in
            // meaning. Headers only appear when there is something to split.
            if !model.ids.isEmpty {
                Section {
                    directRows
                } header: {
                    resultsHeader("Matches", count: model.ids.count)
                }
            }
            if !model.hasMorePages {
                Section {
                    ForEach(suggested, id: \.self) { idRaw in
                        if let note = model.suggestedNote(at: idRaw) {
                            noteRow(note, index: Int.min)
                                .tag(idRaw)
                        }
                    }
                } header: {
                    resultsHeader("Suggested", count: nil)
                }
            }
        }
    }

    @ViewBuilder
    private var directRows: some View {
        ForEach(Array(model.ids.prefix(model.loadedCount).enumerated()),
                id: \.element) { index, idRaw in
            row(for: idRaw, index: index)
                .tag(idRaw)
        }

        if model.hasMorePages || model.isLoading {
            HStack {
                Spacer()
                ProgressView()
                Spacer()
            }
            .selectionDisabled()
        }
    }

    private func resultsHeader(_ title: LocalizedStringKey, count: Int?) -> some View {
        HStack {
            Text(title)
            Spacer()
            if let count {
                Text(count, format: .number)
                    .monospacedDigit()
                    .foregroundStyle(palette.textSecondary)
            }
        }
    }

    // MARK: - Rows

    @ViewBuilder
    private func row(for idRaw: Int64, index: Int) -> some View {
        switch model.mode {
        case .notes:
            if let note = model.note(at: idRaw) {
                noteRow(note, index: index)
                    .appEntityIdentifierIfAvailable(noteEntityIdentifier(for: note))
            } else {
                hydratingRow(index: index)
            }
        case .cards:
            cardRow(idRaw: idRaw, index: index)
        }
    }

    @ViewBuilder
    private func cardRow(idRaw: Int64, index: Int) -> some View {
        if showsCheckmarks, let card = model.card(at: idRaw) {
            HStack {
                Image(systemName: selectionState.contains(card: card.id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(
                        selectionState.contains(card: card.id) ? palette.accent : palette.textSecondary
                    )
                CardRowView(card: card, dueText: model.dueLabel(for: card))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { selectionState.toggle(card: card.id) }
            .onAppear { loadMore(index) }
        } else {
            let card = model.card(at: idRaw)
            BrowseActionRow(
                browseModel: model,
                cardId: card?.id ?? CardID(idRaw),
                noteId: card?.nid,
                showsOverflowButton: true,
                isSelected: isRowSelected(idRaw),
                onActivate: {
                    #if os(iOS)
                    activateRow(idRaw)
                    #endif
                },
                onOpenDetails: {
                    Task {
                        await focusRow(idRaw)
                        onRequestDetails?()
                    }
                },
                onToggleSelection: {
                    toggleRowSelection(idRaw)
                },
                onSuccess: {
                    Task { await model.performSearch() }
                }
            ) {
                CardRowView(
                    card: card,
                    dueText: card.flatMap { model.dueLabel(for: $0) },
                    noteTitle: card.flatMap { model.parentNoteTitle(for: $0) }
                )
            }
            .onAppear { loadMore(index) }
        }
    }

    @ViewBuilder
    private func noteRow(_ note: NoteRecord, index: Int) -> some View {
        if showsCheckmarks {
            HStack {
                Image(systemName: selectionState.contains(note.id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(
                        selectionState.contains(note.id) ? palette.accent : palette.textSecondary
                    )
                NoteRowView(note: note, notetypeName: model.notetypeNames[note.mid])
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { selectionState.toggle(note.id) }
            .onAppear { loadMore(index) }
        } else {
            BrowseActionRow(
                browseModel: model,
                noteId: note.id,
                showsOverflowButton: true,
                isSelected: isRowSelected(note.id.rawValue),
                onActivate: {
                    #if os(iOS)
                    activateRow(note.id.rawValue)
                    #endif
                },
                onOpenDetails: {
                    Task {
                        await focusRow(note.id.rawValue)
                        onRequestDetails?()
                    }
                },
                onToggleSelection: {
                    toggleRowSelection(note.id.rawValue)
                },
                onSuccess: {
                    Task { await model.performSearch() }
                }
            ) {
                NoteRowView(note: note, notetypeName: model.notetypeNames[note.mid])
            }
            .onAppear { loadMore(index) }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(role: .destructive) {
                    onSwipeDelete(note)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
    }

    private func noteEntityIdentifier(for note: NoteRecord) -> EntityIdentifier? {
        guard AutomationPreferences.exposesNoteTitles else { return nil }
        let context = AccountStore.shared.selectedContext
        guard let entity = NoteEntity(context: context, note: note) else { return nil }
        return EntityIdentifier(for: entity)
    }

    /// Same text styles and spacing as `NoteRowView`, redacted, so a row
    /// keeps the height it was first measured at once its note arrives.
    private func hydratingRow(index: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Loading note title")
                .amgiFont(.body)
            Text("Note type · tags")
                .amgiFont(.caption)
        }
        .lineLimit(1)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .redacted(reason: .placeholder)
        .accessibilityLabel("Loading")
        .onAppear { loadMore(index) }
    }

    /// Row onAppear hook: extend the visible window toward the user.
    private func loadMore(_ index: Int) {
        Task { await model.loadMoreIfNeeded(index: index) }
    }

    #if os(iOS)
    private func activateRow(_ idRaw: Int64) {
        Task {
            await focusRow(idRaw)
            onOpenDetail?()
        }
    }
    #endif
}

// MARK: - Row actions (ellipsis + long-press)

/// Shared chrome for a browse row: a single trailing `…` menu (its own
/// indicator chevron is hidden, so the row shows exactly one actions
/// affordance) and a long-press / right-click context menu with the same
/// card actions. Resolves a note's first card lazily so notes-mode rows
/// can host card-scoped ops.
@MainActor
private struct BrowseActionRow<Content: View>: View {
    @Environment(\.palette) private var palette
    var browseModel: BrowseModel
    var cardId: CardID? = nil
    var noteId: NoteID? = nil
    var showsOverflowButton: Bool
    /// Native multi-selection highlight (macOS): the accent-filled row's
    /// actions must switch to `palette.onAccent` to stay legible.
    var isSelected: Bool = false
    var onActivate: (() -> Void)? = nil
    var onOpenDetails: (() -> Void)? = nil
    var onToggleSelection: (() -> Void)? = nil
    var onSuccess: (() -> Void)? = nil
    @ViewBuilder var content: Content

    @State private var resolvedCardId: CardID?
    @State private var menuModel = CardContextMenuModel()
    @State private var confirmDeleteNote = false

    var body: some View {
        HStack {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                #if os(iOS)
                .onTapGesture { onActivate?() }
                #endif
            if showsOverflowButton {
                overflowButton
            }
        }
        .contentShape(Rectangle())
        #if os(macOS)
        .accessibilityHint("Right-click for row actions")
        #endif
        .contextMenu {
            BrowseRowContextMenu(
                browseModel: browseModel,
                cardId: effectiveCardId,
                noteId: effectiveNoteId,
                menuModel: menuModel,
                confirmDeleteNote: $confirmDeleteNote,
                onOpenDetails: onOpenDetails,
                onToggleSelection: onToggleSelection,
                onSuccess: onSuccess
            )
        }
        .cardActionPresentations(
            model: menuModel,
            cardId: effectiveCardId,
            noteId: noteId,
            confirmDeleteNote: $confirmDeleteNote,
            onAction: { _ in onSuccess?() }
        )
        .task(id: taskIdentity) {
            if let cardId {
                resolvedCardId = cardId
            } else if let noteId {
                resolvedCardId = await browseModel.firstCardID(for: noteId)
            }
        }
    }

    @ViewBuilder
    private func actionMenu(cardId: CardID) -> some View {
        CardActionMenuSections(
            model: menuModel,
            cardId: cardId,
            noteId: noteId,
            confirmDeleteNote: $confirmDeleteNote,
            onAction: { _ in onSuccess?() }
        )
    }

    private var effectiveCardId: CardID? { resolvedCardId ?? cardId }

    /// The row's note, in either mode.
    private var effectiveNoteId: NoteID? {
        noteId ?? cardId.flatMap { browseModel.card(at: $0.rawValue)?.nid }
    }

    private var taskIdentity: Int64 {
        cardId?.rawValue ?? noteId?.rawValue ?? 0
    }

    @ViewBuilder
    private var overflowButton: some View {
        // One affordance: the ellipsis itself. The menu indicator chevron
        // is hidden — a second chevron button beside the ⋯ read as two
        // separate controls and both vanished on the selected row's
        // accent fill.
        let iconColor = isSelected ? palette.onAccent : palette.accent
        if let id = effectiveCardId {
            Menu {
                actionMenu(cardId: id)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .amgiFont(.bodyEmphasis)
                    .foregroundStyle(iconColor)
            }
            .menuIndicator(.hidden)
            .accessibilityLabel("Card actions")
            .help("Card and note actions")
        } else {
            Image(systemName: "ellipsis.circle")
                .amgiFont(.bodyEmphasis)
                .foregroundStyle(isSelected ? palette.onAccent : palette.textTertiary)
                .accessibilityLabel("Card actions unavailable")
        }
    }
}

// MARK: - Shared row context menu

/// The per-row context menu, shared by every list presentation (Rows-mode
/// `BrowseActionRow` and Table-mode rows) so the two never drift: open /
/// batch-selection items, provenance (book link, shelf), then the card
/// actions. The host applies `.cardActionPresentations` *outside* the menu
/// with the same `menuModel` / `confirmDeleteNote` — presentations attached
/// to menu content never show.
@MainActor
struct BrowseRowContextMenu: View {
    let browseModel: BrowseModel
    var cardId: CardID?
    var noteId: NoteID?
    let menuModel: CardContextMenuModel
    @Binding var confirmDeleteNote: Bool
    var onOpenDetails: (() -> Void)?
    var onToggleSelection: (() -> Void)?
    var onSuccess: (() -> Void)?

    var body: some View {
        if let onOpenDetails {
            Button {
                onOpenDetails()
            } label: {
                Label("Open Details", systemImage: "sidebar.trailing")
            }
        }
        if let onToggleSelection {
            Button {
                onToggleSelection()
            } label: {
                Label("Toggle Batch Selection", systemImage: "checkmark.circle")
            }
        }
        if onOpenDetails != nil || onToggleSelection != nil {
            Divider()
        }
        if let note = noteId {
            provenanceAndShelf(note)
            Divider()
        }
        if let id = cardId {
            CardActionMenuSections(
                model: menuModel,
                cardId: id,
                noteId: noteId,
                confirmDeleteNote: $confirmDeleteNote,
                onAction: { _ in onSuccess?() }
            )
        }
    }

    @ViewBuilder
    private func provenanceAndShelf(_ note: NoteID) -> some View {
        if let link = browseModel.cardLink(for: note) {
            Button {
                browseModel.openInBook(link)
            } label: {
                Label("Open in “\(link.bookTitle)”", systemImage: "book")
            }
        }
        if browseModel.shelfContains(note) {
            Button {
                Task { await browseModel.removeFromShelf(noteIDs: [note]) }
            } label: {
                Label("Remove from Shelf", systemImage: "tray.and.arrow.up")
            }
        } else {
            Button {
                Task { await browseModel.addToShelf(noteIDs: [note]) }
            } label: {
                Label("Add to Shelf", systemImage: "tray.and.arrow.down")
            }
        }
    }
}

// MARK: - Rows

/// Notes-mode row: title + subtitle + trailing marked star.
struct NoteRowView: View {
    @Environment(\.palette) private var palette
    let note: NoteRecord
    let notetypeName: String?

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(strippedTitle)
                    .amgiFont(.body)
                    .lineLimit(1)
                subtitleView
            }
            Spacer(minLength: 8)
            if hasMarkedTag {
                Image(systemName: "star.fill")
                    .amgiFont(.micro)
                    .foregroundStyle(palette.customStudyBadge)
            }
        }
        .padding(.vertical, 2)
    }

    private var strippedTitle: String {
        browsePlainTextTitle(for: note, fallback: notetypeName)
    }

    /// Always laid out, even before the note type name has loaded: macOS
    /// caches a row's first measured height, so a row drawn without its
    /// subtitle stayed squashed after the subtitle arrived.
    private var subtitleView: some View {
        let subtitle = composeNoteSubtitle(notetypeName: notetypeName, tags: note.tags)
        return Text(subtitle ?? " ")
            .amgiFont(.caption)
            .foregroundStyle(palette.textSecondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .accessibilityHidden(subtitle == nil)
    }

    private var hasMarkedTag: Bool {
        note.tags.split(separator: " ").contains { $0.caseInsensitiveCompare("marked") == .orderedSame }
    }
}

/// Cards-mode row: per-card granularity with scheduling info.
/// State dot colors bind to theme card-state slots (decisions.md rule).
/// Titles prefer recognizable content: the parent note's sort field when the
/// row's note is hydrated, else the template ordinal — never a bare id.
struct CardRowView: View {
    @Environment(\.palette) private var palette
    let card: CardRecord?
    /// Scheduler-aware due label from `BrowseModel.dueLabel(for:)`; nil hides the pill.
    var dueText: String? = nil
    /// Recognizable title source (parent note sort field, HTML-stripped).
    var noteTitle: String? = nil

    var body: some View {
        HStack(spacing: 10) {
            if let card {
                stateDot(queue: card.queue, type: card.type, flags: card.flags)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title(for: card))
                        .amgiFont(.body)
                        .lineLimit(1)
                    Text(subtitle(for: card))
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                flagPill(flags: card.flags)
                duePill(queue: card.queue, type: card.type)
            } else {
                // Hydrating placeholder keeps the loaded row's two-line
                // height, so the row doesn't resize once the card arrives.
                Circle().fill(palette.surfaceElevated).frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Loading…")
                        .amgiFont(.body)
                        .foregroundStyle(palette.textTertiary)
                    Text(" ")
                        .amgiFont(.caption)
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 8)
            }
        }
        .padding(.vertical, 2)
    }

    private func title(for card: CardRecord) -> String {
        if let noteTitle, !noteTitle.isEmpty { return noteTitle }
        return "Card \(card.ord + 1)"
    }

    private func subtitle(for card: CardRecord) -> String {
        let typeName: String = switch card.type {
        case 0: "New"
        case 1: "Learning"
        case 2: "Review"
        case 3: "Relearning"
        default: ""
        }
        let flags = ["No flag", "Red", "Orange", "Green", "Blue", "Pink", "Turquoise", "Purple"]
        let flagName = flags[Int(card.flags & 0b111)]
        var parts = [String]()
        if !typeName.isEmpty { parts.append(typeName) }
        parts.append("Card \(card.ord + 1)")
        if card.factor > 0 { parts.append("Ease \(card.factor / 10)%") }
        if flagName != "No flag" { parts.append(flagName) }
        return parts.joined(separator: " · ")
    }

    private func stateDot(queue: Int16, type: Int16, flags: Int32? = nil) -> some View {
        Circle().fill(dotColor(queue: queue, type: type)).frame(width: 10, height: 10)
    }

    private func dotColor(queue: Int16, type: Int16) -> Color {
        if queue < -1 { return palette.warning }
        if queue == -1 { return palette.cardStateSuspended }
        switch type {
        case 0: return palette.cardStateNew
        case 1: return palette.cardStateLearning
        case 3: return palette.cardStateRelearn
        default: return palette.cardStateReview
        }
    }

    @ViewBuilder
    private func flagPill(flags: Int32) -> some View {
        let idx = Int(flags & 0b111)
        if idx != 0 {
            let color: Color = switch idx {
            case 1: Color(red: 1, green: 0.23, blue: 0.19)
            case 2: Color(red: 1, green: 0.58, blue: 0)
            case 3: Color(red: 0.2, green: 0.78, blue: 0.35)
            case 4: Color(red: 0, green: 0.48, blue: 1)
            case 5: Color(red: 1, green: 0.18, blue: 0.33)
            case 6: Color(red: 0.2, green: 0.68, blue: 0.9)
            default: Color(red: 0.69, green: 0.32, blue: 0.87)
            }
            Circle().fill(color).frame(width: 8, height: 8)
        }
    }

    @ViewBuilder
    private func duePill(queue: Int16, type: Int16) -> some View {
        if let text = dueText {
            Text(text)
                .amgiFont(.caption)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(dotColor(queue: queue, type: type).opacity(0.14))
                .foregroundStyle(dotColor(queue: queue, type: type))
                .clipShape(Capsule())
        }
    }
}

// MARK: - Rendered cards (grid and waterfall)

/// How the results list lays out: text rows, pictures of the cards as they
/// look in review — a uniform grid, or a waterfall that keeps each card's
/// own height — or a table of the engine's configured browser columns.
enum BrowseDisplay: String, CaseIterable, Identifiable {
    case rows, waterfall, grid, table

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rows: L10n.text("Rows")
        case .waterfall: L10n.text("Waterfall")
        case .grid: L10n.text("Grid")
        case .table: L10n.text("Table")
        }
    }

    var systemImage: String {
        switch self {
        case .rows: "list.bullet"
        case .waterfall: "rectangle.3.group"
        case .grid: "square.grid.2x2"
        case .table: "tablecells"
        }
    }

    /// Modes offered in the View-as picker. The Table needs a regular-width
    /// column to be useful, so compact width (iPhone) does not offer it.
    static func offered(for sizeClass: UserInterfaceSizeClass?) -> [BrowseDisplay] {
        sizeClass == .compact ? allCases.filter { $0 != .table } : allCases
    }

    /// A stored `.table` on compact width falls back to rows; every other
    /// persisted value resolves to itself, so existing `browse.display`
    /// values keep working.
    func resolved(for sizeClass: UserInterfaceSizeClass?) -> BrowseDisplay {
        self == .table && sizeClass == .compact ? .rows : self
    }
}

extension BrowseListColumn {
    private static let tileMinimumWidth: CGFloat = 150
    private static let tileSpacing: CGFloat = 12

    private var columnCount: Int {
        max(2, Int((gridWidth - Self.tileSpacing) / (Self.tileMinimumWidth + Self.tileSpacing)))
    }

    private var loadedIDs: [Int64] { Array(model.ids.prefix(model.loadedCount)) }

    @ViewBuilder
    var tileScroll: some View {
        let suggested = model.hasMorePages ? [] : model.visibleSuggestedIDs
        ScrollView {
            if !suggested.isEmpty && !loadedIDs.isEmpty {
                tileHeader("Matches", count: model.ids.count)
            }
            Group {
                if display == .grid {
                    LazyVGrid(
                        columns: Array(
                            repeating: GridItem(.flexible(), spacing: Self.tileSpacing, alignment: .top),
                            count: columnCount
                        ),
                        spacing: Self.tileSpacing
                    ) {
                        ForEach(Array(loadedIDs.enumerated()), id: \.element) { index, id in
                            tile(id, index: index, fixedAspect: true)
                        }
                    }
                } else {
                    // Round-robin columns: each card keeps its height, and the
                    // reading order stays left-to-right, top-to-bottom.
                    HStack(alignment: .top, spacing: Self.tileSpacing) {
                        ForEach(0..<columnCount, id: \.self) { column in
                            LazyVStack(spacing: Self.tileSpacing) {
                                ForEach(Array(loadedIDs.enumerated()).filter { $0.offset % columnCount == column }, id: \.element) { index, id in
                                    tile(id, index: index, fixedAspect: false)
                                }
                            }
                        }
                    }
                }
            }
            .padding(Self.tileSpacing)
            if model.hasMorePages || model.isLoading {
                ProgressView().padding()
            }
            if !suggested.isEmpty {
                // Mail's layout, as in the row list: what matched, then what
                // is close in meaning (or only says it in an image).
                tileHeader("Suggested", count: nil)
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.flexible(), spacing: Self.tileSpacing, alignment: .top),
                        count: columnCount
                    ),
                    spacing: Self.tileSpacing
                ) {
                    ForEach(suggested, id: \.self) { id in
                        if let note = model.suggestedNote(at: id) {
                            CardTile(
                                model: model,
                                id: id,
                                note: note,
                                fixedAspect: display == .grid,
                                isDarkMode: colorScheme == .dark,
                                isSelected: nil,
                                idIsNote: true
                            )
                            .onTapGesture { activateSuggestedTile(id) }
                        }
                    }
                }
                .padding(Self.tileSpacing)
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
    }

    @ViewBuilder
    private func tile(_ id: Int64, index: Int, fixedAspect: Bool) -> some View {
        let note: NoteRecord? = model.mode == .notes
            ? model.note(at: id)
            : model.card(at: id).flatMap { model.note(at: $0.nid.rawValue) }
        let selected = model.mode == .notes
            ? selectionState.contains(NoteID(id))
            : selectionState.contains(card: CardID(id))
        CardTile(
            model: model,
            id: id,
            note: note,
            fixedAspect: fixedAspect,
            isDarkMode: colorScheme == .dark,
            isSelected: selectionState.isSelectMode ? selected : nil
        )
        .onTapGesture { activateTile(id) }
        .onAppear { Task { await model.loadMoreIfNeeded(index: index) } }
    }

    private func tileHeader(_ title: LocalizedStringKey, count: Int?) -> some View {
        resultsHeader(title, count: count)
            .amgiFont(.caption)
            .foregroundStyle(palette.textSecondary)
            .padding(.horizontal, Self.tileSpacing)
            .padding(.top, Self.tileSpacing)
    }

    /// A suggestion is always a note, whatever the list's mode.
    private func activateSuggestedTile(_ id: Int64) {
        guard !selectionState.isSelectMode else { return }
        Task {
            await model.focus(noteID: id)
            onOpenDetail?()
            onRequestDetails?()
        }
    }

    private func activateTile(_ id: Int64) {
        if selectionState.isSelectMode {
            if model.mode == .notes {
                selectionState.toggle(NoteID(id))
            } else {
                selectionState.toggle(card: CardID(id))
            }
            return
        }
        Task {
            switch model.mode {
            case .notes: await model.focus(noteID: id)
            case .cards: await model.focus(cardID: id)
            }
            onOpenDetail?()
            onRequestDetails?()
        }
    }

    // MARK: Table display

    /// Native `Table` over the current result ids, one column per active
    /// engine browser column. Regular width only — compact resolves `.table`
    /// to `.rows` before reaching this. Selection is the same binding Rows
    /// mode uses: macOS multi-selection feeds `applySelection`, iOS single
    /// selection focuses the row and pushes detail.
    var tableView: some View {
        BrowseTableView(
            model: model,
            selection: tableSelectionBinding,
            onOpenDetails: { idRaw in
                Task {
                    await focusRow(idRaw)
                    onRequestDetails?()
                }
            },
            onToggleSelection: { idRaw in
                toggleRowSelection(idRaw)
            },
            onSuccess: {
                Task { await model.performSearch() }
            },
            onRequestColumns: onRequestColumns
        )
        #if os(iOS)
        .onChange(of: tableSelection) { _, new in
            guard new.count == 1, let id = new.first else { return }
            activateRow(id)
        }
        #endif
    }

    private var tableSelectionBinding: Binding<Set<Int64>> {
        #if os(macOS)
        return $multiSelection
        #else
        return $tableSelection
        #endif
    }
}

/// One result as a picture of its card's question side. Shows the note's
/// title while the picture renders, and if it can't.
private struct CardTile: View {
    @Environment(\.palette) private var palette
    let model: BrowseModel
    let id: Int64
    let note: NoteRecord?
    let fixedAspect: Bool
    let isDarkMode: Bool
    /// Nil outside select mode.
    let isSelected: Bool?
    /// Suggestions carry note ids even in Cards mode.
    var idIsNote: Bool? = nil

    private var isNoteID: Bool { idIsNote ?? (model.mode == .notes) }

    @State private var image: PlatformImage?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            content
                .frame(maxWidth: .infinity)
                .background(palette.surfaceElevated)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            isSelected == true ? palette.accent : palette.border.opacity(0.6),
                            lineWidth: isSelected == true ? 2 : 0.5
                        )
                }
            if let isSelected {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? palette.accent : palette.textSecondary)
                    .background(Circle().fill(palette.background).padding(2))
                    .padding(8)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .task(id: "\(id)-\(note?.mod ?? 0)-\(isDarkMode)-\(model.mode.rawValue)-\(isNoteID)") {
            await load()
        }
    }

    @ViewBuilder
    private var content: some View {
        if let image {
            picture(image)
        } else {
            let title = Text(note.map { browsePlainTextTitle(for: $0, fallback: nil) } ?? "")
                .amgiFont(.caption)
                .foregroundStyle(palette.textSecondary)
                .lineLimit(fixedAspect ? 6 : 4)
                .padding(10)
            if fixedAspect {
                // The 3:4 frame comes from a shape, not from `.aspectRatio`
                // on the text: that shrank the text's width to fit and wrapped
                // titles a few letters per line.
                Color.clear
                    .aspectRatio(3.0 / 4.0, contentMode: .fit)
                    .overlay(alignment: .topLeading) { title }
            } else {
                title.frame(maxWidth: .infinity, minHeight: 90, alignment: .topLeading)
            }
        }
    }

    @ViewBuilder
    private func picture(_ image: PlatformImage) -> some View {
        #if os(iOS)
        let view = Image(uiImage: image).resizable()
        #else
        let view = Image(nsImage: image).resizable()
        #endif
        if fixedAspect {
            // Width-fitted, top-aligned: the whole card shows, and only a card
            // taller than the tile loses its bottom. Filling the 3:4 tile with a
            // wide, short render cropped both sides of every text card.
            Color.clear
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .overlay(alignment: .top) {
                    view.aspectRatio(image.size.width / max(image.size.height, 1), contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .clipped()
        } else {
            view.aspectRatio(contentMode: .fit)
        }
    }

    private func load() async {
        let cardID: CardID?
        if !isNoteID {
            cardID = CardID(id)
        } else {
            cardID = await model.firstCardID(for: NoteID(id))
        }
        guard let cardID, !Task.isCancelled else { return }
        let version = note?.mod ?? 0
        if let cached = CardThumbnailRenderer.shared.cachedImage(for: cardID, version: version, isDarkMode: isDarkMode) {
            image = cached
            return
        }
        let rendered = await CardThumbnailRenderer.shared.image(for: cardID, version: version, isDarkMode: isDarkMode)
        guard !Task.isCancelled else { return }
        image = rendered
    }
}

