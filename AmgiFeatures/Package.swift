// swift-tools-version: 6.2

import PackageDescription

// Opt-in debug diagnostics, off by default. ANY use of unsafeFlags opts a
// target out of explicit-module compilation caching (commit 8fc0fa7), so these
// are gated behind an env var instead of always-on. Turn on deliberately:
//   AMGI_DIAGNOSTICS=1 xcodebuild ...   (or `swift build`)
let diagnosticFlags: [SwiftSetting] = Context.environment["AMGI_DIAGNOSTICS"] != nil
    ? [.unsafeFlags(
        [
            "-enable-actor-data-race-checks",
            "-warn-implicit-overrides",
            "-Xfrontend", "-warn-long-function-bodies=200",
            "-Xfrontend", "-warn-long-expression-type-checking=200",
        ],
        .when(configuration: .debug)
    )]
    : []

// StrictConcurrency dropped: it's the implicit default under .v6 language mode.
let sharedSwiftSettings: [SwiftSetting] = [
    .enableExperimentalFeature("IsolatedAny"),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .enableUpcomingFeature("FullTypedThrows"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableExperimentalFeature("AccessLevelOnImport"),
    .enableExperimentalFeature("StrictMemorySafety"),
    .enableExperimentalFeature("StrictSendableMetatypes"),
] + diagnosticFlags

let package = Package(
    name: "AmgiFeatures",
    // Required for the String Catalog in AmgiAppCore to be treated as a
    // localization resource rather than an opaque file: without it SwiftPM
    // neither copies the .lproj variants into the resource bundle nor
    // resolves `String(localized:bundle:)` against it. "en" is the source
    // language, not a promise that English is the only shipped language.
    defaultLocalization: "en",
    platforms: [.iOS("26.0"), .macOS("26.0"), .watchOS(.v11)],
    products: [
        .library(name: "AmgiAppCore", targets: ["AmgiAppCore"]),
        .library(name: "AmgiAppShared", targets: ["AmgiAppShared"]),
        .library(name: "AppIntentsFeature", targets: ["AppIntentsFeature"]),
        .library(name: "AssistantFeature", targets: ["AssistantFeature"]),
        .library(name: "MCPFeature", targets: ["MCPFeature"]),
        .library(name: "AmgiCharts", targets: ["AmgiCharts"]),
        .library(name: "TemplatesFeature", targets: ["TemplatesFeature"]),
        .library(name: "StatsFeature", targets: ["StatsFeature"]),
        .library(name: "BrowseFeature", targets: ["BrowseFeature"]),
        .library(name: "SyncFeature", targets: ["SyncFeature"]),
        .library(name: "ReaderFeature", targets: ["ReaderFeature"]),
        .library(name: "AmgiReviewCore", targets: ["AmgiReviewCore"]),
        .library(name: "ReviewFeature", targets: ["ReviewFeature"]),
        .library(name: "DecksFeature", targets: ["DecksFeature"]),
        .library(name: "WidgetFeature", targets: ["WidgetFeature"]),
        .library(name: "SettingsFeature", targets: ["SettingsFeature"]),
        .library(name: "WatchFeature", targets: ["WatchFeature"]),
        .library(name: "RootFeature", targets: ["RootFeature"]),
    ],
    dependencies: [
        .package(path: ".."),
        .package(path: "../AmgiUI"),
        .package(path: "../AmgiReader"),
        .package(path: "../AmgiIcons"),
        .package(path: "../AmgiEmbeddings"),
        .package(url: "https://github.com/ManifoldKit/ManifoldKit.git", exact: "0.79.0"),
        .package(url: "https://github.com/pointfreeco/swift-dependencies", from: "1.0.0"),
        .package(url: "https://github.com/pointfreeco/swift-sharing", from: "2.0.0"),
        .package(url: "https://github.com/pointfreeco/swift-navigation", from: "2.0.0"),
        .package(url: "https://github.com/pointfreeco/swift-case-paths", from: "1.0.0"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.19"),
        // The in-app MCP server (MCPFeature, macOS only): official MCP SDK +
        // swift-log for its Transport protocol.
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "0.11.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.0.0"),
        // Programmatic interactive mascot runtime (iOS + macOS only; never linked by watchOS/widget).
        .package(url: "https://github.com/rive-app/rive-ios", from: "6.0.0"),
    ],
    targets: [
        .target(
            name: "AmgiAppCore",
            dependencies: [
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "Sharing", package: "swift-sharing"),
            ],
            // The app's String Catalog. AmgiAppCore is the only target the
            // app, the widget, and the watch all link, so it is the only
            // place a single copy of the catalog can live for `L10n` and
            // `AppLocale` to agree on. The app / widget / watch targets each
            // add the same file to their own bundle — SwiftUI's `Text("…")`
            // resolves through `Bundle.main`, not through here.
            resources: [.process("Resources")],
            swiftSettings: sharedSwiftSettings
        ),
        .testTarget(
            name: "AmgiAppCoreTests",
            dependencies: [
                "AmgiAppCore",
                .product(name: "AnkiKit", package: "amgi"),
            ],
            swiftSettings: sharedSwiftSettings
        ),
        .target(
            name: "AmgiAppShared",
            dependencies: [
                "AmgiReviewCore",
                .product(name: "AmgiReader", package: "AmgiReader"),
                "AmgiAppCore",
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AnkiBackend", package: "amgi"),
                .product(name: "AnkiClients", package: "amgi"),
                .product(name: "AnkiServices", package: "amgi"),
                .product(name: "AmgiCardWeb", package: "amgi"),
                .product(name: "AmgiTheme", package: "AmgiUI"),
                .product(name: "AmgiUI", package: "AmgiUI"),
                .product(name: "AmgiIcons", package: "AmgiIcons"),
                .product(name: "AmgiEmbeddings", package: "AmgiEmbeddings"),
                .product(name: "Dependencies", package: "swift-dependencies"),
                // Rewrites a staged .colpkg to also carry the reader library
                // (see ReaderBackupBundle). Needed because the colpkg itself
                // is written by the Rust engine, which knows nothing about it.
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            ],
            swiftSettings: sharedSwiftSettings
        ),
        .testTarget(
            name: "AmgiAppSharedTests",
            dependencies: [
                "AmgiAppShared",
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AnkiClients", package: "amgi"),
                .product(name: "AnkiServices", package: "amgi"),
                .product(name: "Dependencies", package: "swift-dependencies"),
                // ReaderBackupBundle round-trips a colpkg through ZIP.
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            ],
            swiftSettings: sharedSwiftSettings
        ),
        .target(
            name: "AppIntentsFeature",
            dependencies: [
                "AmgiAppCore",
                "AmgiAppShared",
                "AmgiReviewCore",
                .product(name: "AmgiCardWeb", package: "amgi"),
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AnkiClients", package: "amgi"),
                .product(name: "AnkiServices", package: "amgi"),
                // Snippet views (Siri result cards) are styled with the
                // shared theme like every other SwiftUI surface.
                .product(name: "AmgiTheme", package: "AmgiUI"),
                .product(name: "AmgiUI", package: "AmgiUI"),
                .product(name: "Dependencies", package: "swift-dependencies"),
            ],
            swiftSettings: sharedSwiftSettings
        ),
        .testTarget(
            name: "AppIntentsFeatureTests",
            dependencies: [
                "AppIntentsFeature",
                "AmgiAppCore",
                "AmgiAppShared",
                .product(name: "AnkiKit", package: "amgi"),
            ],
            swiftSettings: sharedSwiftSettings
        ),
        .target(
            name: "AssistantFeature",
            dependencies: [
                .product(name: "AnkiBackend", package: "amgi"),
                .product(name: "AnkiProtoBridge", package: "amgi"),
                .product(name: "ManifoldKit", package: "ManifoldKit"),
                .product(name: "AmgiEmbeddings", package: "AmgiEmbeddings"),
                .product(name: "AnkiServices", package: "amgi"),
                "AmgiAppCore",
                "AmgiAppShared",
                "AmgiReviewCore",
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AnkiClients", package: "amgi"),
                .product(name: "AmgiCardWeb", package: "amgi"),
                .product(name: "AmgiTheme", package: "AmgiUI"),
                .product(name: "AmgiUI", package: "AmgiUI"),
                .product(name: "Dependencies", package: "swift-dependencies"),
            ],
            resources: [.process("Resources")],
            swiftSettings: sharedSwiftSettings
        ),
        .testTarget(
            name: "AssistantFeatureTests",
            dependencies: [
                .product(name: "ManifoldKit", package: "ManifoldKit"),
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "AnkiClients", package: "amgi"),
                .product(name: "AnkiBackend", package: "amgi"),
                .product(name: "AnkiProtoBridge", package: "amgi"),
                .product(name: "AnkiServices", package: "amgi"),
                .product(name: "AnkiKit", package: "amgi"),
                "AssistantFeature",
                "AmgiAppCore",
                "AmgiReviewCore",
            ],
            resources: [.copy("Resources/tool-manifest-fixture.json")],
            swiftSettings: sharedSwiftSettings
        ),
        .target(
            name: "AmgiCharts",
            dependencies: [
                "AmgiAppCore",
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AmgiTheme", package: "AmgiUI"),
                .product(name: "AmgiUI", package: "AmgiUI"),
            ],
            swiftSettings: sharedSwiftSettings
        ),
        .target(
            name: "TemplatesFeature",
            dependencies: [
                "AmgiAppCore",
                "AmgiAppShared",
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AnkiClients", package: "amgi"),
                .product(name: "AnkiServices", package: "amgi"),
                .product(name: "AmgiTheme", package: "AmgiUI"),
                .product(name: "AmgiUI", package: "AmgiUI"),
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "Sharing", package: "swift-sharing"),
                .product(name: "SwiftUINavigation", package: "swift-navigation"),
                .product(name: "CasePaths", package: "swift-case-paths"),
            ],
            swiftSettings: sharedSwiftSettings
        ),
        .target(
            name: "StatsFeature",
            dependencies: [
                "AssistantFeature",
                "AmgiAppCore",
                "AmgiAppShared",
                "AmgiCharts",
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AnkiClients", package: "amgi"),
                .product(name: "AmgiTheme", package: "AmgiUI"),
                .product(name: "AmgiUI", package: "AmgiUI"),
                .product(name: "Dependencies", package: "swift-dependencies"),
            ],
            swiftSettings: sharedSwiftSettings
        ),
        .testTarget(
            name: "DecksFeatureTests",
            dependencies: [
                "DecksFeature",
                "AmgiAppCore",
                "AmgiAppShared",
                .product(name: "AmgiUI", package: "AmgiUI"),
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AnkiClients", package: "amgi"),
                .product(name: "Dependencies", package: "swift-dependencies"),
            ],
            swiftSettings: sharedSwiftSettings
        ),
        .testTarget(
            name: "StatsFeatureTests",
            dependencies: [
                "StatsFeature",
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AnkiClients", package: "amgi"),
                .product(name: "Dependencies", package: "swift-dependencies"),
            ],
            swiftSettings: sharedSwiftSettings
        ),
        .target(
            name: "BrowseFeature",
            dependencies: [
                "AssistantFeature",
                // Sheets over the note type field and template editors,
                // from the sidebar's note type tree. Templates is engine-
                // and Cxx-free, so this edge costs nothing measurable.
                "TemplatesFeature",
                .product(name: "AmgiEmbeddings", package: "AmgiEmbeddings"),
                "AmgiReviewCore",
                "AmgiAppCore",
                "AmgiAppShared",
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AnkiBackend", package: "amgi"),
                .product(name: "AnkiClients", package: "amgi"),
                .product(name: "AnkiProtoBridge", package: "amgi"),
                .product(name: "AnkiServices", package: "amgi"),
                .product(name: "AmgiCardWeb", package: "amgi"),
                .product(name: "AmgiTheme", package: "AmgiUI"),
                .product(name: "AmgiUI", package: "AmgiUI"),
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "SwiftUINavigation", package: "swift-navigation"),
                .product(name: "CasePaths", package: "swift-case-paths"),
            ],
            swiftSettings: sharedSwiftSettings
        ),
        .testTarget(
            name: "BrowseFeatureTests",
            dependencies: [
                "BrowseFeature",
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AnkiClients", package: "amgi"),
                .product(name: "AnkiServices", package: "amgi"),
                .product(name: "Dependencies", package: "swift-dependencies"),
            ],
            swiftSettings: sharedSwiftSettings
        ),
        // The review state machine + template render-engine overrides, shared
        // by the iOS review screen and AmgiWatchApp. Exists ONLY because both
        // need it: before 2026-08-15 project.yml cherry-picked these files
        // into the watch target by path, compiling them twice into two
        // distinct types. Same role AmgiCharts plays for the stats views.
        //
        // Must stay watchOS-clean — no AmgiAppShared (UIKit/WidgetKit
        // unguarded), no UI. Guard any UIKit use with #if canImport(UIKit).
        .target(
            name: "AmgiReviewCore",
            dependencies: [
                "AmgiAppCore",
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AnkiClients", package: "amgi"),
                .product(name: "AnkiServices", package: "amgi"),
                .product(name: "AmgiCardWeb", package: "amgi"),
                .product(name: "Dependencies", package: "swift-dependencies"),
            ],
            swiftSettings: sharedSwiftSettings
        ),
        // Deck list, deck detail, deck config + the FSRS simulator, and the
        // profile picker. Depends on ReviewFeature only to present ReviewView
        // off a deck row.
        //
        // No .interoperabilityMode(.Cxx). This target used to need it purely
        // transitively — DecksFeature -> ReviewFeature -> ReaderFeature ->
        // AmgiReaderDictionary put the CHoshiDicts modulemap in its Clang
        // scan. That edge was inverted on 2026-08-15 (the app injects the
        // lookup popup via EnvironmentValues.lookupPopup), so the Cxx chain is
        // ReaderFeature and the app target only. Importing any Cxx-mode module
        // under this target brings the setting — and the loss of compilation
        // caching — straight back.
        .target(
            name: "DecksFeature",
            dependencies: [
                "AssistantFeature",
                "AmgiAppCore",
                "AmgiAppShared",
                "BrowseFeature",
                "ReviewFeature",
                "StatsFeature",
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AnkiBackend", package: "amgi"),
                .product(name: "AnkiProtoBridge", package: "amgi"),
                .product(name: "AnkiClients", package: "amgi"),
                .product(name: "AmgiTheme", package: "AmgiUI"),
                .product(name: "AmgiUI", package: "AmgiUI"),
                .product(name: "AmgiIcons", package: "AmgiIcons"),
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "Sharing", package: "swift-sharing"),
                .product(name: "SwiftUINavigation", package: "swift-navigation"),
                .product(name: "CasePaths", package: "swift-case-paths"),
            ],
            swiftSettings: sharedSwiftSettings
        ),
        // The review screen: WebKit card host, flip chrome, rating bar,
        // native renderer, render-mode UI. The session state machine itself is
        // AmgiReviewCore, which the watch also links — keep engine logic there
        // and presentation here.
        //
        // Depends on BrowseFeature/TemplatesFeature for note editing and
        // template editing off the card.
        //
        // It deliberately does NOT depend on ReaderFeature. It used to, for
        // LookupPopupView (the dictionary popup is shared with the reader),
        // and that single edge forced .interoperabilityMode(.Cxx) here and on
        // DecksFeature behind it — Cxx interop is transitive, so importing a
        // Cxx-mode module drags the CHoshiDicts modulemap into the Clang
        // dependency scan, and any target in that chain drops out of explicit
        // modules and compilation caching (rdar://122829880).
        //
        // Inverted on 2026-08-15: the app root supplies the popup through
        // EnvironmentValues.lookupPopup (AmgiAppShared), so ReviewView renders
        // it without knowing what it is. Do not re-add the import.
        .target(
            name: "ReviewFeature",
            dependencies: [
                "AssistantFeature",
                "AmgiAppCore",
                "AmgiAppShared",
                "AmgiReviewCore",
                "BrowseFeature",
                "SyncFeature",
                "TemplatesFeature",
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AnkiClients", package: "amgi"),
                .product(name: "AmgiCardWeb", package: "amgi"),
                .product(name: "AmgiTheme", package: "AmgiUI"),
                .product(name: "AmgiUI", package: "AmgiUI"),
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "Sharing", package: "swift-sharing"),
                .product(name: "SwiftUINavigation", package: "swift-navigation"),
                .product(name: "CasePaths", package: "swift-case-paths"),
                .product(
                    name: "RiveRuntime",
                    package: "rive-ios",
                    condition: .when(platforms: [.iOS, .macOS])
                ),
            ],
            resources: [.process("Resources")],
            swiftSettings: sharedSwiftSettings
        ),
        .testTarget(
            name: "ReviewFeatureTests",
            dependencies: ["ReviewFeature"],
            swiftSettings: sharedSwiftSettings
        ),
        // The EPUB reader, its dictionary lookup UI, and the study landing
        // screen. The only target that touches AmgiReaderDictionary, which is
        // built in Cxx-interop mode for the hoshidicts bridge — hence the
        // .interoperabilityMode below. SPM passes that to the dependency
        // scanner natively, so unlike the Xcode app target this needs no
        // OTHER_SWIFT_FLAGS duplication (see AmgiApp/project.yml).
        //
        // Keeping the Cxx chain contained here is the point: any target in it
        // loses explicit modules and therefore compilation caching
        // (rdar://122829880), so it must not spread back into the app.
        //
        // Unrelated to Cxx, but bites here first: as of 2026-09-26 (Swift 6.4,
        // SPM) adding a *new* source file that imports `AnkiClients` fails this
        // target's Clang dependency scan outright — "unable to resolve module
        // dependency: 'AnkiClients'" — and the driver then swallows every real
        // diagnostic behind that line, so an unrelated typo in an unrelated file
        // reports as this. It reproduces from a clean `.build`, on `xcodebuild`,
        // and in other targets, so it is not a property of this one. Until it is
        // fixed, `Reader/PDF/PDFCardBuilder.swift` is the only file in this
        // target that may import `AnkiClients`; that file documents why.
        .target(
            name: "ReaderFeature",
            dependencies: [
                "AssistantFeature",
                "AmgiAppCore",
                "AmgiAppShared",
                "AmgiReviewCore",
                "BrowseFeature",
                .product(name: "AmgiReader", package: "AmgiReader"),
                .product(name: "AmgiReaderDictionary", package: "AmgiReader"),
                .product(name: "AmgiReaderPDF", package: "AmgiReader"),
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AnkiClients", package: "amgi"),
                // Card capture writes notes through `NotesService` directly,
                // the sanctioned second tier, and hops off the main actor
                // with `backendOffload` like BrowseFeature's AddNoteModel.
                // AnkiClients already links both, so no new linkage.
                .product(name: "AnkiServices", package: "amgi"),
                .product(name: "AnkiBackend", package: "amgi"),
                .product(name: "AmgiTheme", package: "AmgiUI"),
                .product(name: "AmgiUI", package: "AmgiUI"),
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "Sharing", package: "swift-sharing"),
            ],
            swiftSettings: sharedSwiftSettings + [.interoperabilityMode(.Cxx)]
        ),
        // Reader security + library-health tests. Must stay in the Cxx chain
        // with ReaderFeature (see the note on that target): dropping
        // interoperabilityMode here reintroduces the dependency-scanner
        // failure the chain is structured to avoid.
        .testTarget(
            name: "ReaderFeatureTests",
            dependencies: ["ReaderFeature"],
            path: "Tests/ReaderFeatureTests",
            swiftSettings: sharedSwiftSettings + [.interoperabilityMode(.Cxx)]
        ),
        .target(
            name: "SyncFeature",
            dependencies: [
                "AmgiAppCore",
                "AmgiAppShared",
                "AmgiReviewCore",
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AnkiClients", package: "amgi"),
                .product(name: "AnkiSync", package: "amgi"),
                .product(name: "AmgiTheme", package: "AmgiUI"),
                .product(name: "AmgiUI", package: "AmgiUI"),
                .product(name: "AmgiEmbeddings", package: "AmgiEmbeddings"),
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "Sharing", package: "swift-sharing"),
            ],
            swiftSettings: sharedSwiftSettings
        ),
        .testTarget(
            name: "SyncFeatureTests",
            dependencies: [
                "SyncFeature",
                "AmgiAppCore",
                "AmgiReviewCore",
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AnkiClients", package: "amgi"),
                .product(name: "AnkiSync", package: "amgi"),
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "Sharing", package: "swift-sharing"),
            ],
            swiftSettings: sharedSwiftSettings
        ),
        // The iOS widget extension's entire body: the Widget, its AppIntent
        // configuration, the timeline provider, and the three family views.
        // Only @main AmgiWidgetBundle stays behind in the AmgiWidget target.
        //
        // Same hard rule as AmgiAppCore, for a sharper reason: the widget is a
        // separate process that reads the app group via WidgetSnapshotStore.
        // It must NEVER gain AnkiClients — it has no business being able to
        // reach the Rust engine at all.
        //
        // AnkiKit is deliberately absent: no widget source imports it. The
        // AmgiWidget target used to list it, which was vestigial.
        .target(
            name: "WidgetFeature",
            dependencies: [
                "AmgiAppCore",
                .product(name: "AmgiTheme", package: "AmgiUI"),
            ],
            swiftSettings: sharedSwiftSettings
        ),
        // The settings aggregator: the Settings root plus every screen it
        // pushes to (appearance, accounts, sync, review, card rendering,
        // reader, code editor, template overrides, maintenance, empty cards,
        // media check, backups, about) and the shared row/control chrome.
        //
        // It is the app's fan-in point, so it depends on nearly every other
        // feature — that is inherent to what a settings screen is, not a
        // layering smell. Public surface is SettingsView alone.
        //
        // Two consequences of that fan-in, both deliberate:
        //   - It imports ReaderFeature (ReaderSettingsView, dictionary
        //     settings), so it joins the Cxx chain and needs
        //     .interoperabilityMode(.Cxx) — and loses compilation caching
        //     with it (rdar://122829880). Unavoidable while the reader's own
        //     settings screens live in ReaderFeature.
        //   - It imports AnkiBackend directly, for MaintenanceModel's
        //     closeCollection() in "Reset Everything". No other *Feature does;
        //     AnkiClients already links it, so this costs no new linkage.
        //
        // switchProfile(to:) stays in AmgiAppApp.swift (it closes/reopens the
        // collection, cancels sync, flips the keychain anchor), so
        // SettingsView takes it as onSwitchProfile — same shape as
        // DeckListView.
        .target(
            name: "SettingsFeature",
            dependencies: [
                "AmgiAppCore",
                "AmgiReviewCore",
                "AssistantFeature",
                "BrowseFeature",
                "ReaderFeature",
                "ReviewFeature",
                "SyncFeature",
                "TemplatesFeature",
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AnkiBackend", package: "amgi"),
                .product(name: "AnkiClients", package: "amgi"),
                .product(name: "AnkiServices", package: "amgi"),
                .product(name: "AnkiSync", package: "amgi"),
                .product(name: "AmgiCardWeb", package: "amgi"),
                .product(name: "AmgiTheme", package: "AmgiUI"),
                .product(name: "AmgiUI", package: "AmgiUI"),
                .product(name: "AmgiIcons", package: "AmgiIcons"),
                .product(name: "AmgiEmbeddings", package: "AmgiEmbeddings"),
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "Sharing", package: "swift-sharing"),
                .product(name: "SwiftNavigation", package: "swift-navigation"),
                .product(name: "SwiftUINavigation", package: "swift-navigation"),
                .product(name: "CasePaths", package: "swift-case-paths"),
            ],
            swiftSettings: sharedSwiftSettings + [.interoperabilityMode(.Cxx)]
        ),
        // The in-app MCP server (macOS only — every file is `#if os(macOS)`).
        // Deliberately NOT in the Cxx chain (no ReaderFeature import), so it
        // keeps compilation caching; it is linked by the Mac app target only
        // (destinationFilters in AmgiApp/project.yml), never by iOS/watch.
        // The app target starts it via MCPAgentServerBootstrap.start().
        .target(
            name: "MCPFeature",
            dependencies: [
                "AmgiAppCore",
                .product(name: "AnkiClients", package: "amgi"),
                "AmgiAppShared",
                "AmgiReviewCore",
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AnkiServices", package: "amgi"),
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "Logging", package: "swift-log"),
            ],
            swiftSettings: sharedSwiftSettings
        ),
        .testTarget(
            name: "MCPFeatureTests",
            dependencies: [
                "MCPFeature",
                "AmgiAppCore",
                "AmgiAppShared",
                "AmgiReviewCore",
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AnkiServices", package: "amgi"),
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "MCP", package: "swift-sdk"),
            ],
            resources: [.copy("Resources/tool-manifest-fixture.json")],
            swiftSettings: sharedSwiftSettings
        ),
        // Everything the watchOS app renders: its content root, deck list,
        // deck detail, review, stats and login screens. Only @main WatchApp
        // stays in the AmgiWatchApp target, holding the backend/collection
        // bootstrap — same split as WidgetFeature.
        //
        // watchOS-only in practice, so it must stay watchOS-clean: no
        // AmgiAppShared (it imports UIKit/WidgetKit unguarded), no
        // iOS-only API. Public surface is WatchContentView + WatchLoginView.
        .target(
            name: "WatchFeature",
            dependencies: [
                "AmgiAppCore",
                "AmgiCharts",
                "AmgiReviewCore",
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AnkiBackend", package: "amgi"),
                .product(name: "AnkiClients", package: "amgi"),
                .product(name: "AnkiSync", package: "amgi"),
                .product(name: "AmgiCardWeb", package: "amgi"),
                .product(name: "AmgiTheme", package: "AmgiUI"),
                .product(name: "Dependencies", package: "swift-dependencies"),
            ],
            swiftSettings: sharedSwiftSettings
        ),
        // The app's composition root: view composition (RootView, MainTabView,
        // StartupErrorView) and dependency bootstrap (AmgiRoot.bootstrap,
        // openCollection, switchProfile). The AmgiApp target holds only @main —
        // same split as WidgetFeature/WatchFeature, and what lets every other
        // feature module drop from public to package.
        //
        // In the Cxx chain, via ReaderFeature: without
        // .interoperabilityMode(.Cxx) the build fails with "module
        // 'CHoshiDicts' requires feature 'cplusplus'". AmgiReader is here for
        // the \.dictionaryConfigStore dependency key and AnkiClients for
        // AnkiBackedDictionaryConfigStore, both used by the bootstrap.
        .target(
            name: "RootFeature",
            dependencies: [
                .product(name: "AmgiEmbeddings", package: "AmgiEmbeddings"),
                "AmgiAppCore",
                "AmgiAppShared",
                "AppIntentsFeature",
                "AssistantFeature",
                "AmgiReviewCore",
                "BrowseFeature",
                "DecksFeature",
                "ReaderFeature",
                "ReviewFeature",
                "SettingsFeature",
                "StatsFeature",
                "SyncFeature",
                .product(name: "AnkiKit", package: "amgi"),
                .product(name: "AnkiBackend", package: "amgi"),
                .product(name: "AnkiClients", package: "amgi"),
                .product(name: "AnkiServices", package: "amgi"),
                .product(name: "AnkiSync", package: "amgi"),
                .product(name: "AmgiReader", package: "AmgiReader"),
                .product(name: "AmgiTheme", package: "AmgiUI"),
                .product(name: "AmgiUI", package: "AmgiUI"),
                .product(name: "AmgiIcons", package: "AmgiIcons"),
                .product(name: "Dependencies", package: "swift-dependencies"),
                .product(name: "Sharing", package: "swift-sharing"),
            ],
            swiftSettings: sharedSwiftSettings + [.interoperabilityMode(.Cxx)]
        ),
    ],
    swiftLanguageModes: [.v6]
)
