#if os(macOS)
import AmgiAppCore
import AmgiAppShared
import AnkiKit
import AppKit
import Darwin
import Foundation
import MCP

/// Entry point called from the app target on macOS, after the dependency
/// bootstrap: starts the in-app MCP server on the app-group Unix socket.
public enum MCPAgentServerBootstrap {
    @MainActor
    public static func start() {
        MCPAgentServer.shared.start()
    }

    /// A normal user launch (Finder/Dock/`open`) while a background instance
    /// is running promotes it: regular activation policy, window shown.
    /// Returns true when it promoted, so the caller skips the default reopen,
    /// which would open a second window next to the one shown here.
    @MainActor
    public static func promoteToForegroundIfBackground() -> Bool {
        MCPAgentServer.shared.promoteToForegroundIfBackground()
    }
}

/// The app's MCP server: JSON-RPC (protocol 2025-11-25, via the swift-sdk)
/// on `mcp.sock` in the app-group container. Every connection is peer-checked
/// (same uid + our own signed `ijuka-mcp` helper) before it is served.
/// `tools/list` is the core manifest filtered by the configured tier;
/// `tools/call` runs through the shared plan/commit runner. The server
/// follows the app's active profile (the runner uses the live backend).
@MainActor
final class MCPAgentServer {
    static let shared = MCPAgentServer()

    private let runner = AgentToolRunner()
    private var manifest: AgentToolManifest?
    private var connections: [Connection] = []
    private var lastActivity = Date()
    private var lastProfileID: String?
    private var fileWatcher: DispatchSourceFileSystemObject?
    private var notificationObservers: [NSObjectProtocol] = []
    private var idleTimer: Timer?
    /// Set once a background launch has become a normal app; later reopens
    /// (Dock clicks) take the default path again.
    private var promoted = false

    private struct Connection {
        let fd: Int32
        let server: MCP.Server
    }

    // MARK: Paths & settings

    nonisolated static let socketFileName = "mcp.sock"
    nonisolated static var socketDirectory: URL { CollectionLayout.rootDirectory() }
    nonisolated static var socketPath: String {
        socketDirectory.appendingPathComponent(socketFileName).path
    }
    nonisolated static var settingsPath: String {
        CollectionLayout.rootDirectory().appendingPathComponent("mcp.json").path
    }

    /// Settings read the same way the old bridge read them: `mcp.json` next to
    /// the profiles, strict — a malformed file fails closed (nil), a missing
    /// file means defaults.
    nonisolated static func loadSettings(at path: String = settingsPath) -> MCPSettings? {
        if let settings = try? MCPSettings.loadStrict(from: path) { return settings }
        return FileManager.default.fileExists(atPath: path) ? nil : .default
    }

    private nonisolated static var serverVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    // MARK: Lifecycle

    func start() {
        noteActivity()
        startIdleQuitIfBackground()
        observeSettingsAndProfileChanges()
        Thread.detachNewThread {
            Self.runAcceptLoop { client in
                Task { @MainActor in
                    await MCPAgentServer.shared.serve(client: client)
                }
            }
        }
    }

