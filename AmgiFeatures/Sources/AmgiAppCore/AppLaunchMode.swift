public import Foundation

#if os(macOS)
/// How this app process was launched. The bundled `ijuka-mcp` helper starts
/// the app with `--mcp-background` when it needs the MCP socket and the app
/// is not running: the app then serves agents without showing a window or a
/// Dock icon (see MCPFeature). Engine-free by design — the app target, the
/// composition root, and the MCP feature all read this flag.
public enum AppLaunchMode {
    /// Launch argument the `ijuka-mcp` helper passes when it wakes the app.
    public static let mcpBackgroundArgument = "--mcp-background"

    /// True when this process was started by the MCP helper in the
    /// background. Evaluated once per process; launch arguments do not
    /// change while running.
    public static var isMCPBackgroundLaunch: Bool {
        ProcessInfo.processInfo.arguments.contains(mcpBackgroundArgument)
    }
}
#endif

public extension Notification.Name {
    /// Posted when the app rewrites `mcp.json` (agent master switch / tier),
    /// so the in-app MCP server can broadcast `notifications/tools/list_changed`.
    static let amgiMCPSettingsChanged = Notification.Name("com.bagumamartin.ijuka.mcpSettingsChanged")
}
