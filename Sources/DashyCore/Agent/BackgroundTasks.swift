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

/// A background shell, workflow or monitor, as the adapter reports it (`async_task_*` updates).
public struct AsyncTask: Identifiable, Sendable, Hashable {
    public var id: String
    public var name: String?
    /// "shell", "workflow", "monitor" or "task".
    public var taskType: String
    public var description: String?
    public var canStop: Bool
    public var toolCallId: String?
    /// running, paused, completed, failed or stopped.
    public var state = "running"
    public var summary: String?
    /// A stop request is out and the adapter hasn't confirmed yet.
    public var stopping = false
    public var startedAt = Date()
    /// When it stopped running, once the adapter said so.
    public var endedAt: Date?
    /// Where Claude Code writes the task's stdout and stderr, as the adapter reports it. Nil for older adapters.
    public var outputFilePath: String?

    public var isLive: Bool { state == "running" || state == "paused" }
    public var title: String { [description, name].compactMap { $0 }.first { !$0.isEmpty } ?? "Background task" }
}

/// Something still going on that the current turn isn't waiting for: a subagent, a shell started with
/// `run_in_background`, or a tool call left open.
public struct BackgroundItem: Identifiable, Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case subagent, shell, task, tool
        public var label: String {
            switch self {
            case .subagent: return "subagent"
            case .shell: return "shell"
            case .task: return "task"
            case .tool: return "tool call"
            }
        }
    }
    public var id: String
    public var kind: Kind
    public var title: String
    public var detail: String?
    public var startedAt: Date
    /// What stopping it means: the adapter's task id (and the session that owns it, nil for this one), or a subagent.
    public var asyncTaskId: String?
    public var ownerId: UUID?
    public var subagentId: UUID?
    public var stopping = false
    public var canStop: Bool { subagentId != nil || asyncTaskId != nil }
}

extension AgentSession {
    public var subagentStatus: SubagentStatus { SubagentStatus(state: subagentState) }

    /// Every subagent below this session at any depth, parents before their children, with its depth (1 = direct).
    public var descendants: [(session: AgentSession, depth: Int)] {
        func walk(_ s: AgentSession, _ depth: Int) -> [(session: AgentSession, depth: Int)] {
            s.children.flatMap { [($0, depth)] + walk($0, depth + 1) }
        }
        return walk(self, 1)
    }

    /// The subagent with this id at any depth.
    public func descendant(id: UUID) -> AgentSession? { descendants.first { $0.session.id == id }?.session }

    /// Running subagents at any depth.
    public var runningSubagents: [AgentSession] { descendants.map(\.session).filter { $0.subagentStatus == .running } }

    /// Cheap check for the state dot: a subagent or an adapter-reported task is still running.
    public var hasBackgroundWork: Bool {
        guard status == .ready else { return false }
        return asyncTasks.contains { $0.isLive } || children.contains { $0.subagentStatus == .running || $0.hasLiveWork }
    }

    private var hasLiveWork: Bool { asyncTasks.contains { $0.isLive } || children.contains { $0.subagentStatus == .running || $0.hasLiveWork } }

