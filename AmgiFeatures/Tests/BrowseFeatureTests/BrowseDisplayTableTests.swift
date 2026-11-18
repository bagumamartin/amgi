import AnkiKit
import SwiftUI
import Testing
@testable import BrowseFeature

@Suite("Browse Table display mode")
struct BrowseDisplayTableTests {

    private func column(
        key: String,
        notesSorting: BrowserColumnSorting = .ascending,
        cardsSorting: BrowserColumnSorting = .ascending
    ) -> BrowserColumnSpec {
        BrowserColumnSpec(
            key: key,
            cardsLabel: key,
            notesLabel: key,
            cardsSorting: cardsSorting,
            notesSorting: notesSorting,
            alignment: .start,
            usesCellFont: false
        )
    }

    // MARK: View-as picker / compact fallback

    @Test func tableIsOfferedOnRegularWidth() {
        #expect(BrowseDisplay.offered(for: .regular).contains(.table))
        #expect(BrowseDisplay.offered(for: nil).contains(.table))
        #expect(BrowseDisplay.offered(for: .regular).count == BrowseDisplay.allCases.count)
    }

    @Test func tableIsNotOfferedOnCompact() {
        let offered = BrowseDisplay.offered(for: .compact)
        #expect(!offered.contains(.table))
        #expect(offered == [.rows, .waterfall, .grid])
    }

    @Test func storedTableFallsBackToRowsOnCompact() {
        #expect(BrowseDisplay.table.resolved(for: .compact) == .rows)
        #expect(BrowseDisplay.table.resolved(for: .regular) == .table)
        #expect(BrowseDisplay.table.resolved(for: nil) == .table)
    }

    @Test func existingModesResolveToThemselvesOnCompact() {
        #expect(BrowseDisplay.rows.resolved(for: .compact) == .rows)
        #expect(BrowseDisplay.waterfall.resolved(for: .compact) == .waterfall)
        #expect(BrowseDisplay.grid.resolved(for: .compact) == .grid)
    }

    @Test func persistedRawValuesKeepWorking() {
        #expect(BrowseDisplay(rawValue: "rows") == .rows)
        #expect(BrowseDisplay(rawValue: "waterfall") == .waterfall)
        #expect(BrowseDisplay(rawValue: "grid") == .grid)
        #expect(BrowseDisplay(rawValue: "table") == .table)
        #expect(BrowseDisplay.rows.rawValue == "rows")
        #expect(BrowseDisplay.waterfall.rawValue == "waterfall")
        #expect(BrowseDisplay.grid.rawValue == "grid")
        #expect(BrowseDisplay.table.systemImage == "tablecells")
    }

    // MARK: Engine column → sort action

    @Test func sortableColumnMapsToSortOrderAndEngineDirection() {
        let due = column(key: "cardDue", notesSorting: .none, cardsSorting: .ascending)
        let action = BrowseModel.sortAction(for: due, mode: .cards, current: .modifiedDesc, currentReverse: true)
        #expect(action?.order == .due)
        #expect(action?.reverse == false)
    }

    @Test func descendingHintMapsToReverse() {
        let modified = column(key: "noteMod", notesSorting: .descending, cardsSorting: .none)
        let action = BrowseModel.sortAction(for: modified, mode: .notes, current: .due, currentReverse: false)
        #expect(action?.order == .modifiedDesc)
        #expect(action?.reverse == true)
    }

    @Test func reClickingActiveColumnTogglesDirection() {
        let modified = column(key: "noteMod", notesSorting: .descending, cardsSorting: .descending)
        let action = BrowseModel.sortAction(for: modified, mode: .notes, current: .modifiedDesc, currentReverse: true)
        #expect(action?.order == .modifiedDesc)
        #expect(action?.reverse == false)
    }

    @Test func unsortableColumnIsNotSortable() {
        let question = column(key: "question", notesSorting: .none, cardsSorting: .none)
        #expect(BrowseModel.sortAction(for: question, mode: .notes, current: .modifiedDesc, currentReverse: true) == nil)
        #expect(BrowseModel.sortAction(for: question, mode: .cards, current: .due, currentReverse: false) == nil)
    }

    @Test func columnWithoutSortOrderMappingIsNotSortable() {
        // Sortable per the engine, but the Sort menu has no case for this
        // key, so the header must not offer sorting.
        let deck = column(key: "deck", notesSorting: .ascending, cardsSorting: .ascending)
        #expect(BrowseModel.sortAction(for: deck, mode: .cards, current: .due, currentReverse: false) == nil)
    }

    @Test func sortingIsModeSpecific() {
        // Sortable in cards mode only: notes mode must refuse it.
        let due = column(key: "cardDue", notesSorting: .none, cardsSorting: .descending)
        #expect(BrowseModel.sortAction(for: due, mode: .notes, current: .modifiedDesc, currentReverse: true) == nil)
        let action = BrowseModel.sortAction(for: due, mode: .cards, current: .modifiedDesc, currentReverse: true)
        #expect(action?.order == .due)
        #expect(action?.reverse == true)
    }
}
