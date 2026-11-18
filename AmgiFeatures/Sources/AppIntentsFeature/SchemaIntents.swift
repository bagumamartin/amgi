#if !os(watchOS)
// Apple Intelligence app schemas (iOS/macOS 27 SDK). Everything here is
// gated to OS 27 so OS 26 users keep every non-schema feature untouched.
// The schema macros validate required properties/parameters at compile time;
// the shapes below conform to `.notes.account` / `.notes.folder` /
// `.notes.note` and `.notes.createNote` / `.notes.updateNote` /
// `.notes.appendText` / `.system.open`.
public import AppIntents
public import AmgiAppCore
import AmgiAppShared
public import AnkiClients
public import AnkiKit
import AmgiCardWeb
import AnkiServices
import Dependencies
import Foundation
import UniformTypeIdentifiers

// MARK: - Schema entities

/// Ijuka profile as a `.notes.account`.
@available(iOS 27.0, macOS 27.0, *)
@AppEntity(schema: .notes.account)
public struct SchemaAccountEntity {
    public var id: String
    public var name: String

    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Account")
    public static let defaultQuery = SchemaAccountQuery()

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", image: .init(systemName: "person.crop.circle"))
    }

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    public init(context: ProfileContext) {
        self.init(id: context.id, name: context.displayName)
    }

    public struct SchemaAccountQuery: EntityQuery {
        public init() {}

        @MainActor
        public func entities(for identifiers: [String]) async throws -> [SchemaAccountEntity] {
            let store = AccountStore.shared
            return identifiers.compactMap { id in
                guard let account = store.accounts.first(where: { store.scopeID(for: $0) == id })
                else { return nil }
                return SchemaAccountEntity(id: id, name: account.displayName)
            }
        }

        @MainActor
        public func suggestedEntities() async throws -> [SchemaAccountEntity] {
            AccountStore.shared.accounts.map {
                SchemaAccountEntity(id: AccountStore.shared.scopeID(for: $0), name: $0.displayName)
            }
        }
    }
}

/// Deck as a `.notes.folder` — the Notes schema's grouping container.
@available(iOS 27.0, macOS 27.0, *)
@AppEntity(schema: .notes.folder)
public struct SchemaDeckEntity {
    public var id: String
    public var name: String
    public var account: SchemaAccountEntity?
    public var parentFolder: SchemaDeckEntity?

    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Deck")
    public static let defaultQuery = SchemaDeckQuery()

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: account.map { "\($0.name)" },
            image: .init(systemName: "folder.fill")
        )
    }

    public init(id: String, name: String, account: SchemaAccountEntity? = nil, parentFolder: SchemaDeckEntity? = nil) {
        self.id = id
        self.name = name
        self.account = account
        self.parentFolder = parentFolder
    }

    public init?(context: ProfileContext, deckID: DeckID, name: String) {
        let parentName = name.split(separator: "::").dropLast().joined(separator: "::")
        self.init(
            id: ScopedEntityIdentifier.make(profileID: context.id, kind: .deck, localID: deckID.rawValue),
            name: name,
            account: SchemaAccountEntity(context: context),
            parentFolder: parentName.isEmpty ? nil : SchemaDeckEntity(
                id: ScopedEntityIdentifier.make(profileID: context.id, kind: .deck, localID: 0),
                name: parentName,
                account: SchemaAccountEntity(context: context)
            )
        )
    }

    public func resolvedDeckID(currentProfileID: String) throws -> DeckID {
        guard let value = ScopedEntityIdentifier.parse(id),
              value.kind == .deck,
              value.profileID == currentProfileID
        else { throw AutomationEntityError.wrongProfile }
        return DeckID(value.localID)
    }

    public struct SchemaDeckQuery: EntityStringQuery {
        public init() {}

        public func entities(for identifiers: [String]) async throws -> [SchemaDeckEntity] {
            let current = try await allEntities()
            let requested = Set(identifiers)
            return current.filter { requested.contains($0.id) }
        }

        public func entities(matching string: String) async throws -> [SchemaDeckEntity] {
            let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
            let all = try await allEntities()
            guard !query.isEmpty else { return all }
            return all.filter { $0.name.localizedStandardContains(query) }.prefix(25).map { $0 }
        }

        public func suggestedEntities() async throws -> [SchemaDeckEntity] {
            Array(try await allEntities().prefix(25))
        }

        @MainActor
        private func allEntities() async throws -> [SchemaDeckEntity] {
            // Reuse the 26-era DeckEntity query; the schema entity only adds
            // the folder shape on top of the same scoped ids.
            let context = AccountStore.shared.selectedContext
            return try await DeckEntity.currentEntities().compactMap { deck in
                guard let value = ScopedEntityIdentifier.parse(deck.id) else { return nil }
                return SchemaDeckEntity(context: context, deckID: DeckID(value.localID), name: deck.name)
            }
        }
    }
}

