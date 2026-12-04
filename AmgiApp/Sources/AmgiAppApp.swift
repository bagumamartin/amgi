// AmgiApp/Sources/AmgiAppApp.swift
import SwiftUI
import RootFeature
import WidgetFeature
import AppIntents
import AppIntentsFeature
#if os(macOS)
import AmgiAppCore
import AppKit
import MCPFeature
#endif
#if os(iOS)
import UIKit
#endif

struct IjukaAppIntents: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] {
        [
            IjukaRootIntentsPackage.self,
            IjukaAutomationIntentsPackage.self,
            IjukaWidgetIntentsPackage.self,
        ]
    }
}

/// The app's Siri phrases and Spotlight shortcuts. It lives in the app target
/// because App Shortcuts are only extracted from the main bundle's own code:
/// a provider declared in a package compiles but registers no phrases, and an
/// app may have only one provider. The intents themselves stay in RootFeature
/// and AppIntentsFeature. Phrases use `\(.applicationName)` so they localize
/// with the app name.
struct IjukaShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: DueCountIntent(),
            phrases: [
                "how many cards are due in \(.applicationName)",
                "what's due in \(.applicationName)",
                "due count in \(.applicationName)",
                "how much is due in \(.applicationName)",
            ],
            shortTitle: "Due Count",
            systemImageName: "checkmark.circle.fill"
        )
        AppShortcut(
            intent: StartReviewIntent(),
            phrases: [
                "start review in \(.applicationName)",
                "review cards in \(.applicationName)",
            ],
            shortTitle: "Start Review",
            systemImageName: "play.circle.fill"
        )
        AppShortcut(
            intent: AddNoteIntent(),
            phrases: [
                "add a card in \(.applicationName)",
                "quick capture in \(.applicationName)",
            ],
            shortTitle: "Quick Add Card",
            systemImageName: "plus.square.on.square"
        )
        AppShortcut(
            intent: SearchNotesIntent(),
            phrases: [
                "search notes in \(.applicationName)",
            ],
            shortTitle: "Search Notes",
            systemImageName: "magnifyingglass"
        )
        AppShortcut(
            intent: SyncNowIntent(),
            phrases: [
                "sync \(.applicationName)",
            ],
            shortTitle: "Sync Now",
            systemImageName: "arrow.triangle.2.circlepath"
        )
        AppShortcut(
            intent: OpenDeckIntent(),
            phrases: [
                "open \(\.$target) in \(.applicationName)",
            ],
            shortTitle: "Open Deck",
            systemImageName: "rectangle.stack"
        )

        AppShortcut(
            intent: SearchIjukaIntent(),
            phrases: [
                "search \(.applicationName)",
                "search my cards in \(.applicationName)",
            ],
            shortTitle: "Search Ijuka",
            systemImageName: "magnifyingglass"
        )
        AppShortcut(
            intent: AskStudyAssistantIntent(),
            phrases: [
                "ask \(.applicationName)",
                "ask my study assistant in \(.applicationName)",
            ],
            shortTitle: "Ask Study Assistant",
            systemImageName: "sparkles"
        )
        AppShortcut(
            intent: OpenNoteIntent(),
            phrases: [
                "open \(\.$note) in \(.applicationName)",
            ],
            shortTitle: "Open Note",
            systemImageName: "note.text"
        )
        // The provider is capped at 10 shortcuts; this is the 10th. The
        // remaining new intents stay available in Shortcuts/Siri without a
        // dedicated phrase.
        AppShortcut(
            intent: FindCardsIntent(),
            phrases: [
                "find cards in \(.applicationName)",
                "find notes in \(.applicationName)",
            ],
            shortTitle: "Find Cards",
            systemImageName: "magnifyingglass"
        )
    }
}

