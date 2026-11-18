import Testing
import Foundation
import AnkiKit
@testable import AmgiAppCore

/// The cloud flag is off unless the owner flips the DEBUG-only override,
/// and the account-type list that feeds the Accounts settings UI drops
/// the cloud option entirely when the flag is off. Serialized: the
/// override key lives in shared UserDefaults.
@Suite(.serialized) struct CloudAccountFlagTests {

    @Test func flagIsOffByDefault() {
        UserDefaults.standard.removeObject(forKey: CloudAccounts.userDefaultsOverrideKey)
        #expect(CloudAccounts.isEnabled == false)
    }

    @Test func debugOverrideKeyEnablesFlag() {
        UserDefaults.standard.set(true, forKey: CloudAccounts.userDefaultsOverrideKey)
        defer { UserDefaults.standard.removeObject(forKey: CloudAccounts.userDefaultsOverrideKey) }
        #expect(CloudAccounts.isEnabled == true)
    }

    @Test func accountTypeListHasNoCloudOptionWhenFlagOff() {
        UserDefaults.standard.removeObject(forKey: CloudAccounts.userDefaultsOverrideKey)
        #expect(SyncAccountOption.available == [.customServer])
        #expect(!SyncAccountOption.available.contains(.ijukaCloud))
    }

    @Test func accountTypeListIncludesCloudWhenFlagOn() {
        UserDefaults.standard.set(true, forKey: CloudAccounts.userDefaultsOverrideKey)
        defer { UserDefaults.standard.removeObject(forKey: CloudAccounts.userDefaultsOverrideKey) }
        #expect(SyncAccountOption.available == [.customServer, .ijukaCloud])
    }
}

/// The per-profile cloud account record round-trips through the same
/// `ProfileScope` anchor the keychain and sync prefs use.
@Suite(.serialized) struct CloudAccountStoreTests {

    @Test func recordRoundTripsForCurrentProfile() {
        let record = CloudAccountRecord(
            id: "acc-1",
            serverBaseURL: "https://cloud.example.com",
            email: "a@b.example"
        )
        CloudAccountStore.save(record)
        defer { CloudAccountStore.clear() }
        #expect(CloudAccountStore.current() == record)
    }

    @Test func clearRemovesRecord() {
        CloudAccountStore.save(
            CloudAccountRecord(id: "acc-2", serverBaseURL: "https://cloud.example.com", email: "x@y.example")
        )
        CloudAccountStore.clear()
        #expect(CloudAccountStore.current() == nil)
    }
}
