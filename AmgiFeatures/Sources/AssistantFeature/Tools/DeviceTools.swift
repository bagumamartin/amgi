import AnkiKit
import Foundation

/// The device-only tools — the ones the Rust core cannot run: opening a
/// screen, semantic retrieval over the user's cards and books, coverage
/// gaps, and the review-sheet flows. Each is a small spec (name, description,
/// input schema, effect) whose `run` closure calls into ``AssistantToolbox``;
/// the manifest adapters merge these into the same generated tool list as the
/// core's tools.
enum DeviceTools {
    @MainActor
    static func specs(toolbox: AssistantToolbox) -> [AssistantToolSpec] {
        var specs: [AssistantToolSpec] = [
            findNotes(toolbox),
            relatedCards(toolbox),
            makeFlashcards(toolbox),
            openScreen(toolbox),
        ]
        if toolbox.contexts.isReader { specs.append(findGaps(toolbox)) }
        if toolbox.noteID != nil { specs.append(fixThisCard(toolbox)) }
        if toolbox.isCloud, toolbox.takesAnyMedia { specs.append(viewCardMedia(toolbox)) }
        return specs
    }

    // MARK: Semantic retrieval

    private static func findNotes(_ toolbox: AssistantToolbox) -> AssistantToolSpec {
        AssistantToolSpec(
            name: "findNotes",
            description: "Search the user's own flashcards, notes and books. Use when the answer should come from what they have studied.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "question": ["type": "string", "description": "What to look for. Rephrase into the key terms; call again with other wording if results are thin."],
                    "scope": ["type": "string", "enum": ["auto", "collection", "cards", "books"], "description": "auto (default) searches the attached book or deck when there is one, else everything; collection searches everything; cards only flashcards; books only the reader library."],
                ],
                "required": ["question"],
                "additionalProperties": false,
            ],
            effect: .read,
            source: .device
        ) { args in
            await toolbox.findNotes(args["question"]?.string ?? "", scope: args["scope"]?.string)
        }
    }

    private static func relatedCards(_ toolbox: AssistantToolbox) -> AssistantToolSpec {
        AssistantToolSpec(
            name: "relatedCards",
            description: "The user's cards most similar in meaning to the attached card, or to the given text. Use to connect an idea to what they already know, to explain a card through related ones, or to check for duplicates before or after making cards.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "text": ["type": "string", "description": "Text to compare. Omit to use the attached card or passage."],
                ],
                "additionalProperties": false,
            ],
            effect: .read,
            source: .device
        ) { args in
            await toolbox.relatedCards(args["text"]?.string)
        }
    }

    private static func findGaps(_ toolbox: AssistantToolbox) -> AssistantToolSpec {
        AssistantToolSpec(
            name: "findGaps",
            description: "Passages of the attached chapter, page or book that none of the user's cards cover yet, least covered first. Use when the user asks what they have not made cards for, or before making cards for a reading so new cards fill gaps instead of repeating existing ones.",
            inputSchema: ["type": "object", "properties": [:] as ToolJSON, "additionalProperties": false],
            effect: .read,
            source: .device
        ) { _ in
            await toolbox.findGaps()
        }
    }

    // MARK: Card media

    private static func viewCardMedia(_ toolbox: AssistantToolbox) -> AssistantToolSpec {
        AssistantToolSpec(
            name: "viewCardMedia",
            description: "See or hear the media in a note's fields: images, audio and PDFs. Fields only show media by filename ([Image: name], <img src=...>, [sound:name]); call this with the note id to receive the files themselves before describing, explaining or editing that card, or with filenames to check specific media files (for example one just stored with add_media_data). Never say a file is missing without calling this first.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "note_id": ["type": "integer", "description": "The note whose media to load. Omit for the attached card."],
                    "filenames": ["type": "array", "items": ["type": "string"], "description": "Media filenames to load instead of a note's media."],
                ],
                "additionalProperties": false,
            ],
            effect: .read,
            source: .device
        ) { args in
            let raw = args["note_id"]
            let id = raw?.number.map { Int64($0) } ?? raw?.string.flatMap { Int64($0) }
            let names = args["filenames"]?.array?.compactMap(\.string) ?? []
            return await toolbox.viewCardMedia(noteID: id, filenames: names)
        }
    }

    // MARK: Review-sheet flows

    private static func makeFlashcards(_ toolbox: AssistantToolbox) -> AssistantToolSpec {
        AssistantToolSpec(
            name: "makeFlashcards",
            description: "Create flashcards. Use only when the user asks to make, add or create cards. The user reviews and edits them before anything is saved. Write atomic cards: one fact each, the front phrased as a question.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "cards": [
                        "type": "array", "maxItems": 20,
                        "items": [
                            "type": "object",
                            "properties": [
                                "front": ["type": "string", "description": "The question or prompt side"],
                                "back": ["type": "string", "description": "The answer side"],
                            ],
                            "required": ["front", "back"],
                            "additionalProperties": false,
                        ] as ToolJSON,
                    ],
                    "deck": ["type": "string", "description": "The deck the user named, if any"],
                ],
                "required": ["cards"],
                "additionalProperties": false,
            ],
            effect: .write,
            source: .device
        ) { args in
            let cards = (args["cards"]?.array ?? []).compactMap { card -> (front: String, back: String)? in
                guard let front = card["front"]?.string else { return nil }
                return (front, card["back"]?.string ?? "")
            }
            return await toolbox.makeFlashcards(cards, deckHint: args["deck"]?.string)
        }
    }

    private static func fixThisCard(_ toolbox: AssistantToolbox) -> AssistantToolSpec {
        AssistantToolSpec(
            name: "fixThisCard",
            description: "Correct or improve the attached card. Use only when the user says it is wrong, has a typo, is unclear, or asks to change it. Send the complete new text of each field that changes, named as in the card context. The user reviews the change before it is saved.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "fixes": [
                        "type": "array", "maxItems": 8,
                        "items": [
                            "type": "object",
                            "properties": [
                                "field": ["type": "string", "description": "Field name, for example Front or Back"],
                                "text": ["type": "string", "description": "The NEW text of the field"],
                            ],
                            "required": ["field", "text"],
                            "additionalProperties": false,
                        ] as ToolJSON,
                    ],
                ],
                "required": ["fixes"],
                "additionalProperties": false,
            ],
            effect: .write,
            source: .device
        ) { args in
            let fixes = (args["fixes"]?.array ?? []).compactMap { fix -> (field: String, text: String)? in
                guard let field = fix["field"]?.string, let text = fix["text"]?.string else { return nil }
                return (field, text)
            }
            return await toolbox.fixThisCard(fixes)
        }
    }

    // MARK: Open a screen

    private static func openScreen(_ toolbox: AssistantToolbox) -> AssistantToolSpec {
        AssistantToolSpec(
            name: "openScreen",
            description: "Open part of the app: start reviewing a deck, browse cards, see stats, or go to the library. Use only when the user asks to go somewhere or start studying.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "destination": ["type": "string", "enum": ["review", "browse", "stats", "library"]],
                    "target": ["type": "string", "description": "Deck name for review, or search words for browse"],
                ],
                "required": ["destination"],
                "additionalProperties": false,
            ],
            effect: .read,
            source: .device
        ) { args in
            await toolbox.open(destination: args["destination"]?.string ?? "library", target: args["target"]?.string)
        }
    }
}