/// Note as a `.notes.note`. `name`/`content` are privacy-gated at the
/// factory: titles only with the titles opt-in, body only with the content
/// opt-in.
@available(iOS 27.0, macOS 27.0, *)
@AppEntity(schema: .notes.note)
public struct SchemaNoteEntity {
    public var id: String
    public var name: String
    public var content: String?
    public var attachments: [IntentFile]
    public var creationDate: Date?
    public var modificationDate: Date?
    public var isPinned: Bool
    public var folder: SchemaDeckEntity?
    public var account: SchemaAccountEntity?

    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Note")
    public static let defaultQuery = SchemaNoteQuery()

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(AutomationPreferences.exposesNoteTitles ? name : "Private note")",
            subtitle: folder.map { "\($0.name)" },
            image: .init(systemName: "note.text")
        )
    }

    public init(
        id: String,
        name: String,
        content: String?,
        attachments: [IntentFile] = [],
        creationDate: Date? = nil,
        modificationDate: Date? = nil,
        isPinned: Bool = false,
        folder: SchemaDeckEntity? = nil,
        account: SchemaAccountEntity? = nil
    ) {
        self.id = id
        self.name = name
        self.content = content
        self.attachments = attachments
        self.creationDate = creationDate
        self.modificationDate = modificationDate
        self.isPinned = isPinned
        self.folder = folder
        self.account = account
    }

    /// Privacy-safe construction from a fetched record: the title shows only
    /// with the titles opt-in, the body only with the content opt-in.
    public init?(context: ProfileContext, note: NoteRecord) {
        let title = CardText.plainText(note.sfld)
        guard !title.isEmpty else { return nil }
        self.init(
            id: ScopedEntityIdentifier.make(profileID: context.id, kind: .note, localID: note.id.rawValue),
            name: AutomationPreferences.exposesNoteTitles ? title : "Private note",
            content: AutomationPreferences.exposesNoteContent ? CardText.plainText(note.flds) : nil,
            creationDate: Date(timeIntervalSince1970: TimeInterval(note.mod)),
            modificationDate: Date(timeIntervalSince1970: TimeInterval(note.mod)),
            isPinned: false,
            account: SchemaAccountEntity(context: context)
        )
    }

    public func resolvedNoteID(currentProfileID: String) throws -> NoteID {
        guard let value = ScopedEntityIdentifier.parse(id),
              value.kind == .note,
              value.profileID == currentProfileID
        else { throw AutomationEntityError.wrongProfile }
        return NoteID(value.localID)
    }

    public struct SchemaNoteQuery: EntityStringQuery {
        public init() {}

        public func entities(for identifiers: [String]) async throws -> [SchemaNoteEntity] {
            let context = await AccountStore.shared.selectedContext
            let entities = try await NoteEntity.currentEntities(for: identifiers)
            return entities.map { entity in
                SchemaNoteEntity(
                    id: entity.id,
                    name: entity.systemDisplayTitle,
                    content: entity.content ?? "",
                    account: SchemaAccountEntity(context: context)
                )
            }
        }

        public func entities(matching string: String) async throws -> [SchemaNoteEntity] {
            guard AutomationPreferences.exposesNoteTitles else { return [] }
            let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return [] }
            let context = await AccountStore.shared.selectedContext
            let entities = try await NoteEntity.search(query)
            return entities.map { entity in
                SchemaNoteEntity(
                    id: entity.id,
                    name: entity.systemDisplayTitle,
                    content: entity.content ?? "",
                    account: SchemaAccountEntity(context: context)
                )
            }
        }

        public func suggestedEntities() async throws -> [SchemaNoteEntity] {
            []
        }
    }
}

