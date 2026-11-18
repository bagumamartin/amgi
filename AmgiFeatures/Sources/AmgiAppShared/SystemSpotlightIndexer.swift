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

    public static var defaultIndexName: String {
        "\(Bundle.main.bundleIdentifier ?? "com.bagumamartin.ijuka").spotlight.decks.v1"
    }

    public init(
        indexName: String? = nil,
        defaults: UserDefaults = AppGroup.defaults
    ) {
        let resolvedName = indexName ?? Self.defaultIndexName
        self.index = CSSearchableIndex(name: resolvedName)
        self.defaults = defaults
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
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            try? await self?.refreshNotes()
        }
    }

    public func refreshDecks() async throws {
        pendingRefresh?.cancel()
        pendingRefresh = nil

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
    }

    /// Notes index pass. Indexes nothing while note titles are not exposed —
    /// the opt-out deletes every prior note entry instead.
    public func refreshNotes() async throws {
        pendingNoteRefresh?.cancel()
        pendingNoteRefresh = nil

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
