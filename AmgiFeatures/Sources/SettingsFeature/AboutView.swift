import SwiftUI
import AmgiUI
import AmgiTheme

#if os(macOS)
extension Notification.Name {
    /// Keep in sync with `MacSparkleUpdater.checkForUpdatesNotification` in
    /// AmgiApp/Sources/MacSparkleUpdater.swift.
    static let amgiCheckForUpdates = Notification.Name("amgi.mac.sparkle.checkForUpdates")
}
#endif

struct AboutView: View {
    private var appVersion: String {
        let bundle = Bundle.main
        let short = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let build = bundle.infoDictionary?["CFBundleVersion"] as? String ?? "—"
        return "\(short) (\(build))"
    }

    var body: some View {
        SettingsPage {
            #if os(macOS)
            // Sparkle self-updater (Mac-only distribution; iOS ships through
            // the App Store). The button posts a notification that the app
            // target's MacSparkleUpdater observes — SettingsFeature does not
            // link Sparkle, so the two sides only share this name.
            SettingsSectionHeader(title: "Updates")
            SettingsGroup {
                SettingsButtonRow(
                    title: "Check for Updates…",
                    systemImage: "arrow.down.circle",
                    tone: .accent
                ) {
                    NotificationCenter.default.post(name: .amgiCheckForUpdates, object: nil)
                }
                SettingsSeparator()
                SettingsValueRow(
                    title: "Automatic updates",
                    value: "On",
                    systemImage: "checkmark.circle",
                    tone: .review
                )
            }
            #endif

            SettingsSectionHeader(title: "Ijuka")
            SettingsGroup {
                SettingsValueRow(
                    title: "Version",
                    value: appVersion,
                    systemImage: "number",
                    tone: .info
                )
                SettingsSeparator()
                SettingsValueRow(
                    title: "Runyoro meaning",
                    value: "Ijuka — remember or recall",
                    systemImage: "character.book.closed",
                    tone: .mature
                )
            }

            SettingsSectionHeader(title: "Acknowledgements")
            SettingsGroup {
                SettingsValueRow(
                    title: "Anki engine",
                    value: "ankitects/anki",
                    systemImage: "shippingbox",
                    tone: .accent
                )
                SettingsSeparator()
                SettingsValueRow(
                    title: "Community",
                    value: "DreamAfar — fork contributor",
                    systemImage: "person.2",
                    tone: .learning
                )
            }

            SettingsSectionHeader(title: "Legal & Privacy")
            SettingsGroup {
                SettingsRowLink(
                    title: "Privacy Policy",
                    systemImage: "hand.raised",
                    tone: .accent
                ) {
                    PrivacyPolicyView()
                }
            }

            SettingsFootnote("Ijuka uses the official Anki Rust backend. The backend code is licensed under AGPL-3.0 and remains the work of its authors.")
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#if DEBUG

// MARK: - Preview

#Preview {
    NavigationStack { AboutView() }
}
#endif
