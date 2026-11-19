// ijuka-mcp — the stdio helper bundled inside Ijuka.app at
// Contents/MacOS/ijuka-mcp.
//
// It holds no engine and no tool code, and it never opens the collection.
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
let version = "1.4.0"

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

/// Connects to the socket, launching the app in the background when nothing
/// answers. Returns nil after `launchWaitSeconds` without an answer.
func connectOrLaunch() -> Int32? {
    if let fd = connectSocket() { return fd }
    guard launchAppInBackground() else { return nil }
    let deadline = Date().addingTimeInterval(launchWaitSeconds)
    while Date() < deadline {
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

/// The client initializes once per helper process. When the app quits or is
/// relaunched (an update, an idle quit), the helper reconnects and replays
/// the client's `initialize` + `notifications/initialized` under its own id,
/// and drops the reply, so the client keeps a live session. A request that
/// was in flight when the app went away gets no answer.
enum Session {
    static let replayID = "ijuka-mcp-replay"
    static let lock = NSLock()
    static let reconnected = NSCondition()
    // Guarded by `lock`.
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

    /// Called by the socket reader on EOF: reconnect, replay the handshake,
    /// and wake any stdin write waiting for the new socket.
    static func reconnect() {
        close(current().fd)
        guard let fd = connectOrLaunch() else {
            stderr("Ijuka went away and did not come back within \(Int(launchWaitSeconds))s.")
            exit(0)
        }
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
        lock.unlock()
        reconnected.broadcast()
        reconnected.unlock()
        stderr("reconnected to Ijuka")
    }

    /// Writes one client frame, waiting out a reconnect when the socket fails.
    static func send(_ line: [UInt8]) {
        var target = current()
        while !writeAll(target.fd, line) {
            reconnected.lock()
            let deadline = Date().addingTimeInterval(launchWaitSeconds + 5)
            while current().generation == target.generation {
                guard reconnected.wait(until: deadline) else { break }
            }
            reconnected.unlock()
            guard current().generation != target.generation else {
                stderr("Ijuka did not come back; dropping a request.")
                return
            }
            target = current()
        }
    }
}
Session.socketFD = firstFD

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
// app quit or closed the connection: reconnect rather than end the session.
Thread.detachNewThread {
    var buffer = [UInt8](repeating: 0, count: 65_536)
    var lines = LineBuffer()
    while true {
        let fd = Session.current().fd
        let n = buffer.withUnsafeMutableBytes { raw -> Int in
            read(fd, raw.baseAddress, raw.count)
        }
        if n <= 0 {
            lines = LineBuffer()
            Session.reconnect()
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
            Session.send(line)
        }
    }
}

DispatchSemaphore(value: 0).wait()