/// The iOS app target holds only `@main`. Dependency composition lives in
/// `AmgiRoot.bootstrap()` and view composition in `RootView`, both in the
/// `RootFeature` package target — which is what lets every other feature
/// module drop from `public` to `package`.
@main
struct AnkiAppApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AmgiAppDelegate.self) private var appDelegate
    #endif
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AmgiIOSAppDelegate.self) private var appDelegate
    #endif

    init() {
        #if os(macOS)
        // Background launch (started by the bundled ijuka-mcp helper when it
        // needs the MCP socket): no Dock icon and no window — the app only
        // serves agents. Set the activation policy before SwiftUI creates
        // any window.
        if AppLaunchMode.isMCPBackgroundLaunch {
            // NSApp is still nil inside App.init; force the shared instance so
            // the policy is set before SwiftUI creates any window.
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.accessory)
        }
        #endif
        AmgiRoot.bootstrap()
        #if os(macOS)
        MCPAgentServerBootstrap.start()
        #endif
        Self.keepShortcutParametersCurrent()
    }

    /// Phrases with a parameter ("open ‹deck› in Ijuka") match only values
    /// the system was handed through `updateAppShortcutParameters()`; without
    /// the call Siri never recognizes them.
    private static func keepShortcutParametersCurrent() {
        IjukaShortcuts.updateAppShortcutParameters()
        NotificationCenter.default.addObserver(
            forName: Notification.Name("amgi.automation.decksDidChange"), object: nil, queue: .main
        ) { _ in
            IjukaShortcuts.updateAppShortcutParameters()
        }
    }
    var body: some Scene {
        #if os(macOS)
        AmgiRoot.scenes.commands {
            // Sparkle's SPUStandardUpdaterController provides the
            // checkForUpdates: action but no menu item, so the
            // "Check for Updates…" command is added here (Mac only —
            // Sparkle is not linked on iOS).
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    Task { @MainActor in MacSparkleUpdater.checkForUpdates() }
                }
                .keyboardShortcut("u", modifiers: .command)
            }
        }
        #else
        AmgiRoot.scenes
        #endif
    }
}

#if os(iOS)
@MainActor
private final class AmgiIOSAppDelegate: NSObject, UIApplicationDelegate {
    private static var orientationMask: UIInterfaceOrientationMask =
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .portrait
    private var orientationObserver: NSObjectProtocol?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        orientationObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("amgi.epub.orientationLockChanged"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let rawValue = notification.userInfo?["orientationMask"] as? UInt else { return }
            Task { @MainActor in self?.applyOrientationMask(UIInterfaceOrientationMask(rawValue: rawValue)) }
        }
        return true
    }

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        Self.orientationMask
    }

    private func applyOrientationMask(_ mask: UIInterfaceOrientationMask) {
        Self.orientationMask = mask
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        }
    }
}
#endif

#if os(macOS)
/// macOS single-instance guard for URL and document launches.
///
/// Clicking a widget delivers `amgi://study` through LaunchServices. When the
/// URL scheme is registered to a different copy of the app than the one
/// currently running (e.g. the Xcode-launched build in DerivedData vs. a copy
/// in /Applications), LaunchServices can start a second process. Detect that
/// here and hand off to the running instance instead of showing a duplicate
/// window. Normal launches (Run in Xcode, Dock, Finder) carry no URL and are
/// untouched.
///
/// Lives in the app target (not RootFeature): AppKit can only appear in
/// public API through a `public import`, which the feature module avoids.
@MainActor
private final class AmgiAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Start the Sparkle updater (feed URL, EdDSA public key and the
        // automatic-checks flag come from Info.plist).
        MacSparkleUpdater.start()
        if AppLaunchMode.isMCPBackgroundLaunch {
            NSApp.setActivationPolicy(.accessory)
            hideWindows()
            // SwiftUI may order the WindowGroup window front after this point.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.hideWindows()
            }
        }
    }

    func applicationShouldHandleReopen(_ application: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // The user opened Ijuka normally (Finder, `open`, Dock) while a
        // background instance started by the MCP helper is running: become a
        // normal app with its existing window, and skip the default reopen.
        !MCPAgentServerBootstrap.promoteToForegroundIfBackground()
    }

    private func hideWindows() {
        for window in NSApp.windows { window.setIsVisible(false) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let forwardable = urls.filter { $0.scheme == "amgi" || $0.isFileURL }
        guard !forwardable.isEmpty else { return }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let bundleID = Bundle.main.bundleIdentifier ?? "com.bagumamartin.ijuka"
        guard let existing = NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleID)
            .first(where: { $0.processIdentifier != ownPID })
        else { return } // First instance — SwiftUI's onOpenURL handles the URL.

        // Activation alone does not replay LaunchServices' payload into the
        // already-running process. Forward every URL explicitly before this
        // duplicate exits so widget, deep-link, Finder, and Files opens keep
        // their destination and multi-file selections.
        for url in forwardable {
            DistributedNotificationCenter.default().post(
                name: Notification.Name("com.ijuka.app.forwarded-url"),
                object: nil,
                userInfo: ["url": url.absoluteString]
            )
        }
        if #available(macOS 14.0, *) {
            existing.activate(options: [.activateAllWindows])
        } else {
            existing.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        }
        NSApp.terminate(nil)
    }
}
#endif
