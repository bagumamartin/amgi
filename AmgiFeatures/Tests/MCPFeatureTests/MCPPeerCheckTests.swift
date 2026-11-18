import Foundation
import Security
import Testing
@testable import MCPFeature

@Suite("MCP socket peer check")
struct MCPPeerCheckTests {
    private func socketpairFDs() throws -> (Int32, Int32) {
        var fds: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else {
            throw POSIXError(.ENOTSUP)
        }
        return (fds[0], fds[1])
    }

    @Test("the requirement pins the helper identifier and our team")
    func requirementString() {
        let requirement = MCPPeerCheck.requirementString()
        #expect(requirement.contains("identifier \"ijuka-mcp\""))
        #expect(requirement.contains("certificate leaf[subject.OU] = \"39557WW39R\""))
        #expect(requirement.contains("anchor trusted"))
        #expect(MCPPeerCheck.requirementObject(requirement) != nil)
    }

    @Test("the uid gate passes for a same-uid peer and fails for a foreign uid")
    func uidGate() throws {
        let (a, b) = try socketpairFDs()
        defer { close(a); close(b) }
        #expect(MCPPeerCheck.peerUIDMatches(fd: a))
        #expect(MCPPeerCheck.peerUIDMatches(fd: a, ownUID: getuid() + 1) == false)
    }

    @Test("LOCAL_PEERPID returns the peer's pid on a socketpair")
    func peerPID() throws {
        let (a, b) = try socketpairFDs()
        defer { close(a); close(b) }
        #expect(MCPPeerCheck.peerPID(fd: a) == ProcessInfo.processInfo.processIdentifier)
    }

    @Test("a wrong-identifier requirement rejects our own signature; nil code rejects too")
    func signatureGate() throws {
        var code: SecCode?
        #expect(SecCodeCopySelf(SecCSFlags(rawValue: 0), &code) == errSecSuccess)
        // A requirement naming a different identifier must not validate our
        // own code — this is the half that keeps foreign binaries out.
        #expect(MCPPeerCheck.signatureMatches(
            code: code,
            requirement: MCPPeerCheck.requirementString(identifier: "com.example.not-the-helper", teamID: "39557WW39R")
        ) == false)
        #expect(MCPPeerCheck.signatureMatches(code: nil, requirement: MCPPeerCheck.requirementString()) == false)
        #expect(MCPPeerCheck.requirementObject("identifier \"x\" and anchor trusted") != nil)
        #expect(MCPPeerCheck.requirementObject("))) not a requirement") == nil)
    }

    @Test("the full check on a socketpair rejects: the peer is this test process, not the helper")
    func fullCheckRejectsNonHelperPeer() throws {
        let (a, b) = try socketpairFDs()
        defer { close(a); close(b) }
        #expect(MCPPeerCheck.checkPeer(fd: a) == false)
    }
}
