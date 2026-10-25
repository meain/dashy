import Foundation

/// Coarse lifecycle of a subagent, read from the adapter's free-form state string.
public enum SubagentStatus: Sendable, Equatable {
    case running, done, failed

    public init(state: String?) {
        let s = (state ?? "running").lowercased()
        if s.contains("fail") || s.contains("error") || s.contains("cancel") || s.contains("abort") { self = .failed }
        else if s == "running" || s == "pending" || s == "in_progress" || s == "working" { self = .running }
        else { self = .done }
    }

    public var label: String {
        switch self {
        case .running: return "running"
        case .done: return "done"
        case .failed: return "failed"
        }
    }
}

/// Something still going on that the current turn isn't waiting for: a subagent, a shell started with
/// `run_in_background`, or a tool call left open.
public struct BackgroundItem: Identifiable, Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case subagent, shell, tool
        public var label: String {
            switch self {
            case .subagent: return "subagent"
            case .shell: return "shell"
            case .tool: return "tool call"
            }
        }
    }
    public var id: String
    public var kind: Kind
    public var title: String
    public var detail: String?
    public var startedAt: Date
}

extension AgentSession {
    public var subagentStatus: SubagentStatus { SubagentStatus(state: subagentState) }

    public var runningSubagents: [AgentSession] { children.filter { $0.subagentStatus == .running } }

    /// Background work for this agent, oldest first. Shell completion is inferred: the adapter only
    /// reports the spawn, so a shell counts as finished once it reports an exit code, or a later
    /// BashOutput/TaskOutput call reports it completed, or a KillShell/TaskStop call targets it.
    public var backgroundTasks: [BackgroundItem] {
        let ordered = orderedTools
        var shells: [String: ToolCallState] = [:]
        var shellOrder: [String] = []
        var finished = Set<String>()
        var out: [BackgroundItem] = []

        for t in ordered {
            let name = t.toolName ?? ""
            if t.kind == .execute || name == "Bash", t.rawInput?["run_in_background"]?.boolValue == true {
                if let sid = Self.backgroundShellId(in: t) {
                    shells[sid] = t
                    shellOrder.append(sid)
                    if t.exitCode != nil || t.status == .failed { finished.insert(sid) }
                }
            } else if ["BashOutput", "TaskOutput"].contains(name) {
                if let sid = Self.shellRef(in: t), Self.reportsFinished(t) { finished.insert(sid) }
            } else if ["KillShell", "TaskStop", "KillBash"].contains(name) {
                if let sid = Self.shellRef(in: t) { finished.insert(sid) }
            } else if t.isRunning, !isWorking {
                // Left open with no turn running: still alive somewhere.
                out.append(BackgroundItem(id: "tool:\(t.id)", kind: .tool, title: t.commandLabel ?? t.title,
                                          detail: nil, startedAt: t.startedAt))
            }
        }
        for sid in shellOrder where !finished.contains(sid) {
            guard let t = shells[sid] else { continue }
            out.append(BackgroundItem(id: "shell:\(sid)", kind: .shell, title: t.commandLabel ?? t.title,
                                      detail: sid, startedAt: t.startedAt))
        }
        for c in runningSubagents {
            out.append(BackgroundItem(id: "agent:\(c.id.uuidString)", kind: .subagent, title: c.subagentLabel,
                                      detail: c.subagentName, startedAt: c.record.createdAt))
        }
        return out.sorted { $0.startedAt < $1.startedAt }
    }

    /// Shell id from "Command running in background with ID: abc123" (or a task-id variant).
    static func backgroundShellId(in t: ToolCallState) -> String? {
        let text = [t.textContent, t.terminalOutput ?? ""].joined(separator: "\n")
        guard let r = text.range(of: #"(?i)\b(?:id|task)[: ]+\s*([A-Za-z0-9_-]+)"#, options: .regularExpression) else {
            return nil
        }
        return text[r].split(whereSeparator: { ": ".contains($0) }).last.map(String.init)
    }

    private static func shellRef(in t: ToolCallState) -> String? {
        for key in ["bash_id", "shell_id", "task_id", "id"] {
            if let v = t.rawInput?[key]?.stringValue { return v }
        }
        return nil
    }

    private static func reportsFinished(_ t: ToolCallState) -> Bool {
        let text = (t.textContent + (t.terminalOutput ?? "")).lowercased()
        return text.contains("<status>completed") || text.contains("<status>failed") || text.contains("<status>killed")
            || t.exitCode != nil
    }
}
