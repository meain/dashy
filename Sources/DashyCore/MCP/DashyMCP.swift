import Foundation

/// The MCP server Dashy hands to every agent it starts: `dashy-cli mcp`, run by the adapter per session
/// and tied to its agent by `DASHY_AGENT_ID`. It forwards tool calls to the control socket.
public struct SessionTools: Sendable {
    public var servers: [JSONValue]
    /// Session `_meta` (custom instructions) that tells the agent when to use the tools.
    public var meta: JSONValue?

    public static let none = SessionTools(servers: [], meta: nil)
    public init(servers: [JSONValue], meta: JSONValue?) {
        self.servers = servers
        self.meta = meta
    }
}

public enum DashyMCP {
    public static let serverName = "dashy"

    /// The `dashy-cli` next to the running app (the bundle or the build folder), else the linked copy.
    public static func cliPath() -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let exe = Bundle.main.executableURL {
            candidates.append(exe.deletingLastPathComponent().appendingPathComponent("dashy-cli").path)
        }
        candidates.append(NSHomeDirectory() + "/.local/bin/dashy-cli")
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    /// The plugin folder that holds the `dashy` skill: `Contents/Resources/dashy-plugin` in the app, else `Plugin/` found
    /// above the executable (`.build/debug/dashy` for snapshots and `make dev`). Nil when neither has a manifest.
    public static func pluginPath() -> String? {
        let fm = FileManager.default
        func valid(_ url: URL) -> Bool { fm.fileExists(atPath: url.appendingPathComponent(".claude-plugin/plugin.json").path) }
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("dashy-plugin"), valid(bundled) { return bundled.path }
        // The working directory covers `swift test`, whose runner isn't under the repo.
        let starts = [URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent(),
                      URL(fileURLWithPath: fm.currentDirectoryPath)]
        for var dir in starts {
            for _ in 0..<6 {
                let candidate = dir.appendingPathComponent("Plugin")
                if valid(candidate) { return candidate.path }
                dir.deleteLastPathComponent()
            }
        }
        return nil
    }

    /// The `_meta.claudeCode` value that loads the bundled plugin; nil when the plugin folder can't be found.
    public static func pluginMeta() -> JSONValue? {
        guard let plugin = pluginPath() else { return nil }
        return ["options": ["plugins": [["type": "local", "path": .string(plugin)]]]]
    }

    /// The server entry and instructions for one agent; `.none` when the CLI can't be found.
    public static func tools(agentId: UUID, cli: String? = cliPath(), socket: String = DashyPaths.controlSocket) -> SessionTools {
        guard let cli else { return .none }
        let server: JSONValue = [
            "name": .string(serverName),
            "command": .string(cli),
            "args": ["mcp"],
            "env": [
                ["name": "DASHY_AGENT_ID", "value": .string(agentId.uuidString)],
                ["name": "DASHY_CONTROL_SOCKET", "value": .string(socket)],
            ],
        ]
        var meta: JSONValue = ["jetbrains": ["air": ["customInstructions": .string(instructions)]]]
        // The bundled plugin carries the `dashy` skill. `settingSources` stays the adapter's default, so the user's own skills load too.
        if let claudeCode = pluginMeta() { meta = meta.setting("claudeCode", claudeCode) }
        return SessionTools(servers: [server], meta: meta)
    }

    public static let instructions = """
    You are running inside Dashy, a macOS app that shows many agents side by side; the person may be watching several at once. \
    The `dashy` MCP tools talk to it, and the `dashy` skill covers how to operate it (load it before using `dashy-cli`, scheduling or links). Supported out of the box:
    - Images: a line that is only `![alt](path-or-url)` renders the image (https URL, file:// URL or absolute path).
    - Diagrams: a ```mermaid block renders as a diagram. Prefer it to ASCII art for flows and architecture.
    - Inline widgets: `widget_show` puts a table, metrics, steps, a callout or buttons in the chat when markdown isn't enough. Buttons can send you a reply, which suits asking for a decision.
    - Widgets tab: `widget_set` for state you will update or the user comes back to (pipelines, progress, checklists, metrics), then `widget_patch` instead of resending. The pane is narrow: about 4 blocks, a short `summary`. `show_file` shows a longer report or image you wrote.
    - Live status: `set_status` for a short line on your card while a long task runs (for example "Running tests 3/12"); `notify` only when a person should look now.
    - Message board: for background or scheduled work that someone reads later, `board_post` a result that stands alone (one-sentence summary, body that leads with the point) instead of leaving it in this chat. A user reply wakes you with the entry id: answer with `board_reply`, or change your own entry with `board_update`. `archive_when_done` is a separate call.
    - Other agents and schedules: `list_agents`, `show_agent`, `send_agent_message` and `new_agent` (start, plan, `after_free` or `at` a time); recurring runs are scheduled agents set up with `dashy-cli schedule`.
    - Review: answer review comments that arrive with ids in brackets using `reply_to_comment`. Use `comment_on_code` sparingly, and `review_commit` to open the Review on the commit to look at next.
    Prefer these over long tables or walls of text in the chat, and don't use them for trivial work.
    """
}
