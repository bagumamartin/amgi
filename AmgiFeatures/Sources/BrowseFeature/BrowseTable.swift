// AmgiFeatures/Sources/BrowseFeature/BrowseTable.swift
import SwiftUI
import AmgiAppCore
import AmgiAppShared
import AmgiUI
import AmgiTheme
import AnkiKit

/// The Table display: a native SwiftUI `Table` over the current result ids,
/// one `TableColumn` per active engine browser column. Cell text comes from
/// the engine's browser rows, hydrated a loaded window at a time
/// (`BrowseModel.hydrateBrowserRows`) — the same data the Rows-mode
/// configured cell used.
/// Cells are fixed single-line, so every row keeps the same height whether
/// hydrated or still showing its redacted placeholder.
///
/// Selection rides the shared binding: macOS multi-selection feeds
/// `applySelection` (batch scope + single-peek detail), iOS selection
/// focuses the row and pushes detail — exactly like Rows mode. Every row
/// carries the shared `BrowseRowContextMenu`, and clicking a sortable
/// column's header drives `model.sortByColumn`, the same state the Sort menu
/// uses. Regular width only; compact resolves `.table` to `.rows`.
struct BrowseTableView: View {
    let model: BrowseModel
    let selection: Binding<Set<Int64>>
    var onOpenDetails: (Int64) -> Void
    var onToggleSelection: (Int64) -> Void
    var onSuccess: () -> Void
    var onRequestColumns: (() -> Void)?

    /// Single-line cell height, fixed so every row — hydrated or redacted —
    /// measures the same and rows never resize once their engine row lands.
    private static let rowHeight: CGFloat = 28

    /// Header-click signal from the Table's native sort binding. The
    /// comparator reproduces the engine's window order, so the Table's own
    /// sorting never reorders anything by itself; the binding is only read
    /// in `onChange` to translate a click into `model.sortByColumn`.
    @State private var tableSort: [EngineOrderSort] = []
    /// Per-row context-menu state. A `TableRow` cannot hold `@State`, so the
    /// hosts live in this store, keyed by result id.
    @State private var rowMenus = RowMenuStore()

    private var columns: [BrowserColumnSpec] { model.activeBrowserColumns }

    /// The loaded window as row values; each carries its index for
    /// `loadMoreIfNeeded`.
    private var rows: [BrowseTableRow] {
        Array(model.ids.prefix(model.loadedCount).enumerated())
            .map { BrowseTableRow(id: $0.element, index: $0.offset) }
    }

    var body: some View {
        if columns.isEmpty {
            // The engine column catalog (`AllBrowserColumns`) has not landed
            // yet; the Columns picker guards against a truly empty set.
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            table
        }
    }

    private var table: some View {
        Table(of: BrowseTableRow.self, selection: selection, sortOrder: $tableSort) {
            // `TableColumnForEach` (not plain `ForEach`): the column builder's
            // overloads otherwise resolve to the single-column case.
            TableColumnForEach(Array(columns.enumerated()), id: \.element.key) { item in
                let title = header(for: item.element)
                let comparator = EngineOrderSort(key: item.element.key)
                TableColumn(title, sortUsing: comparator) { (row: BrowseTableRow) in
                    cell(row: row, index: item.offset)
                }
                .alignment(item.element.alignment == .center ? .center : .leading)
            }
        } rows: {
            ForEach(rows) { row in
                TableRow(row)
                    .contextMenu { rowContextMenu(for: row) }
            }
        }
        .onChange(of: tableSort) { _, new in
            guard let sort = new.first,
                  let column = columns.first(where: { $0.key == sort.key }) else { return }
            let sorting = model.mode == .notes ? column.notesSorting : column.cardsSorting
            if sorting == .none {
                // Not sortable: drop the click, leave the sort alone.
                tableSort = []
                return
            }
            model.sortByColumn(column)
        }
        // Engine rows for the loaded window; re-runs when the results, the
        // window, or the engine's row setup (mode, columns) change.
        .task(id: "\(model.resultIdentity)|\(model.loadedCount)|\(model.browserRowsEpoch)") {
            await model.hydrateBrowserRows(model.ids.prefix(model.loadedCount))
        }
        // A new result set makes the engine's order authoritative again;
        // drop the header-click state so no stale sort lingers.
        .onChange(of: model.ids) { _, _ in tableSort = [] }
        #if os(macOS)
        // Header / empty-area menu: the column picker stays reachable
        // from the Table itself. Rows keep their own context menu.
        .contextMenu {
            Button {
                onRequestColumns?()
            } label: {
                Label(L10n.text("Columns…"), systemImage: "tablecells")
            }
        }
        #endif
    }

    // MARK: - Columns and cells

    /// Column header: the engine's label for the current mode, plus a sort
    /// affordance glyph on sortable columns (direction on the active one).
    private func header(for column: BrowserColumnSpec) -> Text {
        let name = model.mode == .notes ? column.notesLabel : column.cardsLabel
        let sorting = model.mode == .notes ? column.notesSorting : column.cardsSorting
        guard sorting != .none else { return Text(name) }
        let symbol: String
        if model.sortOrder.rawValue == column.key {
            symbol = model.effectiveSortReverse ? "arrow.down" : "arrow.up"
        } else {
            symbol = "arrow.up.arrow.down"
        }
        return Text("\(name) \(Image(systemName: symbol))")
    }

