// ijuka-mcp — the stdio helper bundled inside Ijuka.app at
// Contents/MacOS/ijuka-mcp.
//
// It holds no engine and no tool code, and it never opens the collection.
// One exception, at the frame level: `add_media_file` names a path on the
// client's machine, which the sandboxed app cannot open. The helper runs
// with the client's own file access, so it reads that file and sends the
// bytes as `add_media_data` instead (see `MediaPathInliner`).
// Its only job is to forward MCP frames between the client's stdio and the
// app's Unix socket (mcp.sock in the app-group container), launching the app
// in the background first if the socket does not answer. The app is the
// single owner of the collection and serves the tools; the app checks on
// every connection that the peer is this helper (same uid, our own signed
// binary).
//
// stdout carries ONLY protocol frames; all diagnostics go to stderr.

import AppKit
import Darwin
import Foundation

let socketFileName = "mcp.sock"
let appGroupIdentifier = "group.com.bagumamartin.ijuka"
let backgroundLaunchArgument = "--mcp-background"
let launchWaitSeconds: TimeInterval = 20
let version = "1.6.0"

func stderr(_ message: String) {
    FileHandle.standardError.write(Data(("ijuka-mcp: \(message)\n").utf8))
}

/// Directory holding mcp.sock: the app-group container's AnkiCollection root,
/// or AMGI_COLLECTION_ROOT when set (tests).
func socketDirectory() -> URL {
    if let override = ProcessInfo.processInfo.environment["AMGI_COLLECTION_ROOT"], !override.isEmpty {
        return URL(fileURLWithPath: override, isDirectory: true)
    }
    if let container = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: appGroupIdentifier
    ) {
        return container.appendingPathComponent("AnkiCollection", isDirectory: true)
    }
    return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        .appendingPathComponent("Library/Group Containers/\(appGroupIdentifier)/AnkiCollection", isDirectory: true)
}

