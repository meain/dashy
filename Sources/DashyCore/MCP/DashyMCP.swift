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
        let meta: JSONValue = ["jetbrains": ["air": ["customInstructions": .string(instructions)]]]
        return SessionTools(servers: [server], meta: meta)
    }

    public static let instructions = """
    You are running inside Dashy, a macOS app that shows many agents side by side. The `dashy` MCP tools talk to it. \
    Use `set_status` for a short live line on your card while a long task runs (for example "Running tests 3/12") and \
    `notify` only when a person should look now. Use `widget_set` to show structured results (steps, stats, \
    tables, checklists, callouts, buttons) in your Widgets tab. The pane is narrow, so keep a widget to about 4 \
    blocks, give it a short `summary`, and update it with `widget_patch` instead of resending it. Use `widget_show` for a one-off result inside the chat itself when markdown isn't enough \
    (it can't be updated). Use `show_file` \
    to display a report or image you wrote. \
    When you do background or scheduled work that someone will read later, put the result on the message board with `board_post` (a one-sentence summary and a body that stands alone) instead of leaving it only in this chat; \
    `archive_when_done` is a separate call, so you decide whether to go away afterwards. A user reply to a board entry wakes you with a message naming the entry id: answer with `board_reply`; to change your own entry (new status, a fix) use `board_update`, which keeps its id and thread.\
    Prefer these over printing long tables into the chat. Don't call them for trivial work. When a prompt contains \
    review comments with ids in brackets, answer each one with `reply_to_comment`. Use `comment_on_code` sparingly, to flag a line the reviewer should look at, and `review_commit` to open the Review on the commit they should look at next.
    """
}
