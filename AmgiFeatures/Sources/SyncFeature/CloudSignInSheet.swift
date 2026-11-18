import AuthenticationServices
package import Foundation
package import SwiftUI
import AmgiTheme
import AmgiUI
import AmgiAppCore
import AnkiSync
#if os(macOS)
import AppKit
#endif

/// Ijuka Cloud sign-in sheet. Reachable only while
/// `CloudAccounts.isEnabled` is true (the Accounts settings row that
/// presents it is flag-gated).
///
/// Flow: server address (prefilled from `CloudAccountAPI.officialServerBaseURL`
/// once that constant is set — nil today, so the field is required) →
/// `GET /.well-known/ijuka-cloud` → the server's web login in an
/// `ASWebAuthenticationSession` (callback scheme `ijuka-cloud`) → the
/// callback's `code` is exchanged at `POST /api/app/token` → the
/// returned sync endpoint/key are stored through the existing
/// custom-server path. See `CloudAccountAPI`'s doc comment for the
/// full contract.
package struct CloudSignInSheet: View {
    @Binding var isPresented: Bool
    let onSuccess: () -> Void

    @Environment(\.palette) private var palette

    @State private var serverAddress: String = CloudAccountAPI.officialServerBaseURL ?? ""
    @State private var isBusy = false
    @State private var errorMessage: String?

    package init(isPresented: Binding<Bool>, onSuccess: @escaping () -> Void) {
        self._isPresented = isPresented
        self.onSuccess = onSuccess
    }

    package var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(
                        "Server address",
                        text: $serverAddress,
                        prompt: Text("https://cloud.example.com")
                            .foregroundStyle(palette.textTertiary)
                    )
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .disabled(isBusy)
                    if let errorMessage {
                        Text(errorMessage)
                            .foregroundStyle(palette.danger)
                            .amgiFont(.caption)
                    }
                } header: {
                    Text("Ijuka Cloud Server")
                } footer: {
                    if CloudAccountAPI.officialServerBaseURL == nil {
                        Text("Enter the address of your Ijuka Cloud server. The server's login page opens in a browser window; signing in there connects sync.")
                    } else {
                        Text("Sign in with your Ijuka Cloud account. Sync credentials are issued by the server.")
                    }
                }

                Section {
                    Button {
                        Task { await signIn() }
                    } label: {
                        if isBusy {
                            ProgressView()
                                #if !os(macOS)
                                .frame(maxWidth: .infinity)
                                #endif
                        } else {
                            Text("Continue")
                                #if !os(macOS)
                                .frame(maxWidth: .infinity)
                                #endif
                        }
                    }
                    #if os(macOS)
                    .amgiProminentButtonStyle()
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    #endif
                    .disabled(trimmedAddress.isEmpty || isBusy)
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("Ijuka Cloud")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { isPresented = false }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
    }

    private var trimmedAddress: String {
        serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private extension CloudSignInSheet {
    func signIn() async {
        guard CloudAccounts.isEnabled else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            let api = CloudAccountAPI(serverBaseURL: trimmedAddress)
            let discovery = try await api.discover()
            let loginURL = try Self.loginURL(discovery.loginURL, base: api.serverBaseURL)
            let callback = try await CloudWebLogin.authenticate(loginURL: loginURL)
            guard let code = CloudCallback.code(from: callback) else {
                throw CloudAccountAPIError.missingCode
            }
            let token = try await api.exchangeCode(code)
            try storeCloudAccount(serverBaseURL: trimmedAddress, token: token)
            isPresented = false
            onSuccess()
        } catch let error as CloudAccountAPIError {
            errorMessage = error.localizedDescription
        } catch is CancellationError {
            // The surrounding task was cancelled; nothing to report.
            return
        } catch {
            // A cancelled web login is not an error worth showing.
            if CloudWebLogin.isCancellation(error) { return }
            errorMessage = error.localizedDescription
        }
    }

    /// Resolves the discovery's `login_url`, which may be absolute or
    /// server-relative, against the server base.
    static func loginURL(_ loginURL: String, base: String) throws(CloudAccountAPIError) -> URL {
        if let url = URL(string: loginURL), url.scheme != nil {
            return url
        }
        let normalizedBase = (try? SyncEndpoint.normalized(base)) ?? base
        guard let baseURL = URL(string: normalizedBase),
              let resolved = URL(string: loginURL, relativeTo: baseURL)?.absoluteURL
        else {
            throw CloudAccountAPIError.invalidServerAddress(base)
        }
        return resolved
    }
}

/// Wraps `ASWebAuthenticationSession` in an async call: opens the
/// server's web login and returns the `ijuka-cloud://` callback URL.
@MainActor
private enum CloudWebLogin {
    static func authenticate(loginURL: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: loginURL,
                callbackURLScheme: CloudAccountAPI.callbackScheme
            ) { url, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let url {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(throwing: CloudAccountAPIError.missingCode)
                }
            }
            #if os(macOS)
            session.presentationContextProvider = PresentationContext()
            #endif
            session.start()
        }
    }

    static func isCancellation(_ error: any Error) -> Bool {
        guard let sessionError = error as? ASWebAuthenticationSessionError else { return false }
        return sessionError.code == .canceledLogin
    }

    #if os(macOS)
    private final class PresentationContext: NSObject, ASWebAuthenticationPresentationContextProviding {
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            NSApp.keyWindow ?? ASPresentationAnchor()
        }
    }
    #endif
}

#if DEBUG

// MARK: - Preview

#Preview {
    CloudSignInSheet(isPresented: .constant(true), onSuccess: {})
}
#endif