/// Connects to the app's socket. Binds the address as a RELATIVE path after
/// chdir, the same trick the app uses on bind: sun_path holds 104 bytes and
/// the group-container path plus a long account name can exceed it.
func connectSocket() -> Int32? {
    let directory = socketDirectory().path
    let previous = FileManager.default.currentDirectoryPath
    FileManager.default.changeCurrentDirectoryPath(directory)
    defer { FileManager.default.changeCurrentDirectoryPath(previous) }

    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let nameBytes = Array(socketFileName.utf8) + [0]
    withUnsafeMutableBytes(of: &addr.sun_path) { dest in
        dest.baseAddress!.copyMemory(from: nameBytes, byteCount: nameBytes.count)
    }
    let result = withUnsafePointer(to: &addr) { ptr -> Int32 in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
            connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard result == 0 else {
        close(fd)
        return nil
    }
    return fd
}

/// The app bundle this helper is embedded in:
/// <Ijuka.app>/Contents/MacOS/ijuka-mcp → <Ijuka.app>.
func appBundleURL() -> URL {
    guard let executable = Bundle.main.executableURL else {
        return URL(fileURLWithPath: CommandLine.arguments[0])
    }
    return executable
        .deletingLastPathComponent()  // MacOS
        .deletingLastPathComponent()  // Contents
        .deletingLastPathComponent()  // Ijuka.app
}

/// Starts Ijuka with no window and no Dock icon; the app serves MCP and
/// quits on its own after 10 idle minutes.
func launchAppInBackground() -> Bool {
    let app = appBundleURL()
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    configuration.addsToRecentItems = false
    configuration.arguments = [backgroundLaunchArgument]
    do {
        try NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        return true
    } catch {
        stderr("could not launch \(app.path): \(error)")
        return false
    }
}

func writeAll(_ fd: Int32, _ buffer: [UInt8]) -> Bool {
    var offset = 0
    return buffer.withUnsafeBytes { raw -> Bool in
        guard let base = raw.baseAddress else { return false }
        while offset < raw.count {
            let written = write(fd, base + offset, raw.count - offset)
            if written > 0 {
                offset += written
            } else if written < 0 && errno == EINTR {
                continue
            } else {
                return false
            }
        }
        return true
    }
}

// MARK: - Arguments

let arguments = CommandLine.arguments
if arguments.contains("--version") {
    print("ijuka-mcp \(version)")
    exit(0)
}
if arguments.contains("--help") || arguments.contains("-h") {
    print("""
    ijuka-mcp \(version) — MCP stdio helper for Ijuka (macOS)

    Forwards MCP frames between stdio and Ijuka.app's Unix socket, starting
    the app in the background when it is not running. Never opens the
    collection itself.

    Environment:
      AMGI_COLLECTION_ROOT  override the collection root (tests)
    """)
    exit(0)
}

// MARK: - Connect (launching the app if needed)

signal(SIGPIPE, SIG_IGN)

/// Whether an instance of the app this helper is embedded in still exists —
/// running, starting, or in the middle of quitting. `kill(pid, 0)` backs up
/// the LaunchServices answer, which a run-loop-less process can see late.
func appIsRunning() -> Bool {
    guard let identifier = Bundle(url: appBundleURL())?.bundleIdentifier else { return false }
    return NSRunningApplication.runningApplications(withBundleIdentifier: identifier).contains { app in
        !app.isTerminated && kill(app.processIdentifier, 0) == 0
    }
}

/// Connects to the socket. When nothing answers and no instance of the app
/// exists, launches it in the background. An instance that exists but does
/// not answer is starting up or quitting: wait for it to come up or to be
/// gone (then launch), never launch over it — LaunchServices answers that
/// with "Ijuka is no longer running". Returns nil after `launchWaitSeconds`.
func connectOrLaunch() -> Int32? {
    if let fd = connectSocket() { return fd }
    let deadline = Date().addingTimeInterval(launchWaitSeconds)
    var launched = false
    while Date() < deadline {
        if !launched, !appIsRunning() {
            guard launchAppInBackground() else { return nil }
            launched = true
        }
        Thread.sleep(forTimeInterval: 0.1)
        if let fd = connectSocket() { return fd }
    }
    return nil
}

guard let firstFD = connectOrLaunch() else {
    stderr("Ijuka did not answer on \(socketDirectory().path)/\(socketFileName) within \(Int(launchWaitSeconds))s.")
    exit(1)
}

// MARK: - Session (survives an app relaunch)

/// The client initializes once per helper process. When the app goes away
/// (the user quits it, an update, an idle quit) the helper does NOT bring it
/// back on its own — quitting must stay quit. The next frame the client sends
/// reconnects (launching the app in the background if it is gone), replays
/// the client's `initialize` + `notifications/initialized` under its own id,
/// and drops that reply, so the client keeps one live session. A request
/// that was in flight when the app went away gets no answer.
enum Session {
    static let replayID = "ijuka-mcp-replay"
    static let lock = NSLock()
    static let reconnected = NSCondition()
    // Guarded by `lock`. `socketFD` is -1 while disconnected.
    nonisolated(unsafe) static var socketFD: Int32 = -1
    nonisolated(unsafe) static var generation = 0
    nonisolated(unsafe) static var initializeFrame: [UInt8]?
    nonisolated(unsafe) static var initializedFrame: [UInt8]?

    static func current() -> (fd: Int32, generation: Int) {
        lock.lock(); defer { lock.unlock() }
        return (socketFD, generation)
    }

    static func remember(_ line: [UInt8]) {
        let method = frameInfo(line).method
        lock.lock(); defer { lock.unlock() }
        if method == "initialize" { initializeFrame = line }
        if method == "notifications/initialized" { initializedFrame = line }
    }

    /// JSON-RPC `method` and `id` of one frame, when it parses.
    static func frameInfo(_ line: [UInt8]) -> (method: String?, id: String?) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else {
            return (nil, nil)
        }
        return (object["method"] as? String, object["id"] as? String)
    }

    static func withReplayID(_ line: [UInt8]) -> [UInt8]? {
        guard var object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else {
            return nil
        }
        object["id"] = replayID
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return Array(data) + [0x0A]
    }

    /// Forgets the socket of `generation` (EOF or a failed write). Keyed by
    /// generation, not fd: a new socket can reuse the old descriptor number.
    static func disconnect(generation stale: Int) {
        lock.lock(); defer { lock.unlock() }
        guard generation == stale, socketFD >= 0 else { return }
        close(socketFD)
        socketFD = -1
    }

    /// The socket reader blocks here after EOF until a frame from the
    /// client has reconnected.
    static func waitForSocket(after stale: Int) -> (fd: Int32, generation: Int) {
        reconnected.lock(); defer { reconnected.unlock() }
        while true {
            let now = current()
            if now.generation != stale, now.fd >= 0 { return now }
            reconnected.wait()
        }
    }

    /// Connects (or launches) and replays the handshake. Called only from
    /// the stdin thread, so reconnects never race each other.
    static func reconnect() -> (fd: Int32, generation: Int)? {
        guard let fd = connectOrLaunch() else { return nil }
        lock.lock()
        let initialize = initializeFrame
        let initialized = initializedFrame
        lock.unlock()
        if let initialize, let replay = withReplayID(initialize) {
            _ = writeAll(fd, replay)
            if let initialized { _ = writeAll(fd, initialized) }
        }
        reconnected.lock()
        lock.lock()
        socketFD = fd
        generation += 1
        let now = (fd, generation)
        lock.unlock()
        reconnected.broadcast()
        reconnected.unlock()
        stderr("reconnected to Ijuka")
        return now
    }

    /// Writes one client frame, reconnecting first when the app went away.
    static func send(_ line: [UInt8]) {
        for _ in 0..<2 {
            var target = current()
            if target.fd < 0 {
                guard let fresh = reconnect() else {
                    stderr("Ijuka did not answer within \(Int(launchWaitSeconds))s; dropping a request.")
                    return
                }
                target = fresh
            }
            if writeAll(target.fd, line) { return }
            disconnect(generation: target.generation)
        }
        stderr("could not reach Ijuka; dropping a request.")
    }
}
Session.socketFD = firstFD