// MARK: - Notes schema intents

/// `.notes.createNote` → the tool core's `add_note` (write tier, confirmed).
@available(iOS 27.0, macOS 27.0, *)
@AppIntent(schema: .notes.createNote)
public struct SchemaCreateNoteIntent {
    public static let title: LocalizedStringResource = "Create Note"
    public static let description = IntentDescription("Creates a flashcard note in Ijuka.")
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    public init() {}

    @Parameter(title: "Name")
    public var name: String

    @Parameter(title: "Content", default: nil)
    public var content: String?

    @Parameter(title: "Folder", default: nil)
    public var folder: SchemaDeckEntity?

    @Parameter(title: "Pinned", default: false)
    public var isPinned: Bool

    @Parameter(title: "Attachments", default: [], supportedContentTypes: [.item])
    public var attachments: [IntentFile]

    public static var supportedModes: IntentModes { .background }

    @MainActor
    public func perform() async throws -> some IntentResult & ReturnsValue<SchemaNoteEntity> & ProvidesDialog {
        let profile = AccountStore.shared.selectedContext
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { throw ToolIntentError.emptyQuery }

        let deckName: String
        if let folder {
            _ = try folder.resolvedDeckID(currentProfileID: profile.id)
            deckName = folder.name
        } else {
            deckName = try SchemaIntentDependencies().decksService.getCurrentDeck().name
        }
        let notetype = try await SchemaIntentDependencies().defaultNotetype()
        let frontIndex = min(max(0, notetype.config.sortFieldIdx), notetype.fields.count - 1)
        guard let backIndex = notetype.fields.indices.first(where: { $0 != frontIndex }) else {
            throw ToolIntentError.toolUnavailable("add_note")
        }
        let fields = [
            notetype.fields[frontIndex].name: cleanName,
            notetype.fields[backIndex].name: (content ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
        ]
        let runner = AgentToolRunner()
        let manifest = try await runner.listManifest()
        let result = try await ToolIntentRunner.runWrite(
            runner, manifest: manifest, tool: "add_note",
            args: ToolIntentArgs.addNote(deck: deckName, notetype: notetype.name, fields: fields),
            confirmation: "Add this card to \(deckName)?",
            confirm: { try await self.confirmToolChange($0) }
        )
        try requireUnchangedProfile(profile)
        Task { await SystemSpotlightIndexer.shared.scheduleNoteRefresh() }

        let noteID = result.response.structured["note_id"]?.int
        let entity = SchemaNoteEntity(
            id: ScopedEntityIdentifier.make(
                profileID: profile.id,
                kind: .note,
                localID: noteID ?? 0
            ),
            name: AutomationPreferences.exposesNoteTitles ? cleanName : "Private note",
            content: AutomationPreferences.exposesNoteContent ? content : nil,
            isPinned: isPinned,
            folder: SchemaDeckEntity(id: "", name: deckName, account: SchemaAccountEntity(context: profile)),
            account: SchemaAccountEntity(context: profile)
        )
        return .result(
            value: entity,
            dialog: toolDialog(result.response.text.isEmpty ? "Note created in \(deckName)." : result.response.text)
        )
    }
}

/// `.notes.updateNote` → `update_note_fields` (write tier, confirmed).
@available(iOS 27.0, macOS 27.0, *)
@AppIntent(schema: .notes.updateNote)
public struct SchemaUpdateNoteIntent {
    public static let title: LocalizedStringResource = "Update Note"
    public static let description = IntentDescription("Updates the title or body of an Ijuka note.")
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    public init() {}

    @Parameter(title: "Note")
    public var target: SchemaNoteEntity

