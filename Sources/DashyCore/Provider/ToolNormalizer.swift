import Foundation

/// Fills in what the UI reads from a tool call when the provider didn't send it the way Claude's adapter does.
///
/// Dashy's views key off standard ACP fields (`kind`, `locations`, diff content, `rawInput.command`), plus a few
/// Claude-only ones: `_meta.claudeCode.toolName`, `_meta.terminal_output`, `_meta.terminal_exit`. A normaliser
/// supplies those from what another provider does send, so a file read, an edit or a command looks the same
/// whichever agent ran it. Claude's calls are left exactly as they come.
public struct ToolNormalizer: Sendable, Equatable {
    enum Style: Sendable { case claude, opencode, generic }
    let style: Style

    public static let claude = ToolNormalizer(style: .claude)
    public static let opencode = ToolNormalizer(style: .opencode)
    /// Any other ACP agent: only what `kind` and the output tell.
    public static let generic = ToolNormalizer(style: .generic)

    public static func forKind(_ kind: ProviderKind) -> ToolNormalizer {
        switch kind {
        case .claude: .claude
        case .opencode: .opencode
        case .custom: .generic
        }
    }

    /// opencode's tool names (its first `tool_call` title) and the names the UI already knows them by.
    static let opencodeNames: [String: String] = [
        "write": "Write", "edit": "Edit", "patch": "Edit", "multiedit": "Edit", "read": "Read", "bash": "Bash",
        "grep": "Grep", "glob": "Glob", "list": "Glob", "webfetch": "WebFetch", "websearch": "WebSearch",
        "task": "Task", "todowrite": "TodoWrite", "todoread": "TodoWrite",
    ]

    /// The UI's name for a tool of this `kind`, when nothing better is known.
    static func name(forKind k: ToolKind) -> String? {
        switch k {
        case .read: "Read"
        case .edit: "Edit"
        case .execute: "Bash"
        case .search: "Grep"
        case .fetch: "WebFetch"
        default: nil
        }
    }

    /// Called after `ToolCallState.merge` has applied the standard fields.
    func apply(to t: inout ToolCallState, _ f: ToolCallFields) {
        guard style != .claude else { return }
        if style == .opencode { nameFromTitle(&t, f) }
        if t.toolName == nil { t.toolName = Self.name(forKind: t.kind) }
        pathFromInput(&t)
        if t.kind == .execute { commandOutput(&t) }
        if style == .opencode { synthesizeWriteDiff(&t) }
    }

    /// The first `tool_call` names the tool in its title; later updates replace the title with the path or command.
    private func nameFromTitle(_ t: inout ToolCallState, _ f: ToolCallFields) {
        guard t.toolName == nil || t.toolName == Self.name(forKind: t.kind), let raw = f.title?.lowercased(), !raw.isEmpty else { return }
        if let n = Self.opencodeNames[raw] {
            t.toolName = n
        } else if raw.hasPrefix("dashy_") {
            // opencode names an MCP tool `<server>_<tool>`; the UI knows Dashy's own as `mcp__dashy__<tool>`.
            t.toolName = "mcp__dashy__" + raw.dropFirst("dashy_".count)
        }
    }

    /// `rawInput.filePath` (or `path`) is the file when `locations` didn't come.
    private func pathFromInput(_ t: inout ToolCallState) {
        guard t.locations.isEmpty, t.kind == .read || t.kind == .edit,
              let p = t.rawInput?["filePath"]?.stringValue ?? t.rawInput?["path"]?.stringValue, !p.isEmpty else { return }
        t.locations = [ToolCallLocation(path: p)]
    }

    /// A command's output is its text content (it grows with each update); its exit code is in `rawOutput.metadata`.
    private func commandOutput(_ t: inout ToolCallState) {
        let text = t.textContent
        if !text.isEmpty, t.terminalOutput != text { t.setTerminalOutput(text) }
        if t.exitCode == nil, let code = t.rawOutput?["metadata"]?["exit"]?.intValue { t.exitCode = code }
    }

    /// opencode's `write` sends no diff. A new file (it says it didn't exist) gets one, so it shows in changed
    /// files and the Review fallback. An overwrite doesn't: its old text isn't known, and +N lines would be false.
    private func synthesizeWriteDiff(_ t: inout ToolCallState) {
        guard t.kind == .edit, t.status == .completed, t.diffs.isEmpty,
              t.rawOutput?["metadata"]?["exists"]?.boolValue == false,
              let path = t.rawInput?["filePath"]?.stringValue, let text = t.rawInput?["content"]?.stringValue else { return }
        t.content.append(.diff(path: path, oldText: nil, newText: text))
    }
}