    /// Blocking accept loop on a dedicated thread. Bind uses a relative path
    /// after chdir: sun_path holds 104 bytes and the group-container path
    /// plus a long account name can exceed it.
    private nonisolated static func runAcceptLoop(onClient: @Sendable (Int32) -> Void) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        let directory = socketDirectory.path
        let previous = FileManager.default.currentDirectoryPath
        FileManager.default.changeCurrentDirectoryPath(directory)
        try? FileManager.default.removeItem(atPath: socketPath)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let nameBytes = Array(socketFileName.utf8) + [0]
        withUnsafeMutableBytes(of: &addr.sun_path) { dest in
            dest.baseAddress!.copyMemory(from: nameBytes, byteCount: nameBytes.count)
        }
        let bound = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        FileManager.default.changeCurrentDirectoryPath(previous)
        guard bound == 0, listen(fd, 16) == 0 else {
            close(fd)
            return
        }
        _ = chmod(socketPath, S_IRUSR | S_IWUSR)
        while true {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { continue }
            guard MCPPeerCheck.checkPeer(fd: client) else {
                close(client)
                continue
            }
            onClient(client)
        }
    }

    private func serve(client: Int32) async {
        noteActivity()
        let transport = MCPSocketTransport(fd: client)
        let server = await Self.makeServer(
            toolsList: { await self.toolsList() },
            callTool: { await self.callTool($0) }
        )
        connections.append(Connection(fd: client, server: server))
        try? await server.start(transport: transport)
        await server.waitUntilCompleted()
        connections.removeAll { $0.fd == client }
        close(client)
        // The idle countdown starts when the last client leaves.
        noteActivity()
    }

    /// Builds one connection's MCP server (protocol 2025-11-25 via the SDK)
    /// with the tools handlers wired to the given closures. Factored out so
    /// the tests can drive the same server over an in-memory transport.
    nonisolated static func makeServer(
        toolsList: @escaping @Sendable () async -> [MCP.Tool],
        callTool: @escaping @Sendable (MCP.CallTool.Parameters) async -> MCP.CallTool.Result
    ) async -> MCP.Server {
        let server = MCP.Server(
            name: "ijuka",
            version: serverVersion,
            instructions: "Ijuka flashcards and active retrieval. Call the `ijuka` tool first for orientation.",
            capabilities: .init(tools: .init(listChanged: true)),
            // Not `.strict`: the SDK handles each request in its own task, so
            // a client that sends tools/list right behind initialize can race
            // the initialize handler, and strict mode then drops the request
            // with no response at all (the error is swallowed by `try?`).
            configuration: .default
        )
        await server.withMethodHandler(MCP.ListTools.self) { _ in
            MCP.ListTools.Result(tools: await toolsList())
        }
        await server.withMethodHandler(MCP.CallTool.self) { params in
            await callTool(params)
        }
        return server
    }

    // MARK: Handlers

    private func currentManifest() async -> AgentToolManifest? {
        if let manifest { return manifest }
        guard let fetched = try? await runner.listManifest() else { return nil }
        manifest = fetched
        return fetched
    }

    private func toolsList() async -> [MCP.Tool] {
        guard let settings = Self.loadSettings(), settings.enabled,
              let manifest = await currentManifest()
        else { return [] }
        let tier = MCPToolSurface.agentTier(from: settings.tier)
        return MCPToolSurface.listTools(manifest: manifest, tier: tier)
    }

    private func callTool(_ params: MCP.CallTool.Parameters) async -> MCP.CallTool.Result {
        noteActivity()
        guard let settings = Self.loadSettings(), settings.enabled else {
            return MCPToolSurface.errorResult(AgentToolError.denied(
                reason: "The agent server is switched off in Ijuka settings."
            ))
        }
        let tier = MCPToolSurface.agentTier(from: settings.tier)
        guard let manifest = await currentManifest() else {
            return MCPToolSurface.errorResult(AgentToolError.unavailable)
        }
        let arguments = MCPToolSurface.toolJSON(from: params.arguments)
        do {
            return try await MCPToolSurface.callTool(
                name: params.name,
                arguments: arguments,
                manifest: manifest,
                tier: tier,
                run: { entry, args in
                    // MCP writes plan+commit directly — no review sheet —
                    // under the runner's review-session guard.
                    try await self.runner.run(entry: entry, args: args, tier: tier) { _, _ in true }
                },
                deviceTool: { entry in try await MCPDeviceTools.response(for: entry) }
            )
        } catch {
            return MCPToolSurface.errorResult(error)
        }
    }

    // MARK: list_changed

    private func observeSettingsAndProfileChanges() {
        notificationObservers.append(NotificationCenter.default.addObserver(
            forName: .amgiMCPSettingsChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { await self?.broadcastListChanged() }
        })
        // Hand edits to mcp.json (the settings pane writes atomically, which
        // replaces the inode — the in-process notification above is the
        // reliable path; this watcher covers external edits until then).
        watchSettingsFile()
        lastProfileID = UserDefaults.standard.string(forKey: "amgi.selectedUser") ?? "default"
        notificationObservers.append(NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { await self?.profileMayHaveChanged() }
        })
    }

    private func watchSettingsFile() {
        let fd = open(Self.settingsPath, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main
        )
        source.setEventHandler { [weak self] in
            Task { await self?.broadcastListChanged() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        fileWatcher = source
    }

    private func profileMayHaveChanged() async {
        let current = UserDefaults.standard.string(forKey: "amgi.selectedUser") ?? "default"
        let previous = lastProfileID
        lastProfileID = current
        if current != previous {
            await broadcastListChanged()
        }
    }

    private func broadcastListChanged() async {
        for conn in connections {
            try? await conn.server.notify(MCP.Message<MCP.ToolListChangedNotification>(
                method: MCP.ToolListChangedNotification.name,
                params: MCP.Empty()
            ))
        }
    }

    // MARK: Background launch & idle quit

    private func noteActivity() {
        lastActivity = Date()
    }

    /// Pure half of the idle-quit rule: a background-launched app quits after
    /// `timeout` seconds without an MCP call, but never while a client is
    /// still connected. Quitting under a connected client drops its session
    /// and empties the collection's in-memory undo history.
    nonisolated static func shouldQuit(
        lastActivity: Date,
        openConnections: Int = 0,
        now: Date = Date(),
        timeout: TimeInterval = 10 * 60
    ) -> Bool {
        openConnections == 0 && now.timeIntervalSince(lastActivity) >= timeout
    }

    private func startIdleQuitIfBackground() {
        guard AppLaunchMode.isMCPBackgroundLaunch else { return }
        idleTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { await self?.checkIdleQuit() }
        }
    }

    private func checkIdleQuit() async {
        if Self.shouldQuit(lastActivity: lastActivity, openConnections: connections.count) {
            NSApp.terminate(nil)
        }
    }

    func promoteToForegroundIfBackground() -> Bool {
        guard AppLaunchMode.isMCPBackgroundLaunch, !promoted else { return false }
        promoted = true
        idleTimer?.invalidate()
        idleTimer = nil
        NSApp.setActivationPolicy(.regular)
        // Only the app's titled windows: the launch hid them, and showing
        // every NSApp window would also surface SwiftUI's internal ones.
        for window in NSApp.windows where window.styleMask.contains(.titled) && !(window is NSPanel) {
            window.setIsVisible(true)
            window.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        return true
    }
}
#endif