    @Parameter(title: "Name", default: nil)
    public var name: String?

    @Parameter(title: "Content", default: nil)
    public var content: String?

    @Parameter(title: "Folder", default: nil)
    public var folder: SchemaDeckEntity?

    @Parameter(title: "Pinned", default: nil)
    public var isPinned: Bool?

    @Parameter(title: "Attachments", default: nil, supportedContentTypes: [.item])
    public var attachments: [IntentFile]?

    public static var supportedModes: IntentModes { .background }

    @MainActor
    public func perform() async throws -> some IntentResult & ReturnsValue<SchemaNoteEntity> & ProvidesDialog {
        let profile = AccountStore.shared.selectedContext
        let noteID = try target.resolvedNoteID(currentProfileID: profile.id)

        let runner = AgentToolRunner()
        let manifest = try await runner.listManifest()
        let noteResponse = try await ToolIntentRunner.runRead(
            runner, manifest: manifest, tool: "get_note",
            args: ToolIntentArgs.note(id: noteID.rawValue)
        )
        let orderedNames = (noteResponse.structured["fields"]?.array ?? []).compactMap { $0["name"]?.string }
        let nameField = orderedNames.first ?? "Front"
        let contentField = orderedNames.last ?? "Back"

        var fields: [String: String] = [:]
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields[nameField] = name.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let content {
            fields[contentField] = content
        }
        guard !fields.isEmpty else { throw ToolIntentError.emptyQuery }

        let result = try await ToolIntentRunner.runWrite(
            runner, manifest: manifest, tool: "update_note_fields",
            args: ToolIntentArgs.updateNoteFields(noteID: noteID.rawValue, fields: fields),
            confirmation: "Update this note?",
            confirm: { try await self.confirmToolChange($0) }
        )
        try requireUnchangedProfile(profile)
        Task { await SystemSpotlightIndexer.shared.scheduleNoteRefresh() }

        let entity = SchemaNoteEntity(
            id: target.id,
            name: AutomationPreferences.exposesNoteTitles ? (name ?? target.name) : "Private note",
            content: AutomationPreferences.exposesNoteContent ? (content ?? target.content) : nil,
            isPinned: isPinned ?? target.isPinned,
            account: SchemaAccountEntity(context: profile)
        )
        return .result(
            value: entity,
            dialog: toolDialog(result.response.text.isEmpty ? "Note updated." : result.response.text)
        )
    }
}

/// `.notes.appendText` → append to the note's last field via
/// `update_note_fields` (write tier, confirmed).
@available(iOS 27.0, macOS 27.0, *)
@AppIntent(schema: .notes.appendText)
public struct SchemaAppendNoteTextIntent {
    public static let title: LocalizedStringResource = "Append to Note"
    public static let description = IntentDescription("Appends text to an Ijuka note.")
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    public init() {}

    @Parameter(title: "Note")
    public var target: SchemaNoteEntity

    @Parameter(title: "Content")
    public var content: String

    public static var supportedModes: IntentModes { .background }

