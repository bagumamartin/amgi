import AmgiAppCore
import AmgiAppShared
import AnkiKit
import CoreSpotlight
import Foundation
import Testing
@testable import AppIntentsFeature

// MARK: - Rating enum mapping

@Suite("Review rating enum mapping")
struct ReviewRatingMappingTests {
    @Test("every ReviewRating maps to the matching engine Rating")
    func ratingMapping() {
        #expect(ReviewRating.again.rating == .again)
        #expect(ReviewRating.hard.rating == .hard)
        #expect(ReviewRating.good.rating == .good)
        #expect(ReviewRating.easy.rating == .easy)
    }

    @Test("engine raw values stay stable (again=1 … easy=4)")
    func ratingRawValues() {
        #expect(ReviewRating.again.rating.rawValue == 1)
        #expect(ReviewRating.hard.rating.rawValue == 2)
        #expect(ReviewRating.good.rating.rawValue == 3)
        #expect(ReviewRating.easy.rating.rawValue == 4)
    }

    @Test("flag color maps to the engine flag value (0 clears)")
    func flagColorMapping() {
        #expect(FlagColor.none.flagValue == 0)
        #expect(FlagColor.red.flagValue == 1)
        #expect(FlagColor.orange.flagValue == 2)
        #expect(FlagColor.green.flagValue == 3)
        #expect(FlagColor.blue.flagValue == 4)
        #expect(FlagColor.pink.flagValue == 5)
        #expect(FlagColor.cyan.flagValue == 6)
        #expect(FlagColor.purple.flagValue == 7)
    }
}

// MARK: - Tool argument builders

@Suite("Tool intent argument builders")
struct ToolIntentArgsTests {
    @Test("search args carry query and limit")
    func search() {
        let args = ToolIntentArgs.search(query: "deck:Japanese", limit: 10)
        #expect(args["query"]?.string == "deck:Japanese")
        #expect(args["limit"]?.int == 10)
    }

    @Test("deck counts args carry the deck name")
    func deckCounts() {
        let args = ToolIntentArgs.deckCounts(deckName: "Languages::Japanese")
        #expect(args["deck"]?.string == "Languages::Japanese")
    }

    @Test("deck tree args are empty")
    func deckTree() {
        #expect(ToolIntentArgs.deckTree().object?.isEmpty == true)
    }

    @Test("add tags args carry note ids and tags as arrays")
    func addTags() {
        let args = ToolIntentArgs.addTags(noteIDs: [11, 22], tags: ["a", "b"])
        #expect(args["note_ids"]?.array?.compactMap(\.int) == [11, 22])
        #expect(args["tags"]?.array?.compactMap(\.string) == ["a", "b"])
    }

    @Test("set card flags args carry card ids and the numeric flag")
    func setCardFlags() {
        let args = ToolIntentArgs.setCardFlags(cardIDs: [7], flag: 4)
        #expect(args["card_ids"]?.array?.compactMap(\.int) == [7])
        #expect(args["flag"]?.int == 4)
    }

    @Test("create deck args carry the name")
    func createDeck() {
        #expect(ToolIntentArgs.createDeck(name: "A::B")["name"]?.string == "A::B")
    }

    @Test("undo args are an empty object")
    func undo() {
        #expect(ToolIntentArgs.undoLastAction().object?.isEmpty == true)
    }

    @Test("update note fields args nest the field map under note_id")
    func updateNoteFields() {
        let args = ToolIntentArgs.updateNoteFields(noteID: 42, fields: ["Back": "x"])
        #expect(args["note_id"]?.int == 42)
        #expect(args["fields"]?["Back"]?.string == "x")
    }

    @Test("add note args carry deck, notetype, fields, and optional tags")
    func addNote() {
        let args = ToolIntentArgs.addNote(
            deck: "Default",
            notetype: "Basic",
            fields: ["Front": "q", "Back": "a"],
            tags: ["t1"]
        )
        #expect(args["deck"]?.string == "Default")
        #expect(args["notetype"]?.string == "Basic")
        #expect(args["fields"]?["Front"]?.string == "q")
        #expect(args["tags"]?.array?.compactMap(\.string) == ["t1"])
        let withoutTags = ToolIntentArgs.addNote(deck: "Default", notetype: "Basic", fields: [:])
        #expect(withoutTags["tags"] == nil)
    }
}

// MARK: - Response parsers

@Suite("Tool intent response parsers")
struct ToolIntentParsingTests {
    private func response(_ structured: ToolJSON) -> AgentToolCallResponse {
        AgentToolCallResponse(status: .ok, tool: "t", structured: structured, text: "")
    }

    @Test("note hits parse note_id and sort_field")
    func noteHits() {
        let response = response(.object([
            "notes": .array([
                .object(["note_id": .number(5), "sort_field": .string("Q"), "tags": .array([])]),
                .object(["sort_field": .string("missing id")]),
            ]),
            "total": .number(2),
        ]))
        #expect(ToolIntentParsing.noteHits(from: response) == [ToolIntentParsing.NoteHit(noteID: 5, sortField: "Q")])
    }

    @Test("card total reads the total field")
    func cardTotal() {
        let response = response(.object(["cards": .array([]), "total": .number(17)]))
        #expect(ToolIntentParsing.cardTotal(from: response) == 17)
    }

    @Test("deck counts parse name and the three counts")
    func deckCounts() {
        let response = response(.object([
            "name": .string("Japanese"),
            "new_count": .number(3),
            "learn_count": .number(2),
            "review_count": .number(9),
        ]))
        let hit = ToolIntentParsing.deckCounts(from: response)
        #expect(hit?.name == "Japanese")
        #expect(hit?.counts == DeckCounts(newCount: 3, learnCount: 2, reviewCount: 9))
    }