/// Turns an `add_media_file` call into `add_media_data`, reading the file
/// here: the agent names a file in its own Downloads or temp folder, which
/// the sandboxed app is not allowed to read. Any frame it can't rewrite
/// (not that tool, unreadable, too large) passes through unchanged and the
/// app answers it as before.
enum MediaPathInliner {
    static let maxBytes = 20 * 1024 * 1024

    static func rewrite(_ line: [UInt8]) -> [UInt8] {
        guard line.count < 64 * 1024,
              var object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
              object["method"] as? String == "tools/call",
              var params = object["params"] as? [String: Any],
              params["name"] as? String == "add_media_file",
              let arguments = params["arguments"] as? [String: Any],
              let rawPath = arguments["file_path"] as? String
        else { return line }
        let url = URL(fileURLWithPath: (rawPath as NSString).expandingTildeInPath)
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              size.isRegularFile == true, let bytes = size.fileSize, bytes > 0, bytes <= maxBytes,
              let data = try? Data(contentsOf: url)
        else { return line }
        let desired = (arguments["desired_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        params["name"] = "add_media_data"
        params["arguments"] = [
            "filename": desired ?? url.lastPathComponent,
            "data_base64": data.base64EncodedString(),
        ]
        object["params"] = params
        guard let rewritten = try? JSONSerialization.data(withJSONObject: object) else { return line }
        return Array(rewritten) + [0x0A]
    }
}

/// Splits a byte stream into newline-terminated frames.
struct LineBuffer {
    private var pending: [UInt8] = []
    mutating func append(_ bytes: ArraySlice<UInt8>) -> [[UInt8]] {
        pending.append(contentsOf: bytes)
        var lines: [[UInt8]] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            lines.append(Array(pending[...newline]))
            pending.removeSubrange(...newline)
        }
        return lines
    }
}

// MARK: - Forward

// socket → stdout, dropping the reply to a replayed initialize. EOF means the
// app quit or closed the connection: wait for the client's next frame to
// reconnect rather than end the session — or relaunch the app unasked.
Thread.detachNewThread {
    var buffer = [UInt8](repeating: 0, count: 65_536)
    var lines = LineBuffer()
    var (fd, generation) = Session.current()
    while true {
        let n = buffer.withUnsafeMutableBytes { raw -> Int in
            read(fd, raw.baseAddress, raw.count)
        }
        if n <= 0 {
            if n < 0, errno == EINTR { continue }
            lines = LineBuffer()
            Session.disconnect(generation: generation)
            (fd, generation) = Session.waitForSocket(after: generation)
            continue
        }
        for line in lines.append(buffer[0..<n]) {
            if Session.frameInfo(line).id == Session.replayID { continue }
            guard writeAll(STDOUT_FILENO, line) else { exit(0) }
        }
    }
}

// stdin → socket. EOF (the client closed stdin) ends the helper.
Thread.detachNewThread {
    var buffer = [UInt8](repeating: 0, count: 65_536)
    var lines = LineBuffer()
    while true {
        let n = buffer.withUnsafeMutableBytes { raw -> Int in
            read(STDIN_FILENO, raw.baseAddress, raw.count)
        }
        if n <= 0 { exit(0) }
        for line in lines.append(buffer[0..<n]) {
            Session.remember(line)
            Session.send(MediaPathInliner.rewrite(line))
        }
    }
}

DispatchSemaphore(value: 0).wait()
