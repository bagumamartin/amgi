// AmgiApp/Sources/MacSparkleUpdater.swift
#if os(macOS)
import AppKit
import Sparkle

/// Sparkle 2 self-updater wiring for the Mac build.
///
/// Sparkle is linked only for the macOS destination (the package dependency
/// in `project.yml` carries `destinationFilters: [macOS]`), so this file is
/// compiled — and Sparkle linked — on Mac only; the iOS app never sees it.
///
/// The updater is a `SPUStandardUpdaterController` started once from the
/// app delegate. The "Check for Updates…" menu command lives in
/// `AmgiAppApp.body` (SwiftUI `.commands`); Settings (About → Updates, in
/// SettingsFeature) triggers a manual check by posting
/// `checkForUpdatesNotification`, which keeps Sparkle out of the
/// AmgiFeatures package graph.
enum MacSparkleUpdater {
    /// Keep in sync with `Notification.Name.amgiCheckForUpdates` in
    /// SettingsFeature/AboutView.swift (the two modules cannot share a
    /// constant without linking Sparkle into the package).
    static let checkForUpdatesNotification = Notification.Name("amgi.mac.sparkle.checkForUpdates")

    @MainActor
    static var updaterController: SPUStandardUpdaterController?

    /// Creates and starts the updater. Called from
    /// `AmgiAppDelegate.applicationDidFinishLaunching`.
    @MainActor
    static func start() {
        guard updaterController == nil else { return }
        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        updaterController = controller
        NotificationCenter.default.addObserver(
            forName: checkForUpdatesNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in controller.checkForUpdates(nil) }
        }
    }

    @MainActor
    static func checkForUpdates() {
        updaterController?.checkForUpdates(nil)
    }
}
#endif