    /// A concrete (erased) return type keeps the `TableColumn` content
    /// closure cheap for the type-checker.
    private func cell(row: BrowseTableRow, index: Int) -> AnyView {
        AnyView(cellBody(row: row, index: index))
    }

    /// What one cell shows: the engine cell's text and elide mode, a dash
    /// when the hydrated row has no cell for this column, or a redacted
    /// placeholder while the engine row is still in flight.
    private func cellText(for row: BrowseTableRow, index: Int) -> (text: String, elide: BrowserCellElide, hydrated: Bool) {
        guard let engineRow = model.browserRows[row.id] else {
            return ("Loading…", .none, false)
        }
        guard index < engineRow.cells.count else {
            // Hydrated row, but this column has no cell: same dash the old
            // configured-columns cell used.
            return ("—", .none, true)
        }
        let engineCell = engineRow.cells[index]
        return (engineCell.text, engineCell.elide, true)
    }

    @ViewBuilder
    private func cellBody(row: BrowseTableRow, index: Int) -> some View {
        let content = cellText(for: row, index: index)
        let base = Text(content.text)
            .amgiFont(.body)
            .lineLimit(1)
            .truncationMode(content.elide == .middle ? .middle : content.elide == .left ? .head : .tail)
            .frame(height: Self.rowHeight)
            // Unhydrated rows show a redacted placeholder in the same
            // single-line height, so the row does not resize when the
            // engine row lands.
            .redacted(reason: content.hydrated ? [] : .placeholder)
        if index == 0 {
            // The first column carries the row's hooks: windowing, the
            // engine-row fetch, the note's first card for the context menu,
            // and the menu's presentations (alerts must live outside the
            // menu content to show).
            base
                .onAppear { Task { await model.loadMoreIfNeeded(index: row.index) } }
                .task(id: row.id) {
                    if model.mode == .notes {
                        rowMenus.menu(for: row.id).resolvedCardId =
                            await model.firstCardID(for: NoteID(row.id))
                    }
                }
                .cardActionPresentations(
                    model: rowMenus.menu(for: row.id).menuModel,
                    cardId: effectiveCardId(for: row),
                    noteId: effectiveNoteId(for: row),
                    confirmDeleteNote: rowMenus.confirmBinding(for: row.id),
                    onAction: { _ in onSuccess() }
                )
        } else {
            base
        }
    }

    // MARK: - Row identity for actions

    /// The shared per-row context menu, bound to this row's ids and actions.
    private func rowContextMenu(for row: BrowseTableRow) -> some View {
        BrowseRowContextMenu(
            browseModel: model,
            cardId: effectiveCardId(for: row),
            noteId: effectiveNoteId(for: row),
            menuModel: rowMenus.menu(for: row.id).menuModel,
            confirmDeleteNote: rowMenus.confirmBinding(for: row.id),
            onOpenDetails: { onOpenDetails(row.id) },
            onToggleSelection: { onToggleSelection(row.id) },
            onSuccess: onSuccess
        )
    }

    /// The row's card, in either mode: the row id in cards mode, the note's
    /// resolved first card in notes mode.
    private func effectiveCardId(for row: BrowseTableRow) -> CardID? {
        if model.mode == .cards { return CardID(row.id) }
        return rowMenus.menu(for: row.id).resolvedCardId
    }

    /// The row's note, in either mode.
    private func effectiveNoteId(for row: BrowseTableRow) -> NoteID? {
        if model.mode == .notes { return NoteID(row.id) }
        return model.card(at: row.id)?.nid
    }
}

/// One Table row value: the result id plus its index in the loaded window.
/// Identifiable on the plain id so the shared selection binding (`Set<Int64>`)
/// works unchanged from Rows mode.
private struct BrowseTableRow: Identifiable, Hashable, Sendable {
    var id: Int64
    var index: Int
}

/// Sort comparator that orders rows by window index — exactly the engine's
/// result order — so the Table's built-in header sorting is always an
/// identity transform. The `sortOrder` binding on the Table is therefore
/// only a click signal (see `onChange(of: tableSort)`).
private struct EngineOrderSort: SortComparator {
    let key: String
    /// Always forward: `compare` already yields the engine's order, so the
    /// Table's transform must not flip it. (`Foundation.SortOrder` —
    /// unqualified `SortOrder` resolves to `BrowseModel.SortOrder` here.)
    var order: Foundation.SortOrder = .forward

    func compare(_ lhs: BrowseTableRow, _ rhs: BrowseTableRow) -> ComparisonResult {
        if lhs.index != rhs.index {
            return lhs.index < rhs.index ? .orderedAscending : .orderedDescending
        }
        return .orderedSame
    }
}

/// One row's context-menu state: the card-action model (loads per card), the
/// delete-confirmation flag, and the note's resolved first card.
@Observable
@MainActor
final class RowMenu {
    let menuModel = CardContextMenuModel()
    var confirmDelete = false
    var resolvedCardId: CardID?
}

/// Keyed store of `RowMenu`s — `TableRow` cannot hold `@State`, so the table
/// view keeps one per result id here.
@MainActor
final class RowMenuStore {
    private var menus: [Int64: RowMenu] = [:]

    func menu(for id: Int64) -> RowMenu {
        if let existing = menus[id] { return existing }
        let created = RowMenu()
        menus[id] = created
        return created
    }

    func confirmBinding(for id: Int64) -> Binding<Bool> {
        Binding(
            get: { self.menu(for: id).confirmDelete },
            set: { self.menu(for: id).confirmDelete = $0 }
        )
    }
}
