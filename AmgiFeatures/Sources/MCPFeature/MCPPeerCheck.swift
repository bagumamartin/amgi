#if os(macOS)
import Darwin
public import Foundation
public import Security

/// Peer check for the app's MCP Unix socket. A connecting process is allowed
/// only if it is owned by the same user AND its code signature is our own
/// `ijuka-mcp` helper signed by our team — so no other local process can
/// drive the collection through this socket. Factored into small functions
/// so the tests can exercise each half (uid gate on a socketpair, signature
/// gate against a real requirement) without a live helper.
public enum MCPPeerCheck {
    /// kSecCSDefaultFlags is 0 — the CF_OPTIONS constant does not import as a
    /// Swift global in this SDK, so use its value directly.
    private static let defaultFlags = SecCSFlags(rawValue: 0)

    /// Code-signature identifier of the bundled helper. Bare Mach-O tools
    /// get no embedded Info.plist, so the identifier is the executable's
    /// filename; the team check below pins it to our signing identity.
    public static let helperIdentifier = "ijuka-mcp"
    /// Signing team (DEVELOPMENT_TEAM in AmgiApp/project.yml). Matches both
    /// Apple Development (debug) and Developer ID (release) signatures.
    public static let teamID = "39557WW39R"

    /// The code-signing requirement a peer must satisfy: our helper's
    /// identifier, signed by our team, chaining to a trusted root.
    public static func requirementString(
        identifier: String = helperIdentifier,
        teamID: String = teamID
    ) -> String {
        "identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(teamID)\" and anchor trusted"
    }

    /// Full check on a connected socket fd: same uid (getpeereid) and the
    /// peer process's signature matches the helper requirement.
    public static func checkPeer(fd: Int32) -> Bool {
        guard peerUIDMatches(fd: fd) else { return false }
        guard let pid = peerPID(fd: fd), let code = guestCode(forPID: pid) else { return false }
        return signatureMatches(code: code, requirement: requirementString())
    }

    /// getpeereid(2) on a Unix socket: the peer's effective uid must equal
    /// ours. Separated for testing (a socketpair's peer is this process).
    public static func peerUIDMatches(fd: Int32, ownUID: uid_t = getuid()) -> Bool {
        var euid: uid_t = 0
        var egid: gid_t = 0
        return getpeereid(fd, &euid, &egid) == 0 && euid == ownUID
    }

    /// The peer process's pid via the LOCAL_PEERPID socket option.
    public static func peerPID(fd: Int32) -> pid_t? {
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        let result = getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length)
        return result == 0 && pid > 0 ? pid : nil
    }

    /// A SecCode guest object for another process (pid → code).
    public static func guestCode(forPID pid: pid_t) -> SecCode? {
        var code: SecCode?
        let attributes: [CFString: Any] = [kSecGuestAttributePid: NSNumber(value: pid)]
        let status = SecCodeCopyGuestWithAttributes(
            nil,
            attributes as CFDictionary,
            defaultFlags,
            &code
        )
        return status == errSecSuccess ? code : nil
    }

    /// Validates a code object against a requirement string.
    public static func signatureMatches(code: SecCode?, requirement: String) -> Bool {
        guard let code,
              let parsed = requirementObject(requirement)
        else { return false }
        return SecCodeCheckValidity(code, defaultFlags, parsed) == errSecSuccess
    }

    public static func requirementObject(_ string: String) -> SecRequirement? {
        var requirement: SecRequirement?
        let status = SecRequirementCreateWithString(string as CFString, defaultFlags, &requirement)
        return status == errSecSuccess ? requirement : nil
    }
}
#endif