    @MainActor
    public func perform() async throws -> some IntentResult & ReturnsValue<SchemaNoteEntity> & ProvidesDialog {
        let profile = AccountStore.shared.selectedContext
        let noteID = try target.resolvedNoteID(currentProfileID: profile.id)
        let cleanText = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else { throw ToolIntentError.emptyQuery }

        let runner = AgentToolRunner()
        let manifest = try await runner.listManifest()
        let noteResponse = try await ToolIntentRunner.runRead(
            runner, manifest: manifest, tool: "get_note",
            args: ToolIntentArgs.note(id: noteID.rawValue)
        )
        let orderedFields = noteResponse.structured["fields"]?.array ?? []
        let fieldNames = orderedFields.compactMap { $0["name"]?.string }
        let currentFields = ToolIntentParsing.fields(from: noteResponse)
        guard let lastName = fieldNames.last, !lastName.isEmpty else {
            throw ToolIntentError.toolUnavailable("get_note")
        }
        let lastValue = currentFields[lastName] ?? ""
        let appended = lastValue.isEmpty ? cleanText : lastValue + "\n" + cleanText

        let result = try await ToolIntentRunner.runWrite(
            runner, manifest: manifest, tool: "update_note_fields",
            args: ToolIntentArgs.updateNoteFields(noteID: noteID.rawValue, fields: [lastName: appended]),
            confirmation: "Append to the \"\(lastName)\" field of this note?",
            confirm: { try await self.confirmToolChange($0) }
        )
        try requireUnchangedProfile(profile)
        Task { await SystemSpotlightIndexer.shared.scheduleNoteRefresh() }

        let entity = SchemaNoteEntity(
            id: target.id,
            name: AutomationPreferences.exposesNoteTitles ? target.name : "Private note",
            content: AutomationPreferences.exposesNoteContent ? appended : nil,
            account: SchemaAccountEntity(context: profile)
        )
        return .result(
            value: entity,
            dialog: toolDialog(result.response.text.isEmpty ? "Text appended." : result.response.text)
        )
    }
}

// MARK: - System schema wrappers

/// `.system.open` for decks — opens the deck in Browse.
@available(iOS 27.0, macOS 27.0, *)
@AppIntent(schema: .system.open)
public struct SchemaOpenDeckIntent {
    public static let title: LocalizedStringResource = "Open Deck"
    public static let description = IntentDescription("Opens a deck in Ijuka.")
    public static let openAppWhenRun = true
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    public init() {}

    @Parameter(title: "Deck")
    public var target: SchemaDeckEntity

    public static var supportedModes: IntentModes { .foreground(.dynamic) }

    @MainActor
    public func perform() async throws -> some IntentResult {
        let profile = AccountStore.shared.selectedContext
        let deckID = try target.resolvedDeckID(currentProfileID: profile.id)
        AppNavigationCoordinator.shared.submit(.browseDeck(deckID: deckID.rawValue), profile: profile)
        try requireUnchangedProfile(profile)
        return .result()
    }
}

/// `.system.open` for notes — opens the note in Browse.
@available(iOS 27.0, macOS 27.0, *)
@AppIntent(schema: .system.open)
public struct SchemaOpenNoteIntent {
    public static let title: LocalizedStringResource = "Open Note"
    public static let description = IntentDescription("Opens a note in Ijuka.")
    public static let openAppWhenRun = true
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    public init() {}

    @Parameter(title: "Note")
    public var target: SchemaNoteEntity

    public static var supportedModes: IntentModes { .foreground(.dynamic) }

    @MainActor
    public func perform() async throws -> some IntentResult {
        let profile = AccountStore.shared.selectedContext
        let noteID = try target.resolvedNoteID(currentProfileID: profile.id)
        AppNavigationCoordinator.shared.submit(.openNote(noteID: noteID.rawValue), profile: profile)
        try requireUnchangedProfile(profile)
        return .result()
    }
}

/// Property-wrapper holder kept OUTSIDE the `@AppIntent(schema:)` types —
/// the schema macro cannot expand around `@Dependency` in their bodies.
@MainActor
private struct SchemaIntentDependencies {
    @Dependency(\.decksService) var decksService
    @Dependency(\.notetypesClient) var notetypesClient

    /// Same choice as `AddNoteIntent`: the stock Basic type, else the first
    /// normal (non-cloze) type with at least two fields.
    func defaultNotetype() async throws -> Notetype {
        let client = notetypesClient
        let summaries = try await client.listAll().sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        var normalFallback: Notetype?
        for summary in summaries {
            let schema = try await client.get(summary.id)
            guard schema.config.kind == .normal, schema.fields.count >= 2 else { continue }
            if case .basic = schema.config.originalStockKind { return schema }
            if normalFallback == nil { normalFallback = schema }
        }
        guard let normalFallback else { throw ToolIntentError.toolUnavailable("add_note") }
        return normalFallback
    }
}

@MainActor
private func requireUnchangedProfile(_ expected: ProfileContext) throws {
    guard AccountStore.shared.selectedContext == expected else {
        throw ToolIntentError.profileChanged
    }
}
#endif
