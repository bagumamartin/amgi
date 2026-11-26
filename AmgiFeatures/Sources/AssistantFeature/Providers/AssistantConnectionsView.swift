import AmgiAppCore
import AmgiTheme
import AmgiUI
import SwiftUI

/// Connected AI providers: ChatGPT (sign-in or API key), Claude (API key),
/// and any providers the user added by base URL. One panel, used by
/// Settings and by the chat's model menu.
struct AssistantConnectionsPanel: View {
    @Environment(\.palette) private var palette
    @State private var sheet: Sheet?
    private var store: AssistantProviderStore { .shared }

    enum Sheet: Identifiable {
        case openAI, anthropic
        /// Add (nil) or edit a custom provider.
        case custom(CustomProviderConfig?)
        var id: String {
            switch self {
            case .openAI: "openAI"
            case .anthropic: "anthropic"
            case .custom(let config): "custom.\(config?.id ?? "new")"
            }
        }
    }

    @AppStorage(AutomationPreferences.foundationModelsEnabledKey) private var appleEnabled = true

    var body: some View {
        VStack(spacing: 0) {
            appleRow
            appleConsentNote
            Divider().padding(.leading, 72)
            openAIRow
            openAIConsentRows
            Divider().padding(.leading, 72)
            anthropicRow
            anthropicConsentRow
            ForEach(store.customProviders) { config in
                Divider().padding(.leading, 72)
                customRow(config)
                if store.isConnected(config.provider) || store.hasCloudConsent(config.provider) {
                    ConsentRow(provider: config.provider, consented: store.hasCloudConsent(config.provider)) {
                        store.revokeCloudConsent(config.provider)
                    }
                }
            }
            Divider().padding(.leading, 72)
            addProviderRow
        }
        .modifier(ChatGPTPlanWelcome(store: .shared))
        .sheet(item: $sheet) { sheet in
            Group {
                switch sheet {
                case .openAI: ConnectOpenAISheet()
                case .anthropic: APIKeySheet(provider: .anthropic)
                case .custom(let config): CustomProviderSheet(existing: config)
                }
            }
            .amgiSheetSize(.form)
            .amgiSheetFormStyle()
        }
    }

    // MARK: Data-sharing consent (App Store 5.1.2(i))

    /// On-device needs no consent; say so where the cloud rows ask for it.
    private var appleConsentNote: some View {
        ConsentNote(
            text: "Apple Intelligence runs on this device — nothing is sent anywhere, so it needs no consent.",
            systemImage: "lock.shield"
        )
    }

    private var openAIConsentRows: some View {
        VStack(spacing: AmgiSpacing.xs) {
            if store.isConnected(.chatGPT) || store.hasCloudConsent(.chatGPT) {
                ConsentRow(provider: .chatGPT, consented: store.hasCloudConsent(.chatGPT)) {
                    store.revokeCloudConsent(.chatGPT)
                }
            }
            if store.isConnected(.openAI) || store.hasCloudConsent(.openAI) {
                ConsentRow(provider: .openAI, consented: store.hasCloudConsent(.openAI)) {
                    store.revokeCloudConsent(.openAI)
                }
            }
        }
    }

    private var anthropicConsentRow: some View {
        Group {
            if store.isConnected(.anthropic) || store.hasCloudConsent(.anthropic) {
                ConsentRow(provider: .anthropic, consented: store.hasCloudConsent(.anthropic)) {
                    store.revokeCloudConsent(.anthropic)
                }
            }
        }
    }

