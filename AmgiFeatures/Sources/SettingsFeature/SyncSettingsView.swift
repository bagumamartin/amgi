import Dependencies
import SwiftUI
import AmgiUI
import AmgiTheme
import SyncFeature
import AmgiAppCore
import AnkiSync
import Sharing

struct SyncSettingsView: View {
    @Shared(.syncMode) private var syncMode
    @State private var endpoint: String? = KeychainHelper.loadEndpoint()
    @State private var username: String? = KeychainHelper.loadUsername()
    @State private var isLoggedIn: Bool = KeychainHelper.loadHostKey() != nil
    @State private var showServerSetup = false
    @State private var showDisableConfirm = false
    @State private var showLogin = false
    @State private var showCloudSignIn = false
    @State private var showDeleteCloudConfirm = false
    @State private var showCloudDeleteFailed = false
    @State private var cloudDeleteError: String?

    @Dependency(\.syncCoordinator) private var coordinator
    @Environment(\.palette) private var palette

    var body: some View {
        SettingsPage {
            if let endpoint {
                configuredSections(endpoint: endpoint)
            } else {
                disabledSection
            }
        }
        .navigationTitle("Sync Server")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showServerSetup) {
            ServerSetupView {
                endpoint = KeychainHelper.loadEndpoint()
                username = KeychainHelper.loadUsername()
                isLoggedIn = KeychainHelper.loadHostKey() != nil
                coordinator.cancel()
                // Saving a server always clears auth (see ServerSetupView),
                // so credentials are missing by definition here. Ask
                // immediately instead of failing the next sync.
                showLogin = KeychainHelper.loadHostKey() == nil
                if !showLogin {
                    coordinator.resumeAutomaticSyncIfNeeded(reason: "Sync server configured")
                }
            }
            .amgiSheetSize(.form)
        }
        .sheet(isPresented: $showLogin) {
            LoginSheet(isPresented: $showLogin) {
                endpoint = KeychainHelper.loadEndpoint()
                username = KeychainHelper.loadUsername()
                isLoggedIn = KeychainHelper.loadHostKey() != nil
                Task { await coordinator.startSync() }
            }
            .amgiSheetSize(.compact)
        }
        .sheet(isPresented: $showCloudSignIn) {
            CloudSignInSheet(isPresented: $showCloudSignIn) {
                endpoint = KeychainHelper.loadEndpoint()
                username = KeychainHelper.loadUsername()
                isLoggedIn = KeychainHelper.loadHostKey() != nil
                coordinator.cancel()
                Task { await coordinator.startSync() }
            }
            .amgiSheetSize(.form)
        }
        .confirmationDialog(
            "Delete Cloud Account?",
            isPresented: $showDeleteCloudConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete Account", role: .destructive) {
                Task { await deleteCloudAccount() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deletes your Ijuka Cloud account and its data on the server. Your local collection on this device is not deleted.")
        }
        .alert(
            "Couldn't Delete Account",
            isPresented: $showCloudDeleteFailed
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(cloudDeleteError ?? "")
        }
        .confirmationDialog(
            "Disable Sync?",
            isPresented: $showDisableConfirm,
            titleVisibility: .visible
        ) {
            Button("Disable", role: .destructive) { Task { await disableSync() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes the server, credentials, and switches the app to local-only mode.")
        }
    }

    // MARK: - Configured

    @ViewBuilder
    private func configuredSections(endpoint: String) -> some View {
        SettingsGroup {
            AnkiMobileAttributionView()
                .padding(.horizontal, AmgiSpacing.lg)
                .padding(.vertical, AmgiSpacing.md)
        }
        .padding(.top, AmgiSpacing.lg)

        SettingsSectionHeader(title: "Server")
        SettingsGroup {
            SettingsValueRow(
                title: "URL",
                value: endpoint,
                systemImage: "link",
                tone: .info,
                truncation: .middle
            )
        }

        SettingsSectionHeader(title: "Account")
        SettingsGroup {
            if isCloudAccount {
                SettingsValueRow(
                    title: "Account Type",
                    value: SyncAccountOption.ijukaCloud.title,
                    systemImage: "cloud",
                    tone: .accent
                )
                SettingsSeparator()
            }
            SettingsValueRow(
                title: "Username",
                value: username ?? "Not signed in",
                systemImage: "person.crop.circle",
                tone: .accent,
                isMuted: username == nil
            )
            SettingsSeparator()
            SettingsValueRow(
                title: "Credentials",
                value: isLoggedIn ? "Stored" : "Not signed in",
                systemImage: "key",
                tone: .neutral
            )
        }

        SettingsSectionHeader(title: "Actions")
        SettingsGroup {
            if !isLoggedIn {
                SettingsButtonRow(
                    title: "Sign In",
                    systemImage: "person.crop.circle",
                    tone: .accent
                ) {
                    showLogin = true
                }
                SettingsSeparator()
            }
            SettingsButtonRow(
                title: "Change Server",
                systemImage: "arrow.triangle.2.circlepath",
                tone: .info
            ) {
                showServerSetup = true
            }
            SettingsSeparator()
            SettingsButtonRow(
                title: "Logout",
                systemImage: "rectangle.portrait.and.arrow.right",
                tone: .danger,
                isDestructive: true
            ) {
                Task { await logout() }
            }
            .disabled(!isLoggedIn)
            if isCloudAccount {
                SettingsSeparator()
                SettingsButtonRow(
                    title: "Delete Cloud Account",
                    systemImage: "trash",
                    tone: .danger,
                    isDestructive: true
                ) {
                    showDeleteCloudConfirm = true
                }
            }
        }

        SettingsGroup {
            SettingsButtonRow(
                title: "Disable Sync (Local Only)",
                systemImage: "iphone.slash",
                tone: .danger,
                isDestructive: true
            ) {
                showDisableConfirm = true
            }
        }
        .padding(.top, AmgiSpacing.lg)
        SettingsFootnote("Stops syncing. Your local collection is unaffected.")
    }

    // MARK: - Not configured

    @ViewBuilder
    private var disabledSection: some View {
        SettingsGroup {
            SettingsValueRow(
                title: "Sync",
                value: "Disabled",
                systemImage: "iphone",
                tone: .neutral
            )
            SettingsSeparator()
            SettingsButtonRow(
                title: "Set Up Server",
                systemImage: "arrow.triangle.2.circlepath",
                tone: .accent
            ) {
                showServerSetup = true
            }
            // Third account type, offered only while the cloud flag is on;
            // with the flag off this row does not exist and the section is
            // byte-for-byte what it was before.
            if SyncAccountOption.available.contains(.ijukaCloud) {
                SettingsSeparator()
                SettingsButtonRow(
                    title: SyncAccountOption.ijukaCloud.title,
                    systemImage: "cloud",
                    tone: .accent
                ) {
                    showCloudSignIn = true
                }
            }
        }
        .padding(.top, AmgiSpacing.lg)
        SettingsFootnote("Amgi works fully offline. Add a server only if you want to sync with a hosted or self-hosted sync server.")
    }

    /// True when the active profile's sync account is an Ijuka Cloud
    /// account (flag on and a cloud record present). All cloud rows are
    /// gated on this plus `CloudAccounts.isEnabled`.
    private var isCloudAccount: Bool {
        CloudAccounts.isEnabled && CloudAccountStore.current() != nil
    }
}

private extension SyncSettingsView {
    func logout() async {
        await coordinator.cancelAndWait()
        await coordinator.signOut()
        forgetCloudAccount()
        username = nil
        isLoggedIn = false
    }

    func disableSync() async {
        await coordinator.cancelAndWait()
        await coordinator.signOut()
        forgetCloudAccount()
        $syncMode.withLock { $0 = .local }
        endpoint = nil
        username = nil
        isLoggedIn = false
    }

    /// Deletes the Ijuka Cloud account (guideline 5.1.1(v)): the server
    /// is asked first and the local account is removed only after it
    /// confirms — the same removal `signOut()` performs for any sync
    /// account. The local collection is never touched.
    func deleteCloudAccount() async {
        guard CloudAccounts.isEnabled, let record = CloudAccountStore.current() else { return }
        let api = CloudAccountAPI(serverBaseURL: record.serverBaseURL)
        do {
            try await api.deleteAccount(
                sessionToken: KeychainHelper.loadCloudSessionToken() ?? "",
                deleteURL: nil
            )
        } catch {
            cloudDeleteError = error.localizedDescription
            showCloudDeleteFailed = true
            return
        }
        await coordinator.cancelAndWait()
        await coordinator.signOut()
        removeCloudAccountLocally()
        endpoint = nil
        username = nil
        isLoggedIn = false
    }
}

private struct ServerSetupView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @Shared(.syncMode) private var syncMode
    @State private var url: String = KeychainHelper.loadEndpoint() ?? ""
    @State private var endpointError: String?
    let onSave: () -> Void

    var body: some View {
        NavigationStack {
            SettingsPage {
                SettingsSectionHeader(title: "Sync Server URL")
                SettingsGroup {
                    TextField(
                        "Sync server URL",
                        text: $url,
                        // Explicit prompt: the default placeholder picks up
                        // the tint and renders accent-blue inside the group.
                        prompt: Text("https://sync.example.com")
                            .foregroundStyle(palette.textTertiary)
                    )
                        .amgiFont(.body)
                        .foregroundStyle(palette.textPrimary)
                        .labelsHidden()
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .padding(.horizontal, AmgiSpacing.lg)
                        .padding(.vertical, AmgiSpacing.md)
                        .frame(minHeight: 44)
                }
                SettingsFootnote(endpointError ?? "Enter the URL of your sync server.")

                SettingsGroup {
                    SettingsButtonRow(
                        title: "Save",
                        systemImage: "checkmark",
                        tone: .accent,
                        action: save
                    )
                    .disabled(trimmed.isEmpty)
                }
                .padding(.top, AmgiSpacing.lg)
            }
            .navigationTitle("Sync Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private var trimmed: String {
        url.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private extension ServerSetupView {
    func save() {
        do {
            let normalized = try SyncEndpoint.normalized(trimmed)
            try KeychainHelper.saveEndpoint(normalized)
            endpointError = nil
            $syncMode.withLock { $0 = .custom }
            KeychainHelper.deleteHostKey()  // force re-auth on next sync
            forgetCloudAccount()
            onSave()
            dismiss()
        } catch {
            endpointError = error.localizedDescription
        }
    }
}

#if DEBUG

// MARK: - Preview

#Preview {
    NavigationStack { SyncSettingsView() }
}
#endif