    /// Background work for this agent, oldest first. Shell completion is inferred: the adapter only
    /// reports the spawn, so a shell counts as finished once it reports an exit code, or a later
    /// BashOutput/TaskOutput call reports it completed, or a KillShell/TaskStop call targets it.
    public var backgroundTasks: [BackgroundItem] {
        // A stopped, not started or previewed session has nothing alive: its shells died with the adapter, and what the
        // transcript left open (subagents, shells with no exit) is only history.
        guard status == .ready else { return [] }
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
        // The adapter's own task list is the truth once it sends one; the transcript guess is for older adapters.
        for sid in shellOrder where !finished.contains(sid) && !sawAsyncTasks {
            guard let t = shells[sid] else { continue }
            out.append(BackgroundItem(id: "shell:\(sid)", kind: .shell, title: t.commandLabel ?? t.title,
                                      detail: sid, startedAt: t.startedAt))
        }
        for (owner, t) in ([(nil, asyncTasks)] + descendants.map { ($0.session.id as UUID?, $0.session.asyncTasks) }).flatMap({ o, ts in ts.map { (o, $0) } })
        where t.isLive {
            // The command itself reads better than the adapter's one-line description.
            let command = t.toolCallId.flatMap { tools[$0]?.commandLabel }
            out.append(BackgroundItem(id: "task:\(t.id)", kind: t.taskType == "shell" ? .shell : .task, title: command ?? t.title,
                                      detail: t.taskType == "shell" ? t.id : "\(t.taskType) · \(t.id)", startedAt: t.startedAt,
                                      asyncTaskId: t.canStop ? t.id : nil, ownerId: owner, stopping: t.stopping))
        }
        for c in runningSubagents {
            out.append(BackgroundItem(id: "agent:\(c.id.uuidString)", kind: .subagent, title: c.subagentLabel,
                                      detail: c.subagentName, startedAt: c.record.createdAt, subagentId: c.id))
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

/// A background shell, monitor or workflow for the Background tab: running or finished, with where its output is.
public struct BackgroundProcess: Identifiable, Sendable, Hashable {
    public var id: String
    /// The subagent that started it, nil for this agent.
    public var ownerId: UUID?
    public var title: String
    public var taskType: String
    public var state: String
    public var canStop: Bool
    public var stopping: Bool
    public var startedAt: Date
    public var endedAt: Date?
    public var outputFilePath: String?
    public var summary: String?
    /// The full command or script, when the transcript has it (the title is only a one-line label).
    public var command: String?

    public var isLive: Bool { state == "running" || state == "paused" }
    public var stateLabel: String {
        if stopping { return "stopping…" }
        switch state {
        case "completed": return "exited"
        case "failed": return "failed"
        case "stopped": return "stopped"
        default: return state
        }
    }
    public func duration(at now: Date = Date()) -> TimeInterval { (isLive ? now : endedAt ?? now).timeIntervalSince(startedAt) }
}

extension AgentSession {
    /// Every background process this agent (and its subagents) started, oldest first, finished ones included
    /// so their output stays readable. Older adapters report no tasks: then it is the shells guessed from
    /// the transcript, which have no output file.
    public var backgroundProcesses: [BackgroundProcess] {
        var out: [BackgroundProcess] = []
        for (owner, t) in ([(nil, asyncTasks)] + descendants.map { ($0.session.id as UUID?, $0.session.asyncTasks) }).flatMap({ o, ts in ts.map { (o, $0) } }) {
            let command = t.toolCallId.flatMap { tools[$0]?.commandLabel }
            out.append(BackgroundProcess(id: t.id, ownerId: owner, title: command ?? t.title, taskType: t.taskType, state: t.state,
                                         canStop: t.canStop, stopping: t.stopping, startedAt: t.startedAt, endedAt: t.endedAt,
                                         outputFilePath: t.outputFilePath, summary: t.summary,
                                         command: t.toolCallId.flatMap { tools[$0]?.command }))
        }
        if !sawAsyncTasks {
            for item in backgroundTasks where item.kind != .subagent && item.asyncTaskId == nil {
                out.append(BackgroundProcess(id: item.id, ownerId: nil, title: item.title, taskType: item.kind.label, state: "running",
                                             canStop: false, stopping: false, startedAt: item.startedAt, endedAt: nil,
                                             outputFilePath: nil, summary: nil, command: nil))
            }
        }
        return out.sorted { $0.startedAt < $1.startedAt }
    }

    public func stopProcess(_ p: BackgroundProcess) {
        guard p.isLive, p.canStop, !p.stopping else { return }
        let owner = p.ownerId.flatMap { id in descendant(id: id) } ?? self
        owner.stopAsyncTask(p.id)
    }
}

// MARK: Stopping

extension AgentSession {
    /// Stops one background item: cancels a subagent, or asks the adapter to stop a task. The item leaves the list
    /// when the adapter reports the new state.
    public func stopBackground(_ item: BackgroundItem) {
        if let sid = item.subagentId {
            _ = descendant(id: sid)?.cancel()
        } else if let tid = item.asyncTaskId {
            let owner = item.ownerId.flatMap { id in descendant(id: id) } ?? self
            owner.stopAsyncTask(tid)
        }
    }

    public func stopAllBackground() {
        for item in backgroundTasks where item.canStop && !item.stopping { stopBackground(item) }
    }

    func stopAsyncTask(_ taskId: String) {
        guard let rt = runtime, let sid = record.sessionId, let i = asyncTasks.firstIndex(where: { $0.id == taskId }) else { return }
        asyncTasks[i].stopping = true
        Task { [weak self] in
            do {
                if try await rt.client.stopAsyncTask(sessionId: sid, taskId: taskId) == false { self?.stopRefused(taskId) }
                else { self?.stopConfirmed(taskId) }
            } catch {
                self?.stopRefused(taskId)
            }
        }
    }

    /// The adapter said it stopped the task but doesn't always follow with a state update, which left the row on
    /// "stopping…" forever. Mark it stopped here; a later real update still overrides this.
    private func stopConfirmed(_ taskId: String) {
        guard let i = asyncTasks.firstIndex(where: { $0.id == taskId }) else { return }
        if asyncTasks[i].isLive {
            asyncTasks[i].state = "stopped"
            asyncTasks[i].endedAt = Date()
        }
        asyncTasks[i].stopping = false
    }

    private func stopRefused(_ taskId: String) {
        if let i = asyncTasks.firstIndex(where: { $0.id == taskId }) { asyncTasks[i].stopping = false }
    }
}
