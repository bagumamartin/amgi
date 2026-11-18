#if os(macOS)
package import Foundation
package import Logging
package import MCP
#if canImport(System)
    import System
#endif
import Darwin

/// MCP `Transport` over one connected Unix-socket fd. Same newline-delimited
/// JSON-RPC framing as the SDK's `StdioTransport`, so the `ijuka-mcp` helper
/// can forward stdio bytes to the socket unmodified.
package actor MCPSocketTransport: MCP.Transport {
    package let fd: Int32
    nonisolated package let logger: Logger

    private var isConnected = false
    private let messageStream: AsyncThrowingStream<Data, Swift.Error>
    private let messageContinuation: AsyncThrowingStream<Data, Swift.Error>.Continuation

    package init(fd: Int32, logger: Logger? = nil) {
        self.fd = fd
        self.logger = logger ?? Logger(label: "mcp.transport.socket") { _ in SwiftLogNoOpLogHandler() }
        var continuation: AsyncThrowingStream<Data, Swift.Error>.Continuation!
        self.messageStream = AsyncThrowingStream { continuation = $0 }
        self.messageContinuation = continuation
    }

    package func connect() async throws {
        guard !isConnected else { return }
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout.size(ofValue: noSigPipe)))
        try setNonBlocking(fd)
        isConnected = true
        Task { await readLoop() }
    }

    package func disconnect() async {
        guard isConnected else { return }
        isConnected = false
        messageContinuation.finish()
    }

    package func send(_ message: Data) async throws {
        guard isConnected else {
            throw MCP.MCPError.transportError(Errno(rawValue: ENOTCONN))
        }
        var payload = message
        payload.append(UInt8(ascii: "\n"))
        var offset = 0
        while offset < payload.count {
            let written = payload.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return write(fd, base + offset, raw.count - offset)
            }
            if written > 0 {
                offset += written
            } else if written < 0 && errno == EINTR {
                continue
            } else if written < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                try? await Task.sleep(for: .milliseconds(10))
            } else {
                throw MCP.MCPError.transportError(Errno(rawValue: CInt(errno)))
            }
        }
    }

    package func receive() -> AsyncThrowingStream<Data, Swift.Error> {
        messageStream
    }

    private func setNonBlocking(_ fd: Int32) throws {
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else {
            throw MCP.MCPError.transportError(Errno(rawValue: CInt(errno)))
        }
    }

    private func readLoop() async {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var pending = Data()
        while isConnected && !Task.isCancelled {
            let n = buffer.withUnsafeMutableBytes { raw in
                read(fd, raw.baseAddress, raw.count)
            }
            if n == 0 { break }  // EOF
            if n < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    try? await Task.sleep(for: .milliseconds(10))
                    continue
                }
                break
            }
            pending.append(contentsOf: buffer[0..<n])
            while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                let line = Data(pending[..<newline])
                pending.removeSubrange(...newline)
                if !line.isEmpty {
                    messageContinuation.yield(line)
                }
            }
            if pending.count > 8 * 1_024 * 1_024 { break }
        }
        messageContinuation.finish()
    }
}
#endif
