public import AppIntents
public import AmgiAppCore
import CoreSpotlight
import Foundation
import Observation

/// Maintains the small, privacy-conscious Spotlight surface: deck names, and
/// note entries only while the user opted into note-title exposure (note
/// bodies land in the index only with the separate content opt-in). When an
/// opt-in is off, nothing is indexed and prior entries of that kind are
/// deleted. Identifiers are profile-scoped and stale entries are removed
/// whenever a deck or note disappears.
public actor SystemSpotlightIndexer {
    public static let shared = SystemSpotlightIndexer()

    // CoreSpotlight's App Intents indexing bridge is thread-safe and all use
    // is serialized by this actor, but the Objective-C class has not yet
    // adopted Sendable in the SDK.
    nonisolated(unsafe) private let index: CSSearchableIndex
    private let defaults: UserDefaults
    private var pendingRefresh: Task<Void, Never>?
    private var pendingNoteRefresh: Task<Void, Never>?
    private static let indexedProfilesKey = "automation.spotlight.indexedProfiles"

    /// The named index entries used to go to. Items in it never showed up in
    /// Spotlight, so it is emptied once and everything now goes to the
    /// default index — the one App Entity indexing is documented against.
    static var legacyIndexName: String {
        "\(Bundle.main.bundleIdentifier ?? "com.bagumamartin.ijuka").spotlight.decks.v1"
    }
    private static let legacyIndexClearedKey = "automation.spotlight.legacyIndexCleared"

    /// The index every entity goes to: the proactive indexer and the
    /// system's repair callbacks must agree on it.
    static func searchableIndex() -> CSSearchableIndex {
        CSSearchableIndex.default()
    }

    /// Keep note passes rare: a review answer is a collection change too, and
    /// each pass reads up to `NoteEntity.indexLimit` notes.
    private static let noteRefreshDelay: Duration = .seconds(5)

    public init(
        indexName: String? = nil,
        defaults: UserDefaults = AppGroup.defaults
    ) {
        self.index = indexName.map { CSSearchableIndex(name: $0) } ?? Self.searchableIndex()
        self.defaults = defaults
    }

    /// Empties the old named index once and forgets what was recorded as
    /// indexed there, so the next pass indexes everything afresh.
    private func clearLegacyIndexIfNeeded() async {
        guard !defaults.bool(forKey: Self.legacyIndexClearedKey) else { return }
        try? await CSSearchableIndex(name: Self.legacyIndexName).deleteAllSearchableItems()
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix("automation.spotlight.indexedDeckIDs.")
            || key.hasPrefix("automation.spotlight.indexedNoteIDs.") {
            defaults.removeObject(forKey: key)
        }
        defaults.set(true, forKey: Self.legacyIndexClearedKey)
    }

    /// Coalesces bursts of collection activity into one index pass.
    public func scheduleDeckRefresh() {
        pendingRefresh?.cancel()
        pendingRefresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            try? await self?.refreshDecks()
        }
    }

    /// Coalesces note-index bursts the same way. No-op work when note titles
    /// are not exposed — `refreshNotes` then only deletes prior entries.
    public func scheduleNoteRefresh() {
        pendingNoteRefresh?.cancel()
        pendingNoteRefresh = Task { [weak self] in
            try? await Task.sleep(for: Self.noteRefreshDelay)
            guard !Task.isCancelled else { return }
            try? await self?.refreshNotes()
        }
    }

    public func refreshDecks() async throws {
        pendingRefresh?.cancel()
        pendingRefresh = nil
        await clearLegacyIndexIfNeeded()

        let context = await AccountStore.shared.selectedContext
        let profileID = context.id
        let key = indexedIDsKey(profileID)
        let knownProfiles = Set(
            defaults.stringArray(forKey: Self.indexedProfilesKey) ?? []
        ).union([profileID])

        if !AutomationPreferences.spotlightDeckNames {
            for knownProfile in knownProfiles {
                try await removeStoredEntries(for: knownProfile)
            }
            defaults.removeObject(forKey: Self.indexedProfilesKey)
            return
        }

        // Only the active collection can be queried safely. Remove entries
        // belonging to profiles that are no longer active; switching back will
        // re-index that profile from a fresh, profile-scoped deck snapshot.
        for knownProfile in knownProfiles where knownProfile != profileID {
            try await removeStoredEntries(for: knownProfile)
        }

        let entities = try await DeckEntity.currentEntities()
        guard context.isCurrent(await AccountStore.shared.selectedContext) else { return }
        let currentIDs = Set(entities.map(\.id))
        let staleIDs = storedIDs(forKey: key).subtracting(currentIDs)
        if !staleIDs.isEmpty {
            try await index.deleteAppEntities(identifiedBy: Array(staleIDs), ofType: DeckEntity.self)
        }
        if !entities.isEmpty {
            try await index.indexAppEntities(entities)
        }
        guard context.isCurrent(await AccountStore.shared.selectedContext) else {
            // The system may have switched profiles while donation awaited
            // the index. Remove this batch explicitly because its IDs were
            // not yet recorded in the per-profile cleanup key.
            if !currentIDs.isEmpty {
                try? await index.deleteAppEntities(
                    identifiedBy: Array(currentIDs),
                    ofType: DeckEntity.self
                )
            }
            try? await removeStoredEntries(for: profileID)
            return
        }
        defaults.set(Array(currentIDs).sorted(), forKey: key)
        defaults.set([profileID], forKey: Self.indexedProfilesKey)
        await MainActor.run {
            NotificationCenter.default.post(name: Self.decksDidChange, object: nil)
        }
    }

    /// Posted after a deck pass. The app target answers it by refreshing the
    /// Siri phrases that take a deck ("open ‹deck› in Ijuka"), which only
    /// learn the deck names through `updateAppShortcutParameters()`.
    public static let decksDidChange = Notification.Name("amgi.automation.decksDidChange")

    /// Notes index pass. Indexes nothing while note titles are not exposed —
    /// the opt-out deletes every prior note entry instead.
    public func refreshNotes() async throws {
        pendingNoteRefresh?.cancel()
        pendingNoteRefresh = nil
        await clearLegacyIndexIfNeeded()

        let context = await AccountStore.shared.selectedContext
        let profileID = context.id
        let key = indexedNoteIDsKey(profileID)
        let knownProfiles = Set(
            defaults.stringArray(forKey: Self.indexedProfilesKey) ?? []
        ).union([profileID])

        if !AutomationPreferences.exposesNoteTitles {
            for knownProfile in knownProfiles {
                try await removeStoredNoteEntries(for: knownProfile)
            }
            return
        }

        for knownProfile in knownProfiles where knownProfile != profileID {
            try await removeStoredNoteEntries(for: knownProfile)
        }

        let entities = try await NoteEntity.indexableEntities()
        guard context.isCurrent(await AccountStore.shared.selectedContext) else { return }
        let currentIDs = Set(entities.map(\.id))
        let staleIDs = storedIDs(forKey: key).subtracting(currentIDs)
        if !staleIDs.isEmpty {
            try await index.deleteAppEntities(identifiedBy: Array(staleIDs), ofType: NoteEntity.self)
        }
        if !entities.isEmpty {
            try await index.indexAppEntities(entities)
        }
        guard context.isCurrent(await AccountStore.shared.selectedContext) else {
            if !currentIDs.isEmpty {
                try? await index.deleteAppEntities(
                    identifiedBy: Array(currentIDs),
                    ofType: NoteEntity.self
                )
            }
            try? await removeStoredNoteEntries(for: profileID)
            return
        }
        defaults.set(Array(currentIDs).sorted(), forKey: key)
        defaults.set([profileID], forKey: Self.indexedProfilesKey)
    }

    private func removeStoredEntries(for profileID: String) async throws {
        let key = indexedIDsKey(profileID)
        let previous = storedIDs(forKey: key)
        if !previous.isEmpty {
            try await index.deleteAppEntities(identifiedBy: Array(previous), ofType: DeckEntity.self)
        }
        defaults.removeObject(forKey: key)
    }

    private func removeStoredNoteEntries(for profileID: String) async throws {
        let key = indexedNoteIDsKey(profileID)
        let previous = storedIDs(forKey: key)
        if !previous.isEmpty {
            try await index.deleteAppEntities(identifiedBy: Array(previous), ofType: NoteEntity.self)
        }
        defaults.removeObject(forKey: key)
    }

    private func storedIDs(forKey key: String) -> Set<String> {
        Set(defaults.stringArray(forKey: key) ?? [])
    }

    private func indexedIDsKey(_ profileID: String) -> String {
        "automation.spotlight.indexedDeckIDs.\(profileID)"
    }

    private func indexedNoteIDsKey(_ profileID: String) -> String {
        "automation.spotlight.indexedNoteIDs.\(profileID)"
    }
}