    @Test("tree totals sum the top-level decks' due counts")
    func treeTotals() {
        func node(_ new: Double, _ learn: Double, _ review: Double) -> ToolJSON {
            .object([
                "name": .string("D"), "deck_id": .number(1),
                "new_count": .number(new), "learn_count": .number(learn),
                "review_count": .number(review), "children": .array([]),
            ])
        }
        let response = response(.object(["decks": .array([node(4, 1, 6), node(1, 2, 3)])]))
        #expect(ToolIntentParsing.treeTotals(from: response) == DeckCounts(newCount: 5, learnCount: 3, reviewCount: 9))
    }

    @Test("card ids and fields parse from get_note")
    func noteDetails() {
        let response = response(.object([
            "card_ids": .array([.number(1), .number(2)]),
            "fields": .array([
                .object(["name": .string("Front"), "value": .string("q")]),
                .object(["name": .string("Back"), "value": .string("a")]),
            ]),
        ]))
        #expect(ToolIntentParsing.cardIDs(from: response) == [1, 2])
        #expect(ToolIntentParsing.fields(from: response) == ["Front": "q", "Back": "a"])
    }

    @Test("created deck id is nil in the plan phase, set on commit")
    func createdDeckID() {
        #expect(ToolIntentParsing.createdDeckID(from: response(.object(["deck_id": .null, "name": .string("D")]))) == nil)
        #expect(ToolIntentParsing.createdDeckID(from: response(.object(["deck_id": .number(99), "name": .string("D")]))) == 99)
    }
}

// MARK: - Privacy gating

@Suite("Automation privacy gating")
@MainActor
struct AutomationPrivacyTests {
    private func withPreferences(
        titles: Bool,
        content: Bool,
        _ body: () -> Void
    ) {
        let defaults = UserDefaults.standard
        let oldTitles = defaults.object(forKey: AutomationPreferences.exposeNoteTitlesKey)
        let oldContent = defaults.object(forKey: AutomationPreferences.exposeNoteContentKey)
        defaults.set(titles, forKey: AutomationPreferences.exposeNoteTitlesKey)
        defaults.set(content, forKey: AutomationPreferences.exposeNoteContentKey)
        body()
        if let oldTitles { defaults.set(oldTitles, forKey: AutomationPreferences.exposeNoteTitlesKey) }
        else { defaults.removeObject(forKey: AutomationPreferences.exposeNoteTitlesKey) }
        if let oldContent { defaults.set(oldContent, forKey: AutomationPreferences.exposeNoteContentKey) }
        else { defaults.removeObject(forKey: AutomationPreferences.exposeNoteContentKey) }
    }

    private func makeNote() -> NoteRecord {
        NoteRecord(
            id: NoteID(123),
            guid: "g",
            mid: NotetypeID(1),
            mod: 0,
            usn: 0,
            tags: "",
            flds: "Secret front\u{1F}Secret back",
            sfld: "Secret front",
            csum: 0,
            flags: 0,
            data: ""
        )
    }

    @Test("note entity hides its title from system surfaces by default")
    func titleHiddenByDefault() {
        withPreferences(titles: false, content: false) {
            let context = AccountStore.shared.selectedContext
            let entity = NoteEntity(context: context, note: makeNote())
            #expect(entity?.systemDisplayTitle == "Private note")
            #expect(entity?.attributeSet.title == "Private note")
        }
    }

    @Test("note entity shows its title only with the titles opt-in")
    func titleWithOptIn() {
        withPreferences(titles: true, content: false) {
            let context = AccountStore.shared.selectedContext
            let entity = NoteEntity(context: context, note: makeNote())
            #expect(entity?.systemDisplayTitle == "Secret front")
            #expect(entity?.attributeSet.title == "Secret front")
        }
    }

    @Test("note content never lands in the Spotlight attribute set without the content opt-in")
    func contentGated() {
        withPreferences(titles: true, content: false) {
            let context = AccountStore.shared.selectedContext
            let entity = NoteEntity(context: context, note: makeNote())
            #expect(entity?.attributeSet.contentDescription == nil)
            #expect(entity?.systemSafeEntity().content == nil)
        }
        withPreferences(titles: true, content: true) {
            let context = AccountStore.shared.selectedContext
            let entity = NoteEntity(context: context, note: makeNote())
            #expect(entity?.attributeSet.contentDescription?.contains("Secret back") == true)
            #expect(entity?.systemSafeEntity().content?.contains("Secret back") == true)
        }
    }

    @Test("on-screen note annotation is nil without the titles opt-in")
    @MainActor
    func annotationGated() {
        withPreferences(titles: false, content: false) {
            #expect(noteEntityIdentifier(for: makeNote()) == nil)
        }
        withPreferences(titles: true, content: false) {
            #expect(noteEntityIdentifier(for: makeNote()) != nil)
        }
    }

    @Test("note search/index entities are empty without the titles opt-in")
    func searchGated() async throws {
        try await withPreferencesAsync(titles: false) {
            let entities = try await NoteEntity.indexableEntities()
            #expect(entities.isEmpty)
        }
    }

    private func withPreferencesAsync(titles: Bool, _ body: () async throws -> Void) async rethrows {
        let defaults = UserDefaults.standard
        let old = defaults.object(forKey: AutomationPreferences.exposeNoteTitlesKey)
        defaults.set(titles, forKey: AutomationPreferences.exposeNoteTitlesKey)
        try await body()
        if let old { defaults.set(old, forKey: AutomationPreferences.exposeNoteTitlesKey) }
        else { defaults.removeObject(forKey: AutomationPreferences.exposeNoteTitlesKey) }
    }
}