    private var appleRow: some View {
        let availability = FoundationModelService.availability
        return ConnectionRow(
            provider: .apple, title: L10n.text("Apple Intelligence"),
            status: availability == .ready ? L10n.text("Private, on this device") : availability.detail,
            busy: false, error: nil
        ) {
            Toggle("Use Apple Intelligence", isOn: $appleEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(palette.accent)
        }
    }

    private var openAIRow: some View {
        let chatGPT = store.isConnected(.chatGPT)
        let key = store.isConnected(.openAI)
        let status: String = switch (chatGPT, key) {
        case (true, true): L10n.text("ChatGPT plan and API key")
        case (true, false): store.chatGPTEmail ?? L10n.text("Using your ChatGPT plan")
        case (false, true): L10n.text("Connected with an API key")
        case (false, false): L10n.text("ChatGPT plan or API key")
        }
        return ConnectionRow(
            provider: .chatGPT, title: "OpenAI",
            status: status,
            busy: store.loading.contains(.chatGPT) || store.loading.contains(.openAI),
            error: store.lastError[.chatGPT] ?? store.lastError[.openAI]
        ) {
            if chatGPT || key {
                Menu {
                    if chatGPT {
                        Button("Sign Out of ChatGPT", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                            Task { await store.disconnect(.chatGPT) }
                        }
                    } else {
                        Button("Continue with ChatGPT", systemImage: "person.crop.circle") { Task { await store.signInWithChatGPT() } }
                    }
                    if key {
                        Button("Remove API Key", systemImage: "key.slash", role: .destructive) { Task { await store.disconnect(.openAI) } }
                    } else {
                        Button("Add API Key…", systemImage: "key") { sheet = .openAI }
                    }
                } label: {
                    ConnectionButtonLabel(title: L10n.text("Manage"), prominent: false)
                }
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .fixedSize()
            } else {
                Button { sheet = .openAI } label: { ConnectionButtonLabel(title: L10n.text("Connect"), prominent: true) }
                    .buttonStyle(.plain)
            }
        }
    }

    private var anthropicRow: some View {
        let connected = store.isConnected(.anthropic)
        return ConnectionRow(
            provider: .anthropic, title: "Claude",
            status: connected ? L10n.text("Connected with an API key") : L10n.text("Anthropic API key"),
            busy: store.loading.contains(.anthropic), error: store.lastError[.anthropic]
        ) {
            if connected {
                Button { Task { await store.disconnect(.anthropic) } } label: {
                    ConnectionButtonLabel(title: L10n.text("Remove"), prominent: false)
                }
                .buttonStyle(.plain)
            } else {
                Button { sheet = .anthropic } label: { ConnectionButtonLabel(title: L10n.text("Connect"), prominent: true) }
                    .buttonStyle(.plain)
            }
        }
    }
}

extension AssistantConnectionsPanel {
    private func customRow(_ config: CustomProviderConfig) -> some View {
        let provider = config.provider
        let host = config.baseURL.host() ?? config.baseURL.absoluteString
        return ConnectionRow(
            provider: provider, title: config.name,
            status: host,
            busy: store.loading.contains(provider), error: store.lastError[provider]
        ) {
            Menu {
                Button("Edit…", systemImage: "pencil") { sheet = .custom(config) }
                Button("Refresh Models", systemImage: "arrow.clockwise") { Task { await store.refreshModels(provider) } }
                Button("Remove Provider", systemImage: "trash", role: .destructive) { Task { await store.disconnect(provider) } }
            } label: {
                ConnectionButtonLabel(title: L10n.text("Manage"), prominent: false)
            }
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
        }
    }

    private var addProviderRow: some View {
        Button { sheet = .custom(nil) } label: {
            HStack(spacing: AmgiSpacing.lg) {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 40, height: 40)
                    .background(palette.background, in: RoundedRectangle(cornerRadius: 40 * 0.26, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add a Provider").amgiFont(.bodyEmphasis).foregroundStyle(palette.textPrimary)
                    Text("Any OpenAI- or Anthropic-compatible API").amgiFont(.caption).foregroundStyle(palette.textSecondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, AmgiSpacing.lg)
            .padding(.vertical, AmgiSpacing.md)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct ConnectionRow<Trailing: View>: View {
    let provider: AssistantProvider
    let title: String
    let status: String
    let busy: Bool
    let error: String?
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
            HStack(spacing: AmgiSpacing.lg) {
                ProviderMark(provider: provider)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).amgiFont(.bodyEmphasis).foregroundStyle(palette.textPrimary).lineLimit(1)
                    Text(status).amgiFont(.caption).foregroundStyle(palette.textSecondary).lineLimit(1).truncationMode(.middle)
                }
                .layoutPriority(1)
                Spacer(minLength: AmgiSpacing.sm)
                if busy { ProgressView().controlSize(.small) } else { trailing().fixedSize() }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 56)
            }
        }
        .padding(.horizontal, AmgiSpacing.lg)
        .padding(.vertical, AmgiSpacing.md)
    }
}

private struct ConnectionButtonLabel: View {
    let title: String
    let prominent: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        Text(title)
            .amgiFont(.captionBold)
            .foregroundStyle(prominent ? palette.background : palette.textPrimary)
            .padding(.horizontal, AmgiSpacing.md)
            .frame(height: 32)
            .background(prominent ? palette.textPrimary : palette.background, in: Capsule())
            .contentShape(Capsule())
    }
}

/// One line of consent copy under a provider row.
private struct ConsentNote: View {
    let text: String
    let systemImage: String
    @Environment(\.palette) private var palette

    var body: some View {
        Label(text, systemImage: systemImage)
            .amgiFont(.caption)
            .foregroundStyle(palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 56)
            .padding(.trailing, AmgiSpacing.lg)
            .padding(.bottom, AmgiSpacing.md)
    }
}

/// A provider's data-sharing consent and its Revoke, which resets it so the
/// next cloud turn asks again (App Store 5.1.2(i)).
private struct ConsentRow: View {
    let provider: AssistantProvider
    let consented: Bool
    let onRevoke: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: AmgiSpacing.sm) {
            Image(systemName: consented ? "checkmark.shield.fill" : "shield")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(consented ? palette.positive : palette.textTertiary)
            Text(consented
                 ? "\(provider.title) may receive your messages and attached context"
                 : "Nothing is sent to \(provider.title) yet")
                .amgiFont(.caption)
                .foregroundStyle(palette.textSecondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: AmgiSpacing.sm)
            if consented {
                Button("Revoke", role: .destructive, action: onRevoke)
                    .amgiFont(.captionBold)
                    .foregroundStyle(palette.warning)
            }
        }
        .padding(.leading, 56)
        .padding(.trailing, AmgiSpacing.lg)
        .padding(.bottom, AmgiSpacing.md)
    }
}

// MARK: - Connect to OpenAI

/// Craft-style chooser: sign in with ChatGPT (primary), or paste a key.
private struct ConnectOpenAISheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var usesKey = false
    private var store: AssistantProviderStore { .shared }

    var body: some View {
        NavigationStack {
            if usesKey {
                APIKeyForm(provider: .openAI) { dismiss() }
            } else {
                VStack(alignment: .leading, spacing: AmgiSpacing.lg) {
                    Text("Use your ChatGPT plan, or an OpenAI Platform API key billed to your OpenAI account. Messages go straight from this device to OpenAI; Ijuka runs no server in between, and charges nothing for this.")
                        .amgiFont(.body)
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let error = store.lastError[.chatGPT] {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .amgiFont(.caption)
                            .foregroundStyle(palette.warning)
                    }
                    Spacer(minLength: 0)
                    ContinueWithChatGPTButton(isLoading: store.loading.contains(.chatGPT)) {
                        Task {
                            await store.signInWithChatGPT()
                            if store.isConnected(.chatGPT) { dismiss() }
                        }
                    }
                    // OpenAI only accepts a plain-HTTP loopback redirect, which
                    // Safari's optional "Not Secure Connection Warning" stops on.
                    Label("If Safari warns that 127.0.0.1 isn't secure, that address is Ijuka on this device receiving your sign-in. Choose Visit Website to finish.", systemImage: "info.circle")
                        .amgiFont(.micro)
                        .foregroundStyle(palette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button { usesKey = true } label: {
                        Text("Use an OpenAI API Key")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                            .frame(maxWidth: .infinity, minHeight: 45)
                            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: AmgiRadius.inset, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: AmgiRadius.inset, style: .continuous).strokeBorder(palette.separator, lineWidth: 1) }
                    }
                    .buttonStyle(.plain)
                }
                .padding(AmgiSpacing.xl)
                .navigationTitle("Connect to OpenAI")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            }
        }
        .presentationDetents([.medium, .large])
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 360)
        #endif
    }
}

private struct APIKeySheet: View {
    let provider: AssistantProvider
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack { APIKeyForm(provider: provider) { dismiss() } }
            .presentationDetents([.medium])
            #if os(macOS)
            .frame(minWidth: 420, minHeight: 300)
            #endif
    }
}

private struct APIKeyForm: View {
    let provider: AssistantProvider
    let done: () -> Void
    @Environment(\.palette) private var palette
    @State private var key = ""
    @FocusState private var focused: Bool
    private var store: AssistantProviderStore { .shared }

    private var keysURL: URL {
        provider == .anthropic
            ? URL(string: "https://console.anthropic.com/settings/keys")!
            : URL(string: "https://platform.openai.com/api-keys")!
    }

    var body: some View {
        Form {
            Section {
                SecureField(provider == .anthropic ? "sk-ant-…" : "sk-…", text: $key)
                    .focused($focused)
                    .textContentType(.password)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .onSubmit(save)
            } footer: {
                VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                    if let error = store.lastError[provider] {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(palette.warning)
                    }
                    Text("Stored in this device's keychain and sent only to \(provider == .anthropic ? "Anthropic" : "OpenAI"). Usage is billed to your account.")
                    Link("Create a key", destination: keysURL)
                }
            }
        }
        .navigationTitle(provider == .anthropic ? "Anthropic API Key" : "OpenAI API Key")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: done) }
            ToolbarItem(placement: .confirmationAction) {
                if store.loading.contains(provider) {
                    ProgressView()
                } else {
                    Button("Save", action: save).disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .onAppear { focused = true }
    }

    private func save() {
        Task { if await store.connect(provider, apiKey: key) { done() } }
    }
}

// MARK: - From the chat

/// The connections panel as a sheet, opened from the chat's model menu.
struct AssistantConnectionsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                    Text("Connect your own account to use stronger models and to attach photos and PDFs. Apple Intelligence stays available, on this device.")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, AmgiSpacing.xs)
                    AssistantConnectionsPanel()
                        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: AmgiRadius.card, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: AmgiRadius.card, style: .continuous).strokeBorder(palette.separator, lineWidth: 0.5)
                        }
                }
                .padding(AmgiSpacing.lg)
            }
            .background(palette.surface)
            .navigationTitle("AI Connections")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 360)
        #endif
    }
}
