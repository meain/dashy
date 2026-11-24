import Foundation
import Observation

public enum AgentState: Int, Sendable, Comparable, CaseIterable {
    case needsYou = 0
    case error
    case working
    case connecting
    case unread
    /// The agent itself is idle, but a shell or subagent it started is still running.
    case background
    case idle

    public static func < (a: AgentState, b: AgentState) -> Bool { a.rawValue < b.rawValue }

    public var label: String {
        switch self {
        case .needsYou: return "Needs you"
        case .error: return "Error"
        case .working: return "Working"
        case .connecting: return "Starting"
        case .unread: return "Done"
        case .background: return "Background"
        case .idle: return "Idle"
        }
    }
}

/// Where an agent's direnv environment stands.
public enum EnvState: Sendable, Equatable {
    /// Not used: the setting is off, there is no `.envrc`, or direnv isn't installed.
    case off
    case loading
    case loaded(vars: Int)
    /// The `.envrc` needs `direnv allow` first.
    case blocked(root: String)
    case failed(root: String, message: String)
    /// A watched file changed since the session started; a reload picks it up.
    case stale(root: String)

    public var root: String? {
        switch self {
        case .blocked(let r), .failed(let r, _), .stale(let r): return r
        default: return nil
        }
    }

    /// One line for `dashy-cli`.
    public var label: String {
        switch self {
        case .off: return "off"
        case .loading: return "loading"
        case .loaded(let n): return "loaded (\(n) variables)"
        case .blocked(let r): return "blocked (.envrc in \(r) needs direnv allow)"
        case .failed(_, let m): return "failed: \(m)"
        case .stale: return "stale (a watched file changed; reload)"
        }
    }
}

public enum ConnectionStatus: Sendable, Equatable {
    case notStarted
    case connecting
    case ready
    case stopped
    case failed(String)
}

/// One agent (or subagent) as the UI sees it. Every root session lives on the app's shared
/// `AgentRuntime`; subagents arrive on their own sessionId.
@MainActor
@Observable
public final class AgentSession: Identifiable {
    public nonisolated let id: UUID
    public var record: AgentRecord
    public private(set) weak var parent: AgentSession?
    public private(set) var children: [AgentSession] = []
    public var subagentName: String?
    public var subagentTask: String?
    public var subagentState: String?
    /// Background shells, workflows and monitors the adapter reports (see `AsyncTask`), oldest first.
    public internal(set) var asyncTasks: [AsyncTask] = []
    /// Once any task was reported, shells come from `asyncTasks` instead of being guessed from the transcript.
    public private(set) var sawAsyncTasks = false

    // Transcript
    /// The observed storage behind `entries`. `didSet` doesn't run for the in-place edits the
    /// `@Observable` macro's `_modify` makes (`entries[i].text += …`), so `entries` wraps it instead.
    private var transcript: [TranscriptEntry] = []
    public private(set) var entries: [TranscriptEntry] {
        get { transcript }
        set { transcript = newValue; entriesEpoch &+= 1; scheduleCardText() }
        _modify { yield &transcript; scheduleCardText() }
    }
    /// Bumped when `entries` is replaced wholesale (not for appends and in-place edits), so the link index
    /// knows its kept totals no longer apply.
    @ObservationIgnored private var entriesEpoch = 0
    /// What compact views (Overview cards) show of the transcript, refreshed at most twice a second.
    /// Cards read this instead of `entries`, so a streaming agent doesn't re-render (and re-parse the
    /// markdown of) its card on every chunk.
    public private(set) var cardText = CardText()
    public private(set) var tools: [String: ToolCallState] = [:]
    public private(set) var plan: [PlanEntry] = []
    public private(set) var usage: UsageInfo?
    public private(set) var configOptions: [SessionConfigOption] = []
    public private(set) var availableCommands: [AvailableCommand] = []
    public private(set) var currentModeId: String?
    public private(set) var notices: [String] = []
    /// What this agent scheduled to wake itself (see Wakeups.swift). Not saved: they end with the agent's process.
    public internal(set) var wakeups: [Wakeup] = []
    /// Reads this agent kind's scheduling tools; nil for an agent we can't read. Set from the adapter's name.
    @ObservationIgnored var wakeupDetector: WakeupDetector? = WakeupDetectors.detector(forAdapter: nil)
    @ObservationIgnored var seenWakeupTools = Set<String>()

    // Turn state
    public private(set) var pending: [PendingRequest] = []
    public private(set) var inFlightPrompts = 0
    public private(set) var turn = 0
    public private(set) var turnStartedAt: Date?
    /// How long the last finished turn took (this run of the app only).
    public private(set) var lastTurnDuration: TimeInterval?
    public private(set) var lastStopReason: StopReason?
    public var unread = false
    public private(set) var status: ConnectionStatus = .notStarted {
        didSet {
            guard oldValue == .connecting, status != .connecting, !connectWaiters.isEmpty else { return }
            let waiters = connectWaiters
            connectWaiters = []
            for w in waiters { w.resume() }
        }
    }
    /// Callers of `waitWhileConnecting()`.
    @ObservationIgnored private var connectWaiters: [CheckedContinuation<Void, Never>] = []

    /// Return once the agent is no longer connecting (it is up, failed or stopped). Returns at once otherwise.
    public func waitWhileConnecting() async {
        guard status == .connecting else { return }
        await withCheckedContinuation { connectWaiters.append($0) }
    }

    public private(set) var isReplaying = false {
        didSet {
            if oldValue, !isReplaying { replayBackdrop = nil; refreshCardText() }
        }
    }
    /// The log preview that was on screen when the real replay began; the chat keeps showing it (with a
    /// loading bar) until the replay finishes, instead of going blank.
    public private(set) var replayBackdrop: (entries: [TranscriptEntry], tools: [String: ToolCallState])?
    /// What the chat shows: the preview while a replay is loading, otherwise the live transcript.
    public var shownEntries: [TranscriptEntry] { isReplaying ? (replayBackdrop?.entries ?? []) : entries }
    public var shownTools: [String: ToolCallState] { isReplaying ? (replayBackdrop?.tools ?? [:]) : tools }
    /// Error from the last prompt (cleared on the next send).
    public private(set) var lastError: String?
    /// The ✕ on the error banner.
    public func dismissError() { lastError = nil }
    /// Last time each path was read or edited, for overlap warnings.
    public private(set) var touched: [String: Date] = [:]
    /// Output of agent-requested terminals (ACP terminal/*).
    public private(set) var agentTerminals: [String: TerminalSnapshot] = [:]

    /// One sentence on how the last turn went, from the on-device model. Cleared when you send the next message.
    public private(set) var turnSummary: String?
    /// Short replies the on-device model suggests after a turn ends.
    public private(set) var suggestedReplies: [String] = []
    /// Set by the store; the on-device model is only used while it returns true.
    @ObservationIgnored public var aiSummariesEnabled: () -> Bool = { false }
    /// Set by the store; suggested reply pills are only generated while it returns true.
    @ObservationIgnored public var aiRepliesEnabled: () -> Bool = { false }
    /// The summary and replies being written for the turn that just ended; notifications wait for it.
    @ObservationIgnored public private(set) var summaryTask: Task<Void, Never>?

    @ObservationIgnored var runtime: AgentRuntime? {
        didSet { if runtime !== oldValue { runtimeGeneration += 1 } }
    }
    /// Bumped whenever the runtime changes, so prompts from a dead runtime don't touch state.
    @ObservationIgnored private var runtimeGeneration = 0
    /// A rewind is in flight (forking the session takes a while). Observed so the UI can show it and hide the buttons.
    public private(set) var isRewinding = false
    /// Callers of `summarize(from:)` waiting for the running turn to end.
    @ObservationIgnored private var idleWaiters: [CheckedContinuation<StopReason, Never>] = []
    /// True while "Summarize from here" is writing or applying a summary.
    public private(set) var isSummarizing = false
    @ObservationIgnored private var continuations: [String: CheckedContinuation<PendingResolution, Never>] = [:]

    /// Called before each prompt is sent (store records VCS snapshots).
    @ObservationIgnored public var onTurnStart: ((AgentSession, Int) -> Void)?
    /// Called when a turn ends.
    @ObservationIgnored public var onTurnEnd: ((AgentSession, StopReason) -> Void)?
    /// Called when a silent prompt (compaction) ends. It isn't a turn: nothing is announced.
    @ObservationIgnored public var onSilentTurnEnd: ((AgentSession, StopReason) -> Void)?
    /// The idle-compaction settings. The store sets it; the default is off.
    @ObservationIgnored public var idleCompactionConfig: () -> IdleCompaction.Config = { .off }
    /// Called when a new pending request appears (notifications).
    @ObservationIgnored public var onPending: ((AgentSession, PendingRequest) -> Void)?
    /// Called when the record changes in a way worth persisting.
    @ObservationIgnored public var onRecordChange: ((AgentSession) -> Void)?

    public init(record: AgentRecord) {
        id = record.id
        self.record = record
        scheduleId = record.scheduleId
    }

    /// `record.scheduleId`, readable without observing `record`. A schedule's runs are found by filtering
    /// every agent by it, and reading `record` for that re-rendered each schedule card whenever any
    /// agent's record changed. It never changes after the run starts; set it with `setScheduleId`.
    @ObservationIgnored public private(set) var scheduleId: UUID?

    public func setScheduleId(_ id: UUID?) {
        scheduleId = id
        record.scheduleId = id
    }

    init(subagentOf parent: AgentSession, sessionId: String, name: String?, task: String?) {
        id = UUID()
        var r = AgentRecord(title: name ?? "Subagent", cwd: parent.record.cwd, projectPath: parent.record.projectPath)
        r.sessionId = sessionId
        record = r
        self.parent = parent
        subagentName = name
        subagentTask = task
        subagentState = "running"
        runtime = parent.runtime
        status = .ready
    }

    public var sessionId: String? { record.sessionId }
    public var isSubagent: Bool { parent != nil }
    /// This session was started or loaded with the `dashy` MCP server, so the agent can use its tools.
    public internal(set) var hasDashyTools = false
    /// Replaces the `dashy` MCP server and direnv env for this session's `session/new`: a quick-start helper
    /// (`AgentStore.quickAsk`) gets only its own tool limits.
    @ObservationIgnored var toolsOverride: SessionTools?
    /// The project's direnv environment for this session (see `ProjectEnv`).
    public internal(set) var envState: EnvState = .off
    /// What was loaded, to tell when a watched file has changed since.
    var envSnapshot: ProjectEnvSnapshot?
    /// What to call a subagent: the title the adapter gives it (the Agent call's short description), and until
    /// one arrives the first line of the prompt it was sent.
    public var subagentLabel: String {
        if let n = subagentName, !n.isEmpty { return n }
        if let t = subagentTask?.split(separator: "\n").first.map(String.init), !t.isEmpty { return t }
        return "Subagent"
    }
    /// The prompt the parent sent this subagent (the child's own session never shows it). The adapter's
    /// `description` is this prompt, and `title` is the call's short description; the parent's Agent/Task
    /// tool call has the full text, so prefer it and fall back to what the adapter sent.
    public var subagentPrompt: String? {
        guard let task = subagentTask, !task.isEmpty else { return nil }
        let full = parent?.tools.values
            .sorted { $0.startedAt < $1.startedAt }
            .compactMap { $0.rawInput?["prompt"]?.stringValue }
            .first { $0 == task || $0.hasPrefix(task) || task.hasPrefix($0) }
        return full ?? task
    }
    public var title: String { record.title }

    // MARK: Derived state

    public var isWorking: Bool { inFlightPrompts > 0 || unsolicitedTurn || (isSubagent && subagentState == "running") }

    public var state: AgentState {
        if !pending.isEmpty || children.contains(where: { $0.state == .needsYou }) { return .needsYou }
        if case .failed = status { return .error }
        if status == .connecting { return .connecting }
        if isWorking { return .working }
        if lastError != nil { return .error }
        if let s = lastStopReason, s == .refusal || s == .maxTokens { return .error }
        if !isSubagent, hasBackgroundWork { return .background }
        if unread { return .unread }
        return .idle
    }

    /// Requests from this agent and its subagents, oldest first.
    public var allPending: [(AgentSession, PendingRequest)] {
        (pending.map { (self, $0) } + children.flatMap { $0.allPending }).sorted { $0.1.createdAt < $1.1.createdAt }
    }

    /// `!allPending.isEmpty` without building and sorting the list; cards ask this several times per render.
    public var hasPending: Bool { !pending.isEmpty || children.contains { $0.hasPending } }

    /// `allPending.first` without sorting the whole list.
    public var firstPending: (AgentSession, PendingRequest)? {
        var best: (AgentSession, PendingRequest)? = pending.min { $0.createdAt < $1.createdAt }.map { (self, $0) }
        for c in children {
            if let p = c.firstPending, best.map({ p.1.createdAt < $0.1.createdAt }) ?? true { best = p }
        }
        return best
    }

    public var modeOption: SessionConfigOption? { configOptions.first { $0.category == "mode" || $0.id == "mode" } }
    public var modelOption: SessionConfigOption? { configOptions.first { $0.category == "model" || $0.id == "model" } }
    public var effortOption: SessionConfigOption? {
        configOptions.first { $0.category == "thought_level" || $0.id == "effort" }
    }

    /// Tool call ids in arrival order (cheaper than sorting `tools` on every render).
    public private(set) var toolOrder: [String] = []
    public var orderedTools: [ToolCallState] { toolOrder.compactMap { tools[$0] } }

    /// The newest tool call still running. Reads `tools` only while one runs; with none it reads just
    /// `runningToolId`, which changes as tools start and finish, not on every tool update.
    public var runningTool: ToolCallState? { runningToolId.flatMap { tools[$0] } }
    /// Id of `runningTool`, written only when it changes.
    public private(set) var runningToolId: String?
    /// What `activityLine` says about `runningTool` ("Running …" or its title), written only when it changes,
    /// so the "Working…" line and the Overview card don't re-render on every output delta.
    public private(set) var runningToolLabel: String?
    /// Ids of the tool calls that are running, and each tool's position in `toolOrder` (to pick the newest).
    @ObservationIgnored private var runningIds = Set<String>()
    @ObservationIgnored private var toolPosition: [String: Int] = [:]

    private func appendToolOrder(_ id: String) {
        toolPosition[id] = toolOrder.count
        toolOrder.append(id)
    }

    /// Keep `runningToolId`, `runningToolLabel` and `changedFilesVersion` current after `t` was stored.
    /// `edited`: its content or status may have changed, which can change the changed files.
    private func toolChanged(_ t: ToolCallState, edited: Bool) {
        let wasRunning = runningIds.contains(t.id)
        if t.isRunning { runningIds.insert(t.id) } else { runningIds.remove(t.id) }
        if wasRunning != t.isRunning || t.id == runningToolId { updateRunningTool() }
        if edited, t.content.contains(where: { if case .diff = $0 { return true }; return false }) {
            changedFilesVersion &+= 1
        }
    }

    private func updateRunningTool() {
        let top = runningIds.max { (toolPosition[$0] ?? -1) < (toolPosition[$1] ?? -1) }
        if top != runningToolId { runningToolId = top }
        let label = top.flatMap { tools[$0] }.map { $0.commandLabel.map { "Running \($0)" } ?? $0.title }
        if label != runningToolLabel { runningToolLabel = label }
    }

    /// After `tools` or `toolOrder` was replaced wholesale.
    private func rebuildToolIndex() {
        toolPosition = Dictionary(toolOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        runningIds = Set(tools.values.lazy.filter(\.isRunning).map(\.id))
        updateRunningTool()
        changedFilesVersion &+= 1
    }

    /// True if the title, project name or directory contains `query` (case-insensitive). Empty matches everything.
    public func matches(query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return true }
        return title.lowercased().contains(q) || record.projectName.lowercased().contains(q)
            || record.cwd.lowercased().contains(q)
    }

    /// Hint for a message field aimed at this agent, based on what sending would do.
    public var messagePlaceholder: String {
        if allPending.contains(where: { if case .question = $0.1.kind { return true }; return false }) {
            return "Reply in your own words (skips the question)…"
        }
        if isWorking { return "Message — queued until this turn ends…" }
        if status == .connecting { return "Message — sent once the agent is up…" }
        if status != .ready { return isPreview ? "Message — resumes this session…" : "Message — starts the agent…" }
        return "Message \(isSubagent ? "subagent" : "this agent")…"
    }

    /// One-line description of what the agent is doing or waiting for.
    public var activityLine: String {
        if let p = firstPending { return p.1.summary }
        if case .failed(let msg) = status { return msg }
        if let e = lastError { return e }
        if status == .connecting { return "Starting…" }
        if let l = runningToolLabel { return l }
        // From `cardText`, not `entries`: cards show this line, and reading entries re-renders them per chunk.
        if isWorking { return cardText.thinking ? "Thinking…" : "Working…" }
        let line = cardText.agent?.split(separator: "\n").first.map(String.init) ?? ""
        return line.isEmpty ? "Waiting for your next prompt" : line
    }

    public struct CardText: Equatable, Sendable {
        /// The start (1500 characters) of the latest prompt and reply.
        public var user: String?
        public var agent: String?
        /// The last entry is a thought.
        public var thinking = false
    }

    /// Every link in the user's and the agent's messages, newest mention first (rescanned with `cardText`).
    public private(set) var links: [String] = []
    /// Titles the transcript gave some links in markdown (`[title](url)`), by URL.
    public private(set) var linkTitles: [String: String] = [:]
    /// The same links with when they were last mentioned and how often.
    public private(set) var linkItems: [LinkItem] = []
    /// The turn of the newest message, to tell which links came up in it.
    public private(set) var linkLatestTurn = 0
    @ObservationIgnored private var linkIndex = LinkIndex()
    @ObservationIgnored private var cardTextAt = Date.distantPast
    @ObservationIgnored private var cardTextTask: Task<Void, Never>?

    private func scheduleCardText() {
        guard cardTextTask == nil else { return }
        let wait = 0.5 - Date().timeIntervalSince(cardTextAt)
        if wait <= 0 { refreshCardText(); return }
        cardTextTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.refreshCardText()
        }
    }

    /// Recompute `cardText` now (tests, and the end of a replay).
    public func refreshCardText() {
        cardTextTask?.cancel()
        cardTextTask = nil
        cardTextAt = Date()
        func start(_ kind: TranscriptEntry.Kind) -> String? {
            guard let text = entries.last(where: { $0.kind == kind && !$0.text.isEmpty })?.text else { return nil }
            let t = String(text.prefix(1500)).trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        let next = CardText(user: start(.user), agent: start(.agent), thinking: entries.last?.kind == .thought)
        if next != cardText { cardText = next }
        // Only the entry being streamed into, and messages queued behind it, can still change in place:
        // everything before them is walked once and kept.
        let stable = max(0, (tailIndex ?? entries.count) - 1)
        if linkIndex.update(entries, stableCount: stable, epoch: entriesEpoch) {
            links = linkIndex.urls
            linkTitles = linkIndex.titles
            linkItems = linkIndex.items
            linkLatestTurn = linkIndex.latestTurn
        }
    }

    /// The latest user prompt, flattened to one line for compact lists.
    public var lastUserSnippet: String? { Self.snippet(entries.last { $0.kind == .user }?.text) }

    /// The latest agent reply, flattened to one line for compact lists.
    public var lastAgentSnippet: String? { Self.snippet(entries.last { $0.kind == .agent }?.text) }

    private static func snippet(_ text: String?) -> String? {
        guard let text else { return nil }
        let joined = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("```") }.joined(separator: " ")
            .replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        return joined.isEmpty ? nil : String(joined.prefix(240))
    }

    /// Bumped when an edit tool lands, fails or the tools are replaced: the only times `changedFiles` can change.
    public private(set) var changedFilesVersion = 0
    @ObservationIgnored private var changedFilesCache: (version: Int, files: [ChangedFile])?
    /// How many times `changedFiles` walked the tools (tests).
    @ObservationIgnored private(set) var changedFilesWalks = 0

    /// Files this agent changed, merged across its edits. Cached per `changedFilesVersion`, and observed
    /// through it only, so the tab bar doesn't re-walk (and force the lazy diffs of) every tool on each update.
    public var changedFiles: [ChangedFile] {
        let v = changedFilesVersion
        if let c = changedFilesCache, c.version == v { return c.files }
        // Read the backing storage so a view that asks doesn't start observing every tool update.
        let files = Self.changedFiles(order: _toolOrder, tools: _tools)
        changedFilesCache = (v, files)
        changedFilesWalks += 1
        return files
    }

    private static func changedFiles(order toolOrder: [String], tools: [String: ToolCallState]) -> [ChangedFile] {
        var byPath: [String: ChangedFile] = [:]
        var order: [String] = []
        for t in toolOrder.compactMap({ tools[$0] }) where t.status != .failed {
            for d in t.fileDiffs {
                if var f = byPath[d.path] {
                    f.added += d.added
                    f.removed += d.removed
                    byPath[d.path] = f
                } else {
                    byPath[d.path] = ChangedFile(path: d.path, added: d.added, removed: d.removed, isNew: d.status == .added)
                    order.append(d.path)
                }
            }
        }
        return order.compactMap { byPath[$0] }
    }

    /// What this agent did to one file, merged across its edits: the first call's old text to the last call's new text.
    public func changedFileDiff(path: String) -> FileDiff? {
        let edits = orderedTools.filter { $0.status != .failed }.flatMap(\.diffs).filter { $0.path == path }
        guard let first = edits.first, let last = edits.last else { return nil }
        return FileDiff.fromTexts(path: path, old: first.oldText, new: last.newText)
    }

    public var cost: Double { usage?.cost?.amount ?? record.cost ?? 0 }

    /// Turn costs reported since the record was loaded; nil until the first `usage_update` with a cost.
    private var liveTurnCosts: [Int: Double]?
    /// The cumulative cost when each turn last reported usage (the Session tab's chart). Read this, not
    /// `record.turnCosts`, which is only brought up to date when the record is saved.
    public var turnCosts: [Int: Double]? { liveTurnCosts ?? record.turnCosts }

    /// `record` with the values kept outside it while the agent runs (cost, turn costs), for saving and archiving.
    public var persistedRecord: AgentRecord {
        var r = record
        if let c = usage?.cost?.amount { r.cost = c }
        if let t = liveTurnCosts { r.turnCosts = t }
        return r
    }

    public var lastTool: ToolCallState? {
        for id in toolOrder.reversed() { if let t = tools[id] { return t } }
        return nil
    }

    // MARK: Lifecycle

    /// Start on a private adapter (dashy-cli); the app shares one through `AgentStore`.
    public func start(config: AdapterConfig, initialPrompt: String? = nil) async {
        let rt = AgentRuntime(config: config)
        do { try await rt.launch() } catch {
            status = .failed("\(error)")
            return
        }
        await start(runtime: rt, initialPrompt: initialPrompt)
    }

    /// Create (or load) the ACP session on the shared adapter.
    func start(runtime rt: AgentRuntime, initialPrompt: String? = nil) async {
        switch status {
        case .notStarted, .stopped, .failed: break
        default: return
        }
        lastError = nil
        status = .connecting
        if let old = runtime, old !== rt { unregisterAll(from: old) }
        runtime = rt
        wakeupDetector = WakeupDetectors.detector(forAdapter: rt.initialize?.agentInfo?.name)
        do {
            if let sid = record.sessionId {
                // A stop just before this may still be closing the same session.
                await rt.awaitClosed(sid)
                rt.register(self)
                let before = beginReplay()
                let r: SessionStateResponse
                do {
                    let tools = await rt.sessionTools(for: self)
                    r = try await rt.client.loadSession(id: sid, cwd: record.cwd, tools: tools)
                    hasDashyTools = !tools.servers.isEmpty
                } catch {
                    endReplay(before, failed: true)
                    throw error
                }
                endReplay(before, failed: false)
                apply(configOptions: r.configOptions, modes: r.modes)
                rt.register(self)
            } else {
                let r = try await rt.createSession(for: self)
                record.sessionId = r.sessionId
                apply(configOptions: r.configOptions, modes: r.modes)
                // Capture both first: each change writes the session's current values back into the record.
                let wantModel = record.model, wantMode = record.mode
                if let m = wantModel { await setOption(categoryOrId: "model", value: m) }
                if let m = wantMode { await setOption(categoryOrId: "mode", value: m) }
                onRecordChange?(self)
            }
            status = .ready
            if let p = initialPrompt, !p.isEmpty { send(p) }
        } catch {
            status = .failed(describe(error))
            unregisterAll(from: rt)
            runtime = nil
        }
    }

    /// Stop the agent. `closing` also asks the adapter to drop the session; skip it when the adapter is going away.
    public func stop(closing: Bool = true) {
        flushChunks()
        cancelPending()
        if closing, let rt = runtime { unregisterAll(from: rt) }
        runtime = nil
        status = .stopped
        inFlightPrompts = 0
        dropUnsolicitedTurn()
        queuedUserIds = []
        // Shells die with the adapter; a resumed session reports its own.
        asyncTasks = []
        sawAsyncTasks = false
        settleIdleWaiters(.cancelled)
    }

    /// Wake whoever waits for the turn to end (a turn that was cut short counts as cancelled).
    private func settleIdleWaiters(_ stop: StopReason) {
        let waiters = idleWaiters
        idleWaiters = []
        for w in waiters { w.resume(returning: stop) }
    }

    private func unregisterAll(from rt: AgentRuntime) {
        guard let sid = record.sessionId else { return }
        rt.closeSession(sid, subagents: children.compactMap(\.sessionId))
    }

    /// Working, or waiting on you: what an adapter crash would interrupt.
    var isActive: Bool { isWorking || hasPending }

    /// The adapter process died. Nothing is lost except the running turn; the session resumes
    /// through `session/load` (right away for active agents, on the next message otherwise).
    func hostLost(wasActive: Bool, detail: String?, giveUp: Bool) {
        guard status != .stopped else { return }
        let message = "Adapter exited" + (detail.map { ": \($0)" } ?? "")
        flushChunks()
        if wasActive {
            appendEntry(TranscriptEntry(kind: .error, text: "\(message). The running turn was interrupted.", turn: turn))
        }
        status = wasActive && giveUp ? .failed(message) : .stopped
        inFlightPrompts = 0
        dropUnsolicitedTurn()
        queuedUserIds = []
        settleIdleWaiters(.cancelled)
        turnStartedAt = nil
        cancelPending()
        for c in children { c.status = .failed("Parent disconnected") }
        runtime = nil
    }

    private func describe(_ error: Error) -> String {
        var msg = (error as? ACPError)?.message ?? "\(error)"
        if let tail = runtime?.process.recentStderr.split(separator: "\n").last(where: { !$0.isEmpty }) {
            msg += " — \(tail)"
        }
        return msg
    }

    // MARK: Prompting

    /// Send a prompt. If a turn is running the adapter queues it (promptQueueing).
    public func send(_ text: String) {
        send(blocks: [.text(text)], display: text)
    }

    /// `silent` is for prompts Dashy sends on its own (compaction): no user message, no turn number, no
    /// "finished" notification, and the agent's place in Overview doesn't change.
    public func send(blocks: [ContentBlock], display: String, after cancelling: Task<Void, Never>? = nil,
                     silent: Bool = false, shown: [ContentBlock]? = nil)
    {
        guard let rt = runtime, let sid = record.sessionId else { return }
        lastError = nil
        lastRequestAt = Date()
        let summary = silent ? nil : record.pendingSummary
        let prompt = silent ? blocks : takePromptBlocks(blocks)
        // Typing a reply while a question is open answers it by declining, then sends the message.
        for p in pending {
            switch p.kind {
            case .question, .form: resolve(p.id, .elicitation(.decline))
            default: break
            }
        }
        flushChunks()
        // A turn the agent started on its own ends where this prompt starts. This prompt's own end is the one
        // that gets announced.
        endUnsolicitedTurn(.endTurn, announce: false)
        if !silent { turn += 1 }
        let thisTurn = turn
        if !silent { onTurnStart?(self, thisTurn) }
        if !silent {
            let userEntry = TranscriptEntry(kind: .user, text: display, turn: thisTurn,
                                      images: (shown ?? blocks).compactMap(EntryImage.init(block:)))
            if inFlightPrompts > 0 {
                queuedUserIds.append(userEntry.id)
                queuedPrompts[userEntry.id] = prompt
            }
            entries.append(userEntry)
        }
        if inFlightPrompts == 0 { turnStartedAt = Date() }
        inFlightPrompts += 1
        if !silent {
            unread = false
            summaryTask?.cancel()
            summaryTask = nil
            turnSummary = nil
            suggestedReplies = []
            record.lastActivityAt = Date()
            if record.title == "New agent" || record.title.isEmpty {
                record.title = String(display.split(separator: "\n").first ?? "New agent").prefix(60).description
            }
        }
        onRecordChange?(self)
        let generation = runtimeGeneration
        Task {
            await cancelling?.value
            let stop: StopReason
            do {
                stop = try await rt.client.prompt(sessionId: sid, prompt)
            } catch {
                // A prompt that died with its runtime was already accounted for by disconnected()/stop().
                guard generation == self.runtimeGeneration else { return }
                // The summary didn't get there, so it still waits for the next prompt.
                if let summary, self.record.pendingSummary == nil {
                    self.record.pendingSummary = summary
                    self.onRecordChange?(self)
                }
                let msg = self.describe(error)
                self.lastError = msg
                self.appendEntry(TranscriptEntry(kind: .error, text: msg, turn: thisTurn))
                stop = .cancelled
            }
            guard generation == self.runtimeGeneration else { return }
            self.finishPrompt(stop, turn: thisTurn, silent: silent)
        }
    }

    /// The blocks to send: a summary the agent hasn't seen yet goes first, in a block of its own. It is used once.
    func takePromptBlocks(_ blocks: [ContentBlock]) -> [ContentBlock] {
        guard let summary = record.pendingSummary else { return blocks }
        record.pendingSummary = nil
        return [.text(ConversationSummary.block(for: summary))] + blocks
    }

    /// Flag the env as out of date when a file direnv watches changed since it was loaded.
    func refreshEnvStale() {
        guard case .loaded = envState, let snap = envSnapshot, ProjectEnv.isStale(snap) else { return }
        envState = .stale(root: snap.root)
    }

    func finishPrompt(_ stop: StopReason, turn: Int, silent: Bool = false) {
        flushChunks()
        lastRequestAt = Date()
        inFlightPrompts = max(0, inFlightPrompts - 1)
        // The adapter starts the oldest queued message now; its output goes after it. That holds after a
        // silent prompt too: a compaction only starts on an idle agent, so it is never queued itself, but a
        // message typed while it runs is queued behind it.
        if !queuedUserIds.isEmpty { queuedPrompts[queuedUserIds.removeFirst()] = nil }
        if !silent { lastStopReason = stop }
        refreshEnvStale()
        if inFlightPrompts == 0 {
            if let start = turnStartedAt, !silent { lastTurnDuration = Date().timeIntervalSince(start) }
            turnStartedAt = nil
            if !silent {
                if stop != .cancelled { unread = true }
                entries.append(TranscriptEntry(kind: .turnEnd(stop), turn: turn))
            }
            // Nothing can answer a request once its turn is over.
            cancelPending()
            settleIdleWaiters(stop)
        }
        if !silent { record.lastActivityAt = Date() }
        if let c = usage?.cost?.amount { record.cost = c }
        onRecordChange?(self)
        if silent {
            isCompacting = false
            onSilentTurnEnd?(self, stop)
            return
        }
        if inFlightPrompts == 0, stop == .endTurn { summarizeTurn() }
        onTurnEnd?(self, stop)
    }

    /// Ask the on-device model for a one-line outcome and a few reply suggestions. Both stay empty when it's
    /// unavailable or too slow, and the card falls back to the reply text.
    private func summarizeTurn() {
        let wantSummary = aiSummariesEnabled()
        let wantReplies = aiRepliesEnabled()
        guard !isSubagent, wantSummary || wantReplies, Summarizer.isAvailable,
              let reply = entries.last(where: { $0.kind == .agent })?.text.trimmingCharacters(in: .whitespacesAndNewlines),
              !reply.isEmpty else { return }
        let prompt = entries.last { $0.kind == .user }?.text
        let thisTurn = turn
        summaryTask = Task { [weak self] in
            async let outcome: String? = wantSummary ? Summarizer.outcome(prompt: prompt, reply: reply) : nil
            async let replies: [String] = wantReplies
                ? Summarizer.replies(to: reply, excluding: ChipPrompt.allCases.map(\.label) + ["Stop"]) : []
            let (o, r) = await (outcome, replies)
            guard let self, !Task.isCancelled, self.turn == thisTurn else { return }
            self.turnSummary = o
            self.suggestedReplies = r
        }
    }

    /// Cancel the running turn (and every pending request, as ACP requires).
    @discardableResult
    public func cancel() -> Task<Void, Never>? {
        guard let rt = runtime, let sid = record.sessionId else { return nil }
        cancelPending()
        if unsolicitedTurn { unsolicitedCancelled = true }
        return Task { await rt.client.cancel(sessionId: sid) }
    }

    // MARK: Unsolicited turns

    /// True while the agent runs a turn nobody here prompted: a wakeup or cron firing, or a task notification
    /// it answers. The adapter sends that output with no `session/prompt` of ours and (on ACP v1) no end
    /// signal, so the turn starts with the first output while no prompt is in flight, and ends when the
    /// output has been quiet for a while or the next prompt starts. It counts as working, and its end is a
    /// turn end like any other (unread, `onTurnEnd`).
    public private(set) var unsolicitedTurn = false
    /// How long the output must be quiet before the turn counts as over. Long enough for the model to think
    /// between tool calls; the wait is shorter once the adapter reported the cycle's result (below).
    @ObservationIgnored var unsolicitedQuiet: TimeInterval = 30
    /// The adapter reports cost only on the `usage_update` that follows a model cycle's result, so one
    /// during an unsolicited turn means it is over. A short wait still applies: a placeholder result can
    /// come just before the real output.
    @ObservationIgnored var unsolicitedResultGrace: TimeInterval = 3
    /// A running tool holds the turn open, but one that never reports its end must not hold it for ever.
    static let unsolicitedStall: TimeInterval = 30 * 60
    @ObservationIgnored private var unsolicitedActivityAt = Date.distantPast
    @ObservationIgnored private var unsolicitedResultSeen = false
    @ObservationIgnored private var unsolicitedCancelled = false
    @ObservationIgnored private var unsolicitedTimer: Task<Void, Never>?
    /// Set while `fixture` feeds canned updates: they are history, not live output.
    @ObservationIgnored private var buildingFixture = false

    /// Live model output (a message or thought chunk, a new tool call) arrived. Moves the prompt cache clock,
    /// and starts or extends an unsolicited turn when no prompt of ours is in flight. Called per chunk: keep it cheap.
    private func noteLiveOutput() {
        guard !buildingFixture else { return }
        let now = Date()
        lastRequestAt = now
        guard inFlightPrompts == 0 else { return }
        if unsolicitedTurn {
            unsolicitedActivityAt = now
            unsolicitedResultSeen = false
            return
        }
        // A subagent's state comes from its parent, and output for a session that isn't up is a late straggler.
        guard !isSubagent, status == .ready else { return }
        unsolicitedTurn = true
        unsolicitedActivityAt = now
        unsolicitedResultSeen = false
        unsolicitedCancelled = false
        turnStartedAt = now
        unread = false
        summaryTask?.cancel()
        summaryTask = nil
        turnSummary = nil
        suggestedReplies = []
        scheduleUnsolicitedCheck(after: unsolicitedQuiet)
    }

    private func scheduleUnsolicitedCheck(after delay: TimeInterval) {
        unsolicitedTimer?.cancel()
        unsolicitedTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0.2, delay)))
            guard !Task.isCancelled else { return }
            self?.checkUnsolicitedTurn()
        }
    }

    /// End the unsolicited turn if its output has been quiet for long enough, otherwise look again later.
    /// A turn that waits for an answer never ends here, and one with a tool still running only after
    /// `unsolicitedStall` of silence.
    func checkUnsolicitedTurn(now: Date = Date()) {
        guard unsolicitedTurn else { return }
        flushChunks()  // `runningTool` below must see buffered tool updates
        let quiet = now.timeIntervalSince(unsolicitedActivityAt)
        let limit = unsolicitedResultSeen ? unsolicitedResultGrace : unsolicitedQuiet
        let held = hasPending || (!unsolicitedResultSeen && runningTool != nil && quiet < Self.unsolicitedStall)
        if quiet >= limit, !held {
            endUnsolicitedTurn(unsolicitedCancelled ? .cancelled : .endTurn)
        } else {
            scheduleUnsolicitedCheck(after: quiet < limit ? limit - quiet : min(limit, 5))
        }
    }

    /// Close the unsolicited turn, if one is running. `announce: false` is for a prompt that takes over: the
    /// divider is added, but nothing is marked unread and no hook runs.
    private func endUnsolicitedTurn(_ stop: StopReason, announce: Bool = true) {
        guard unsolicitedTurn else { return }
        flushChunks()
        let started = turnStartedAt
        dropUnsolicitedTurn()
        if let started { lastTurnDuration = Date().timeIntervalSince(started) }
        turnStartedAt = nil
        lastStopReason = stop
        appendEntry(TranscriptEntry(kind: .turnEnd(stop), turn: turn))
        guard announce else { return }
        if stop != .cancelled { unread = true }
        refreshEnvStale()
        record.lastActivityAt = Date()
        if let c = usage?.cost?.amount { record.cost = c }
        onRecordChange?(self)
        if stop == .endTurn { summarizeTurn() }
        onTurnEnd?(self, stop)
    }

    /// Forget the unsolicited turn without a turn end (the session stopped, or the adapter died).
    private func dropUnsolicitedTurn() {
        unsolicitedTimer?.cancel()
        unsolicitedTimer = nil
        unsolicitedTurn = false
        unsolicitedResultSeen = false
        unsolicitedCancelled = false
    }

    /// Cancel the current turn, then send a new prompt (the prompt goes out after the cancel).
    public func interrupt(with text: String) {
        interrupt(blocks: [.text(text)], display: text)
    }

    public func interrupt(blocks: [ContentBlock], display: String) {
        // The adapter drops every queued prompt on cancel, so they go out again ahead of this one.
        let dropped = queuedUserIds.flatMap { queuedPrompts[$0] ?? [] }
        let c = cancel()
        send(blocks: dropped + blocks, display: display, after: c, shown: blocks)
    }

    public func markRead() { unread = false }

    // MARK: Rewind

    /// Whether the transcript can be cut at this entry right now.
    public func canRewind(at entryId: String) -> Bool {
        canRewindNow && entries.contains { $0.id == entryId }
    }

    /// `canRewind(at:)` for an entry known to be in the transcript (a row on screen), without the scan.
    public var canRewindNow: Bool { status == .ready && !isWorking && !isSubagent && !isRewinding }

    /// Every entry `canSummarize(from:)` accepts, in one pass. Asking per row made each transcript
    /// render O(n²).
    public func summarizableEntryIds() -> Set<String> {
        guard !isSummarizing, !isRewinding, canRewindNow,
              let lastTalk = entries.lastIndex(where: { $0.kind == .user || $0.kind == .agent })
        else { return [] }
        var ids = Set<String>()
        for e in entries[..<lastTalk] where e.kind == .agent && e.messageId != nil { ids.insert(e.id) }
        return ids
    }

    /// Cut the conversation back to `entryId`: before it when it's a user message (the text comes back),
    /// through it when it's an agent message. The agent continues in a fork of its session, so files on
    /// disk are untouched. With nothing earlier to keep, it starts a fresh session.
    @discardableResult
    public func rewind(at entryId: String) async throws -> String? {
        guard let rt = runtime, let old = record.sessionId, status == .ready, !isWorking, !isRewinding,
              let i = entries.firstIndex(where: { $0.id == entryId })
        else { throw ACPError(code: ACPError.invalidParams, message: "Can't rewind right now") }
        let entry = entries[i]
        let cut: Int
        switch entry.kind {
        case .user: cut = i
        case .agent: cut = i + 1
        default: throw ACPError(code: ACPError.invalidParams, message: "Can only rewind at messages")
        }
        isRewinding = true
        defer { isRewinding = false }
        cancelPending()
        let forkPoint = entries[..<cut].last { $0.kind == .agent && $0.messageId != nil }?.messageId
        let subagents = children.compactMap(\.sessionId)
        let wantModel = record.model, wantMode = record.mode
        if let forkPoint {
            let tools = await rt.sessionTools(for: self)
            let r = try await rt.client.forkSession(id: old, cwd: record.cwd, messageId: forkPoint, tools: tools)
            hasDashyTools = !tools.servers.isEmpty
            rt.closeSession(old, subagents: subagents)
            record.sessionId = r.sessionId
            rt.register(self)
            apply(configOptions: r.configOptions, modes: r.modes)
        } else {
            rt.closeSession(old, subagents: subagents)
            let r = try await rt.createSession(for: self)
            record.sessionId = r.sessionId
            apply(configOptions: r.configOptions, modes: r.modes)
            if let m = wantModel { await setOption(categoryOrId: "model", value: m) }
            if let m = wantMode { await setOption(categoryOrId: "mode", value: m) }
        }
        children = []
        // The old session is closed, and its shells with it.
        asyncTasks = []
        sawAsyncTasks = false
        flushChunks()
        entries.removeSubrange(cut...)
        let kept = Set(entries.compactMap(\.toolCallId))
        toolOrder = toolOrder.filter { kept.contains($0) }
        tools = tools.filter { kept.contains($0.key) }
        rebuildToolIndex()
        plan = []
        turn = min(turn, entries.filter { $0.kind == .user }.count)
        lastStopReason = nil
        lastError = nil
        record.lastActivityAt = Date()
        onRecordChange?(self)
        return entry.kind == .user ? entry.text : nil
    }

    // MARK: Summarize from here

    /// Whether the messages after this agent message can be replaced by a summary right now.
    public func canSummarize(from entryId: String) -> Bool {
        guard !isSummarizing, !isRewinding, canRewind(at: entryId),
              let i = entries.firstIndex(where: { $0.id == entryId }),
              entries[i].kind == .agent, entries[i].messageId != nil
        else { return false }
        return entries[(i + 1)...].contains { $0.kind == .user || $0.kind == .agent }
    }

    /// Ask the agent, in this session, for a summary of everything after one of its messages, then cut that
    /// part out of the conversation (like `rewind`) and show the summary in its place. Nothing more is sent
    /// now: the summary goes to the agent in front of the next prompt (see `takePromptBlocks`). Files stay as
    /// they are.
    public func summarize(from entryId: String) async throws {
        guard canSummarize(from: entryId), let i = entries.firstIndex(where: { $0.id == entryId }) else {
            throw ACPError(code: ACPError.invalidParams, message: "Can't summarize from here right now")
        }
        let anchor = entries[i]
        let userMessages = entries[(i + 1)...].filter { $0.kind == .user }.map(\.text)
        isSummarizing = true
        defer { isSummarizing = false }
        let request = ConversationSummary.request(anchor: anchor.text, firstUserMessage: userMessages.first,
                                                  userMessageCount: userMessages.count)
        send(blocks: [.text(request)], display: "Summarize the conversation since the message above")
        // The prompt task only starts once this suspends, so the waiter is in place before the turn can end.
        let stop = await withCheckedContinuation { idleWaiters.append($0) }
        let reply = entries.last { $0.kind == .agent }?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard stop == .endTurn, !reply.isEmpty else {
            throw ACPError(code: ACPError.internalError, message: "The summary didn't finish, so nothing was changed")
        }
        // The summary request and its reply are cut with everything else after the anchor.
        try await rewind(at: entryId)
        let body = ConversationSummary.body(summary: reply, userMessages: userMessages)
        entries.append(TranscriptEntry(kind: .summary, text: body, turn: turn))
        record.pendingSummary = body
        record.lastActivityAt = Date()
        onRecordChange?(self)
    }

    // MARK: Compaction

    /// Why the next compaction started, set by `compact(trigger:)`. A compaction nobody here asked for is
    /// `.manual` when the latest message was a `/compact` command and `.auto` otherwise.
    @ObservationIgnored private var nextCompactionTrigger: CompactionMark.Trigger?
    /// True from `compact(trigger:)` until its prompt ends.
    public private(set) var isCompacting = false

    // The prompt cache clock, for idle compaction (see `IdleCompaction`).
    /// When the agent last talked to the model (a prompt, or a reply streaming in). Not observed: it changes on
    /// every chunk and nothing should redraw for it.
    @ObservationIgnored public private(set) var lastRequestAt: Date?
    /// The cache lifetime the last cache write asked for: 3600, 300, or nil when unknown.
    public private(set) var cacheTTL: TimeInterval?
    /// The `lastRequestAt` an idle compaction was already tried for, so one idle period gets one try.
    @ObservationIgnored var idleAttemptFor: Date?

    /// Take what the session log says about the cache. A later time wins over the one we have.
    public func setCacheClock(_ c: CacheClock) {
        if let t = c.ttl, t != cacheTTL { cacheTTL = t }
        if let d = c.lastRequestAt, d > (lastRequestAt ?? .distantPast) { lastRequestAt = d }
    }

    func noteIdleAttempt() { idleAttemptFor = lastRequestAt }

    public func compactionMark(_ id: String?) -> CompactionMark? {
        guard let id else { return nil }
        return record.compactions?.first { $0.id == id }
    }

    private func updateMark(_ id: String, _ change: (inout CompactionMark) -> Void) {
        guard var all = record.compactions, let i = all.firstIndex(where: { $0.id == id }) else { return }
        change(&all[i])
        record.compactions = all
        onRecordChange?(self)
    }

    private func handleCompaction(id cid: String, status: String, error: String?, summary: String?, pre: Int?, post: Int?) {
        if status == "in_progress" {
            if !isReplaying, !cid.isEmpty, let sid = record.sessionId, compactionMark(cid) == nil {
                let typed = entries.last { $0.kind == .user }?.text.hasPrefix("/compact") == true
                let trigger = nextCompactionTrigger ?? (typed ? .manual : .auto)
                nextCompactionTrigger = nil
                let last = entries.last { $0.kind == .agent && $0.messageId != nil }?.messageId
                let mark = CompactionMark(id: cid, trigger: trigger, sessionId: sid, lastMessageId: last, tokensBefore: usage?.used)
                record.compactions = Array(((record.compactions ?? []) + [mark]).suffix(20))
                onRecordChange?(self)
            }
            appendEntry(TranscriptEntry(kind: .compaction, text: "Compacting conversation…", turn: turn,
                                        compactionId: cid.isEmpty ? nil : cid))
            return
        }
        if status == "completed" {
            // The adapter sends this twice: the summary on one frame, the token counts on the other.
            if !cid.isEmpty, compactionMark(cid) != nil {
                updateMark(cid) { m in
                    if let summary, !summary.isEmpty { m.summary = summary }
                    if let pre { m.tokensBefore = pre }
                    if let post { m.tokensAfter = post }
                }
            }
        } else if !cid.isEmpty, compactionMark(cid) != nil {
            // Nothing was compacted, so there is nothing to undo.
            record.compactions = record.compactions?.filter { $0.id != cid }
            onRecordChange?(self)
        }
        if let i = entries.lastIndex(where: { $0.kind == .compaction }) {
            entries[i].text = status == "completed" ? "Conversation compacted" : "Compaction \(status)\(error.map { ": \($0)" } ?? "")"
        }
    }

    /// Whether a compaction can start now: a running agent with nothing going on and nothing waiting for an answer.
    public var canCompactNow: Bool {
        status == .ready && record.sessionId != nil && !isWorking && !isSubagent && !isRewinding && !isReplaying
            && !isCompacting && pending.isEmpty
    }

    /// Ask Claude Code to compact the conversation (`/compact`, sent without a message in the chat). The
    /// compaction row appears as the adapter reports it. False when it can't start now.
    @discardableResult
    public func compact(trigger: CompactionMark.Trigger = .manual) -> Bool {
        guard canCompactNow, runtime != nil else { return false }
        nextCompactionTrigger = trigger
        isCompacting = true
        send(blocks: [.text("/compact")], display: "/compact", silent: true)
        return true
    }

    /// `compact(trigger:)`, waiting for the result. Throws when nothing was compacted.
    public func compactAndWait(trigger: CompactionMark.Trigger = .manual) async throws -> CompactionMark {
        let beforeId = record.compactions?.last?.id
        guard canCompactNow else { throw ACPError(code: ACPError.invalidParams, message: "Can't compact right now") }
        // The prompt task only starts once this suspends, so the waiter is in place before the turn can end.
        let stop: StopReason = await withCheckedContinuation { c in
            idleWaiters.append(c)
            compact(trigger: trigger)
        }
        guard stop == .endTurn else { throw ACPError(code: ACPError.internalError, message: "The compaction didn't finish") }
        guard let mark = record.compactions?.last, mark.id != beforeId
        else { throw ACPError(code: ACPError.invalidParams, message: "Nothing to compact") }
        return mark
    }

    /// Undo is offered for a compaction while its session is the current one.
    public func canUndoCompaction(_ id: String) -> Bool {
        guard let m = compactionMark(id), m.canUndo else { return false }
        return m.sessionId == record.sessionId && canRewindNow
    }

    /// Redo is offered until the next message, and only for the latest compaction.
    public func canRedoCompaction(_ id: String) -> Bool {
        guard let m = compactionMark(id), let restored = m.restoredSessionId, restored == record.sessionId,
              m.restoredAtTurn == turn, record.compactions?.last?.id == id
        else { return false }
        return canRewindNow
    }

    /// How many of your messages came after this compaction and would be cut by undoing it.
    public func messagesAfterCompaction(_ id: String) -> Int {
        guard let i = entries.firstIndex(where: { $0.compactionId == id }) else { return 0 }
        return entries[(i + 1)...].filter { $0.kind == .user }.count
    }

    /// Bring back the full history from before a compaction: the agent continues in a fork of its session cut
    /// at the last message before the compaction, so nothing is lost and files are untouched. The compacted
    /// session stays as it is, and `redoCompaction` goes back to it.
    public func undoCompaction(_ id: String) async throws {
        guard let rt = runtime, let old = record.sessionId, canUndoCompaction(id), let mark = compactionMark(id),
              let forkPoint = mark.lastMessageId
        else { throw ACPError(code: ACPError.invalidParams, message: "Can't undo this compaction right now") }
        isRewinding = true
        defer { isRewinding = false }
        cancelPending()
        let subagents = children.compactMap(\.sessionId)
        let sessionTools = await rt.sessionTools(for: self)
        let r = try await rt.client.forkSession(id: old, cwd: record.cwd, messageId: forkPoint, tools: sessionTools)
        hasDashyTools = !sessionTools.servers.isEmpty
        rt.closeSession(old, subagents: subagents)
        record.sessionId = r.sessionId
        rt.register(self)
        apply(configOptions: r.configOptions, modes: r.modes)
        children = []
        asyncTasks = []
        sawAsyncTasks = false
        flushChunks()
        if let ci = entries.firstIndex(where: { $0.compactionId == id }), entries[..<ci].contains(where: { $0.kind == .agent }) {
            entries.removeSubrange(ci...)
            let kept = Set(entries.compactMap(\.toolCallId))
            toolOrder = toolOrder.filter { kept.contains($0) }
            tools = tools.filter { kept.contains($0.key) }
            rebuildToolIndex()
            turn = min(turn, entries.filter { $0.kind == .user }.count)
        } else if let p = SessionLog.preview(sessionId: r.sessionId, cwd: record.cwd, maxLines: 6000) {
            // After a restart the transcript only holds what came after the compaction: read the whole
            // restored history back from the new session's log.
            replaceTranscript(with: p)
            isPreview = false
            turn = p.turns
        }
        plan = []
        lastStopReason = nil
        lastError = nil
        // Compactions before this one now live in the fork.
        let compactedAt = mark.at
        record.compactions = record.compactions?.map { m in
            var m = m
            if m.id == id { m.restoredSessionId = r.sessionId; m.restoredAtTurn = turn }
            else if m.sessionId == old, m.at < compactedAt { m.sessionId = r.sessionId }
            return m
        }
        // The row that offers Redo. It isn't in the log, so it only lasts until a restart.
        entries.append(TranscriptEntry(kind: .compaction, text: "Restored the full history", turn: turn, compactionId: id))
        record.lastActivityAt = Date()
        onRecordChange?(self)
    }

    /// Go back to the compacted session after `undoCompaction`. The messages sent since the undo are not
    /// part of it, so this is only offered until the next message.
    public func redoCompaction(_ id: String) async throws {
        guard let rt = runtime, let current = record.sessionId, canRedoCompaction(id), let mark = compactionMark(id)
        else { throw ACPError(code: ACPError.invalidParams, message: "Can't redo this compaction right now") }
        let target = mark.sessionId
        isRewinding = true
        defer { isRewinding = false }
        cancelPending()
        let subagents = children.compactMap(\.sessionId)
        rt.closeSession(current, subagents: subagents)
        await rt.awaitClosed(target)
        record.sessionId = target
        rt.register(self)
        resetTranscript()
        children = []
        isReplaying = true
        do {
            let sessionTools = await rt.sessionTools(for: self)
            let r = try await rt.client.loadSession(id: target, cwd: record.cwd, tools: sessionTools)
            hasDashyTools = !sessionTools.servers.isEmpty
            isReplaying = false
            apply(configOptions: r.configOptions, modes: r.modes)
        } catch {
            isReplaying = false
            status = .failed(describe(error))
            throw error
        }
        let undoneAt = mark.at
        record.compactions = record.compactions?.map { m in
            var m = m
            if m.id == id { m.restoredSessionId = nil; m.restoredAtTurn = nil }
            else if m.sessionId == current, m.at < undoneAt { m.sessionId = target }
            return m
        }
        splitSummaryMessages()
        turn = entries.filter { $0.kind == .user }.count
        lastStopReason = nil
        lastError = nil
        record.lastActivityAt = Date()
        onRecordChange?(self)
    }

    /// A user message read back from the session log that starts with a summary block becomes a summary entry
    /// followed by the user's own message. Claude Code's own continuation message, written after a compaction,
    /// becomes a compaction row (joined to its `CompactionMark`, newest last).
    func splitSummaryMessages() {
        guard entries.contains(where: {
            $0.kind == .user && ($0.text.hasPrefix(ConversationSummary.opening) || CompactionText.isContinuation($0.text))
        }) else { return }
        let marks = (record.compactions ?? []).filter { $0.sessionId == record.sessionId }.sorted { $0.at < $1.at }
        let continuations = entries.filter { $0.kind == .user && CompactionText.isContinuation($0.text) }.count
        var seen = 0
        var out: [TranscriptEntry] = []
        for e in entries {
            if e.kind == .user, CompactionText.isContinuation(e.text) {
                let mi = marks.count - continuations + seen
                seen += 1
                let mark = marks.indices.contains(mi) ? marks[mi] : nil
                out.append(TranscriptEntry(kind: .compaction, text: "Conversation compacted", date: e.date, turn: e.turn,
                                           compactionId: mark?.id))
                if let mark, mark.summary == nil {
                    let text = CompactionText.summary(fromContinuation: e.text)
                    updateMark(mark.id) { $0.summary = text }
                }
                continue
            }
            guard e.kind == .user, let parts = ConversationSummary.split(e.text) else { out.append(e); continue }
            out.append(TranscriptEntry(kind: .summary, text: parts.summary, date: e.date, turn: e.turn))
            if !parts.rest.isEmpty {
                var user = e
                user.text = parts.rest
                out.append(user)
            }
        }
        entries = out
    }

    // MARK: Config

    public func setOption(_ option: SessionConfigOption, value: String) async {
        await setOption(configId: option.id, value: .string(value))
    }

    /// Set a config option by category/id ("mode", "model", "effort") with fuzzy value matching.
    public func setOption(categoryOrId: String, value: String) async {
        let opt = configOptions.first { $0.category == categoryOrId || $0.id == categoryOrId }
            ?? (categoryOrId == "effort" ? effortOption : nil)
        guard let opt else { return }
        let match = opt.options.first { $0.value == value }
            ?? opt.options.first { $0.value.lowercased().contains(value.lowercased()) || $0.name.lowercased().contains(value.lowercased()) }
        guard let match else { return }
        await setOption(configId: opt.id, value: .string(match.value))
    }

    public func setOption(configId: String, value: JSONValue) async {
        guard let rt = runtime, let sid = record.sessionId else { return }
        do {
            let opts = try await rt.client.setConfigOption(sessionId: sid, configId: configId, value: value)
            if !opts.isEmpty { configOptions = opts }
            if let m = modeOption?.currentString { currentModeId = m; record.mode = m }
            if let m = modelOption?.currentString { record.model = m }
            onRecordChange?(self)
        } catch {
            notices.append("Couldn't change \(configId): \(describe(error))")
        }
    }

    private func apply(configOptions opts: [SessionConfigOption]?, modes: SessionModeState?) {
        if let opts, !opts.isEmpty { configOptions = opts }
        currentModeId = modeOption?.currentString ?? modes?.currentModeId
    }

    // MARK: Pending requests

    func waitFor(_ kind: PendingRequest.Kind, toolCallId: String?) async -> PendingResolution {
        let req = PendingRequest(kind: kind, toolCallId: toolCallId)
        // The tool call this asks about may still be buffered: show it before the card that refers to it.
        flushChunks()
        return await withCheckedContinuation { cont in
            continuations[req.id] = cont
            pending.append(req)
            record.lastActivityAt = Date()
            onPending?(self, req)
        }
    }

    func resolve(_ id: String, _ resolution: PendingResolution) {
        let cont = continuations.removeValue(forKey: id)
        pending.removeAll { $0.id == id }
        cont?.resume(returning: resolution)
    }

    public func answerPermission(_ id: String, optionId: String) {
        resolve(id, .permission(.selected(optionId)))
    }

    public func rejectPermission(_ id: String) {
        guard let p = pending.first(where: { $0.id == id }), case .permission(let r) = p.kind else { return }
        if let o = r.options.first(where: { $0.kind == .rejectOnce }) ?? r.options.first(where: { !$0.isAllow }) {
            resolve(id, .permission(.selected(o.optionId)))
        } else {
            resolve(id, .permission(.cancelled))
        }
    }

    public func answerQuestion(_ id: String, form: QuestionForm, answers: QuestionAnswers) {
        resolve(id, .elicitation(.accept(form.content(for: answers))))
    }

    public func answerForm(_ id: String, content: [String: JSONValue]) {
        resolve(id, .elicitation(.accept(content)))
    }

    public func declineElicitation(_ id: String) { resolve(id, .elicitation(.decline)) }
    public func cancelElicitation(_ id: String) { resolve(id, .elicitation(.cancel)) }

    private func cancelPending() {
        for p in pending {
            switch p.kind {
            case .permission: resolve(p.id, .permission(.cancelled))
            default: resolve(p.id, .elicitation(.cancel))
            }
        }
        for c in children { c.cancelPending() }
    }

    // MARK: Updates

    /// Live updates waiting to reach the transcript: message and thought chunks, tool calls and tool call
    /// updates. Every change to `entries` or `tools` invalidates the cards, the pane and the list, and costs
    /// the rendered transcript a full SwiftUI update, so they are applied in batches (about ten a second)
    /// instead of one by one. They are kept in arrival order and applied in that order; any other update,
    /// a permission request, a prompt or a turn end flushes them first, so nothing is reordered or stale.
    @ObservationIgnored private var chunkBuffer: [SessionUpdate] = []
    @ObservationIgnored private var chunkFlush: Task<Void, Never>?
    /// How long a live update can wait in `chunkBuffer`.
    static let flushInterval: Duration = .milliseconds(100)
    /// Live updates are waiting to be applied (tests).
    var hasBufferedUpdates: Bool { !chunkBuffer.isEmpty }

    /// `record` is one observed value, so every write re-evaluates each view that reads any of its fields
    /// (Overview's sort and filters, every card). Updates arrive many times a second; labels read "now"
    /// for anything under 5s, so writing every 4s keeps a streaming agent at "now" with few re-renders.
    private func touchActivity() {
        let now = Date()
        if now.timeIntervalSince(record.lastActivityAt) >= 4 { record.lastActivityAt = now }
    }

    /// Apply every buffered live update now, in arrival order. Called before anything that reads or adds to
    /// the transcript or the tools outside a flush (a request, a prompt, a turn end, a replay).
    public func flushChunks() {
        chunkFlush?.cancel()
        chunkFlush = nil
        guard !chunkBuffer.isEmpty else { return }
        let batch = chunkBuffer
        chunkBuffer = []
        for u in batch { applyUpdate(u) }
        touchActivity()
    }

    private func buffer(_ update: SessionUpdate) {
        chunkBuffer.append(update)
        guard chunkFlush == nil else { return }
        chunkFlush = Task { [weak self] in
            try? await Task.sleep(for: Self.flushInterval)
            guard !Task.isCancelled else { return }
            self?.flushChunks()
        }
    }

    /// Public so `dashy --bench` can stream synthetic updates into fixture sessions; the app routes them through `AgentRuntime`.
    public func handle(_ update: SessionUpdate) {
        if !isReplaying {
            switch update {
            case .agentMessageChunk, .agentThoughtChunk, .toolCall:
                // Output with no prompt of ours in flight: a wakeup firing (or a task notification).
                if inFlightPrompts == 0, !wakeups.isEmpty { flushChunks(); noteUnsolicitedOutput() }
                noteLiveOutput()
                buffer(update)
                return
            case .toolCallUpdate:
                // Tool results keep an unsolicited turn alive, but don't start one.
                if unsolicitedTurn { unsolicitedActivityAt = Date() }
                buffer(update)
                return
            default:
                if unsolicitedTurn { unsolicitedActivityAt = Date() }
            }
        }
        flushChunks()
        touchActivity()
        applyUpdate(update)
    }

    private func applyUpdate(_ update: SessionUpdate) {
        switch update {
        case .userMessageChunk(let b, let mid):
            // Only replays (session/load) echo user messages; live prompts are added locally.
            if isReplaying {
                if let img = EntryImage(block: b) { appendUserImage(img, messageId: mid) } else { appendChunk(.user, b.text ?? "", messageId: mid) }
            }
        case .agentMessageChunk(let b, let mid):
            // Replays only: live chunks went through `bufferChunk` above.
            appendChunk(.agent, b.text ?? "", messageId: mid)
        case .agentThoughtChunk(let b, let mid):
            appendChunk(.thought, b.text ?? "", messageId: mid)
        case .toolCall(let f):
            var t = tools[f.toolCallId] ?? ToolCallState(id: f.toolCallId, turn: turn)
            t.merge(f)
            if tools[f.toolCallId] == nil {
                appendEntry(TranscriptEntry(kind: .tool(f.toolCallId), turn: turn))
                appendToolOrder(f.toolCallId)
            }
            tools[f.toolCallId] = t
            toolChanged(t, edited: true)
            touch(t)
        case .toolCallUpdate(let f):
            if tools[f.toolCallId] != nil {
                // Merged in place, so appending terminal output doesn't copy the whole string each time.
                tools[f.toolCallId]!.merge(f)
                let t = tools[f.toolCallId]!
                // Output deltas carry neither content nor status: they can't change the changed files.
                toolChanged(t, edited: f.content != nil || f.status != nil)
                touch(t)
                if !isReplaying { noteWakeupTool(t) }
            } else {
                var t = ToolCallState(id: f.toolCallId, turn: turn)
                t.merge(f)
                tools[f.toolCallId] = t
                appendToolOrder(f.toolCallId)
                toolChanged(t, edited: true)
                appendEntry(TranscriptEntry(kind: .tool(f.toolCallId), turn: turn))
            }
        case .plan(let e):
            plan = e
        case .availableCommands(let c):
            availableCommands = c
        case .currentMode(let m):
            currentModeId = m
            // `record` is one observed value: skip same-value writes so Overview doesn't re-sort.
            if record.mode != m { record.mode = m }
        case .configOptions(let c):
            if !c.isEmpty { configOptions = c }
            currentModeId = modeOption?.currentString ?? currentModeId
        case .sessionInfo(let title, _):
            if let title, !title.isEmpty, !isSubagent, record.title != title { record.title = title; onRecordChange?(self) }
        case .usage(let u):
            usage = u
            // Cost only comes with a model cycle's result: the unsolicited turn is about over.
            if unsolicitedTurn, !isReplaying, u.cost != nil, !unsolicitedResultSeen {
                unsolicitedResultSeen = true
                scheduleUnsolicitedCheck(after: unsolicitedResultGrace)
            }
            // Cost lives in `usage` and `liveTurnCosts`, not `record`: a write to `record` re-renders every view
            // that reads any of its fields. Both are folded into the record when it is saved (`persistedRecord`).
            if let c = u.cost?.amount {
                var costs = liveTurnCosts ?? record.turnCosts ?? [:]
                if costs[turn] != c { costs[turn] = c; liveTurnCosts = costs }
            }
        case .notice(let severity, let title, let description):
            appendEntry(TranscriptEntry(kind: .notice(severity: severity),
                                           text: [title, description].compactMap { $0 }.joined(separator: " — "), turn: turn))
        case .compaction(let cid, let status, let error, let summary, let pre, let post):
            handleCompaction(id: cid, status: status, error: error, summary: summary, pre: pre, post: post)
        case .compactionSummaryChunk:
            break
        case .subagentSpawned(let sid, let name, let task):
            _ = child(for: sid, name: name, task: task)
        case .subagentState(let sid, let state):
            if let c = child(for: sid, name: nil, task: nil) { c.subagentState = state; syncSubagentTool(c) }
        case .subagentUpdate(let sid, let title, let description, let state, _):
            guard let c = child(for: sid, name: title, task: description) else { return }
            if let title, !title.isEmpty { c.subagentName = title; c.record.title = title }
            if let description, !description.isEmpty { c.subagentTask = description }
            if let state { c.subagentState = state }
            syncSubagentTool(c)
        case .asyncTaskSpawned(let id, let name, let taskType, let description, let canStop, let toolCallId, let outputFilePath):
            guard !id.isEmpty else { return }
            sawAsyncTasks = true
            if let i = asyncTasks.firstIndex(where: { $0.id == id }) {
                if let name { asyncTasks[i].name = name }
                if let description { asyncTasks[i].description = description }
                if let taskType { asyncTasks[i].taskType = taskType }
                asyncTasks[i].canStop = canStop
                asyncTasks[i].toolCallId = toolCallId ?? asyncTasks[i].toolCallId
                asyncTasks[i].outputFilePath = outputFilePath ?? asyncTasks[i].outputFilePath
            } else {
                var t = AsyncTask(id: id, name: name, taskType: taskType ?? "task", description: description,
                                  canStop: canStop, toolCallId: toolCallId)
                t.outputFilePath = outputFilePath
                asyncTasks.append(t)
            }
        case .asyncTaskProgress(let id, let name, let description, let outputFilePath):
            guard let i = asyncTasks.firstIndex(where: { $0.id == id }) else { return }
            if let name { asyncTasks[i].name = name }
            if let description { asyncTasks[i].description = description }
            if let outputFilePath { asyncTasks[i].outputFilePath = outputFilePath }
        case .asyncTaskState(let id, let state, let summary, let outputFilePath):
            guard !id.isEmpty else { return }
            sawAsyncTasks = true
            if !asyncTasks.contains(where: { $0.id == id }) { asyncTasks.append(AsyncTask(id: id, name: nil, taskType: "task", description: nil, canStop: false, toolCallId: nil)) }
            if let i = asyncTasks.firstIndex(where: { $0.id == id }) {
                if let outputFilePath { asyncTasks[i].outputFilePath = outputFilePath }
                if asyncTasks[i].isLive, !(state == "running" || state == "paused") { asyncTasks[i].endedAt = Date() }
                asyncTasks[i].state = state
                asyncTasks[i].summary = summary
                if !asyncTasks[i].isLive { asyncTasks[i].stopping = false }
            }
        case .unknown:
            break
        }
    }

    /// The subagent with this sessionId, created on first sight.
    @discardableResult
    func child(for sid: String, name: String?, task: String?) -> AgentSession? {
        guard !sid.isEmpty, sid != record.sessionId else { return nil }
        if let existing = children.first(where: { $0.sessionId == sid }) { return existing }
        // Resuming a finished subagent (a SendMessage to it) opens a new generation under the id
        // `<agent>:generation:N`. It is the same subagent: keep its row and thread, and follow the new id.
        let base = Self.subagentBaseId(sid)
        if let existing = children.first(where: { Self.subagentBaseId($0.sessionId ?? "") == base }) {
            existing.record.sessionId = sid
            existing.subagentState = "running"
            if let name, !name.isEmpty { existing.subagentName = name }
            if let task, !task.isEmpty { existing.subagentTask = task }
            runtime?.register(existing)
            syncSubagentTool(existing)
            return existing
        }
        let c = AgentSession(subagentOf: self, sessionId: sid, name: name, task: task)
        subagentRows[c.id] = sid
        c.onPending = { [weak self] s, p in self?.onPending?(s, p) }
        children.append(c)
        runtime?.register(c)
        announceSubagent(c)
        return c
    }

    /// The id a child was first seen under, which names its row in this thread (its session id changes on a resume).
    private var subagentRows: [UUID: String] = [:]

    /// The subagent's own id without the `:generation:N` suffix the adapter adds for each resume.
    static func subagentBaseId(_ sid: String) -> String {
        sid.range(of: ":generation:").map { String(sid[..<$0.lowerBound]) } ?? sid
    }

    /// The adapter sends no `tool_call` for the Agent tool on the parent's session, only `subagent_*` updates,
    /// so the parent's thread would show nothing when a subagent starts. Add a tool row for it here (unless
    /// the adapter did send one), and keep its status in step with the child's.
    private func announceSubagent(_ c: AgentSession) {
        guard let sid = c.sessionId else { return }
        let task = c.subagentTask ?? ""
        let hasReal = tools.values.contains {
            ($0.toolName == "Agent" || $0.toolName == "Task") && !$0.id.hasPrefix("subagent-")
                && ($0.rawInput?["prompt"]?.stringValue).map { !task.isEmpty && ($0 == task || $0.hasPrefix(task) || task.hasPrefix($0)) } == true
        }
        guard !hasReal else { return }
        let id = "subagent-\(sid)"
        var t = ToolCallState(id: id, title: c.subagentLabel, kind: .think, status: .inProgress, turn: turn)
        t.toolName = "Agent"
        tools[id] = t
        appendToolOrder(id)
        toolChanged(t, edited: false)
        appendEntry(TranscriptEntry(kind: .tool(id), turn: turn))
    }

    /// Mirror a subagent's label and state onto its row in this thread.
    private func syncSubagentTool(_ c: AgentSession) {
        guard let sid = subagentRows[c.id] ?? c.sessionId, var t = tools["subagent-\(sid)"] else { return }
        t.title = c.subagentLabel
        switch c.subagentState {
        case "running", nil: t.status = .inProgress; t.finishedAt = nil
        case "failed", "error": t.status = .failed
        default: t.status = .completed
        }
        let justFinished = (t.status == .completed || t.status == .failed) && t.finishedAt == nil
        if justFinished { t.finishedAt = Date() }
        tools[t.id] = t
        toolChanged(t, edited: false)
        // A replay (session/load) delivers every past subagent update at once, so the divider would land
        // at the end of the thread with a 0s time. Only live completions get one.
        if justFinished, !isReplaying { announceSubagentDone(c, tool: t) }
    }

    /// A divider in the thread at the point a subagent finished, since its row sits where it started and
    /// scrolls away. Its id carries the child's id so the row can open it.
    private func announceSubagentDone(_ c: AgentSession, tool t: ToolCallState) {
        let secs = Int((t.finishedAt ?? Date()).timeIntervalSince(t.startedAt))
        let took = secs < 60 ? "\(secs)s" : "\(secs / 60)m \(secs % 60)s"
        let failed = t.status == .failed
        appendEntry(TranscriptEntry(id: "subagent-done-\(c.id.uuidString)",
                                    kind: .notice(severity: failed ? "subagent-failed" : "subagent-done"),
                                    text: "\(c.subagentLabel) \(failed ? "failed" : "finished") · \(took)", turn: turn))
    }

    /// Ids of user messages sent while a turn was running. The adapter holds them until that turn ends, so
    /// they stay at the end of the transcript and the running turn's output goes in before them.
    private var queuedUserIds: [String] = [] { didSet { if queuedUserIds.isEmpty { queuedPrompts = [:] } } }
    /// What each queued message sent, kept so an interrupt can resend it.
    private var queuedPrompts: [String: [ContentBlock]] = [:]

    private var tailIndex: Int? {
        var i = entries.count
        while i > 0, queuedUserIds.contains(entries[i - 1].id) { i -= 1 }
        return i
    }

    func appendEntry(_ e: TranscriptEntry) {
        if queuedUserIds.isEmpty { entries.append(e) } else { entries.insert(e, at: tailIndex ?? entries.count) }
    }

    private func appendUserImage(_ img: EntryImage, messageId: String?) {
        if let i = tailIndex.map({ $0 - 1 }), i >= 0, entries[i].kind == .user,
           messageId == nil || entries[i].messageId == nil || entries[i].messageId == messageId
        {
            entries[i].images.append(img)
        } else {
            appendEntry(TranscriptEntry(kind: .user, messageId: messageId, turn: turn, images: [img]))
        }
    }

    private func appendChunk(_ kind: TranscriptEntry.Kind, _ text: String, messageId: String?) {
        guard !text.isEmpty else { return }
        if let i = tailIndex.map({ $0 - 1 }), i >= 0, entries[i].kind == kind,
           messageId == nil || entries[i].messageId == nil || entries[i].messageId == messageId
        {
            entries[i].text += text
            if entries[i].messageId == nil { entries[i].messageId = messageId }
        } else {
            appendEntry(TranscriptEntry(kind: kind, text: text, messageId: messageId, turn: turn))
        }
    }

    /// Every pane in the same project reads `touched` (overlap warnings), and tool updates come many times a
    /// second, so a path's stamp is only moved when it is new or older than this. Overlaps look 30 minutes back.
    static let touchResolution: TimeInterval = 30

    func touch(_ t: ToolCallState, now: Date = Date()) {
        for p in t.paths {
            if let d = touched[p], now.timeIntervalSince(d) < Self.touchResolution { continue }
            touched[p] = now
        }
    }

    func updateAgentTerminal(_ s: TerminalSnapshot) {
        agentTerminals[s.id] = s
    }

    // MARK: Session-log preview

    /// True while the transcript comes from the session log rather than a running adapter.
    public private(set) var isPreview = false

    /// Show a session-log transcript for an agent that isn't running. Replaced by the real replay on start.
    public func applyPreview(_ p: SessionPreview) {
        guard status == .notStarted || status == .stopped, entries.isEmpty || isPreview else { return }
        replaceTranscript(with: p)
        isPreview = true
    }

    /// Rebuild the transcript from a session-log preview, whatever the agent's state.
    private func replaceTranscript(with p: SessionPreview) {
        resetTranscript()
        let lastActivity = record.lastActivityAt
        isReplaying = true
        for u in p.updates { handle(u) }
        isReplaying = false
        splitSummaryMessages()
        // A preview isn't activity: keep ordering by when the agent actually last did something.
        record.lastActivityAt = p.lastActivity.map { max($0, lastActivity) } ?? lastActivity
        // Tools that never got a result in the log aren't running now.
        for (id, t) in tools where t.isRunning { tools[id]?.status = .completed }
        rebuildToolIndex()
        turn = max(turn, p.turns)
        if (record.title == "New agent" || record.title.isEmpty), let t = p.title { record.title = t }
    }

    /// What was on screen when a replay began (see `beginReplay`).
    struct ReplaySaved {
        var entries: [TranscriptEntry]
        var tools: [String: ToolCallState]
        var toolOrder: [String]
        var wasPreview: Bool
    }

    /// Get ready for `session/load`, which replays the whole history. Whatever is on screen moves to the
    /// backdrop first: the log preview, or the live transcript of an agent that is restarted or reloaded
    /// after an adapter crash. Without that the replay would be added to it and every message would show twice.
    func beginReplay() -> ReplaySaved {
        flushChunks()
        let saved = ReplaySaved(entries: entries, tools: tools, toolOrder: toolOrder, wasPreview: isPreview)
        if !saved.entries.isEmpty || isPreview {
            resetTranscript()
            replayBackdrop = (entries: saved.entries, tools: saved.tools)
        }
        isReplaying = true
        return saved
    }

    /// The replay is over. When it failed, what was on screen comes back; otherwise only an error at the very
    /// end of a live transcript is kept (why the turn was interrupted), since the log doesn't have it.
    func endReplay(_ saved: ReplaySaved, failed: Bool) {
        isReplaying = false
        if failed {
            guard !saved.entries.isEmpty else { return }
            resetTranscript()
            entries = saved.entries
            tools = saved.tools
            toolOrder = saved.toolOrder
            rebuildToolIndex()
            isPreview = saved.wasPreview
            return
        }
        splitSummaryMessages()
        if !saved.wasPreview, let last = saved.entries.last, last.kind == .error { entries.append(last) }
    }

    private func resetTranscript() {
        chunkFlush?.cancel()
        chunkFlush = nil
        chunkBuffer = []
        queuedUserIds = []
        entries = []
        tools = [:]
        toolOrder = []
        rebuildToolIndex()
        plan = []
        asyncTasks = []
        sawAsyncTasks = false
        isPreview = false
    }

    // MARK: Fixtures

    /// Build a session from canned updates (previews, snapshot tests).
    public static func fixture(record: AgentRecord, updates: [SessionUpdate], prompts: [String] = [],
                               working: Bool = false, unread: Bool = false) -> AgentSession
    {
        let s = AgentSession(record: record)
        s.status = .ready
        for p in prompts {
            s.turn += 1
            s.entries.append(TranscriptEntry(kind: .user, text: p, turn: s.turn))
        }
        s.buildingFixture = true
        for u in updates { s.handle(u) }
        s.buildingFixture = false
        s.flushChunks()
        s.refreshCardText()
        s.record.lastActivityAt = record.lastActivityAt
        if working { s.inFlightPrompts = 1; s.turnStartedAt = Date().addingTimeInterval(-192) }
        s.unread = unread
        return s
    }

    /// Attach a fake pending request (fixtures only; never resolved by an agent).
    public func addFixturePending(_ kind: PendingRequest.Kind, toolCallId: String? = nil) {
        pending.append(PendingRequest(kind: kind, toolCallId: toolCallId))
    }

    /// Add a "Summarize from here" summary at the end of the transcript (fixtures only).
    public func addFixtureSummary(_ text: String, pending: Bool) {
        entries.append(TranscriptEntry(kind: .summary, text: text, turn: turn))
        record.pendingSummary = pending ? text : nil
    }

    /// Append a transcript entry (fixtures and tests only).
    public func addFixtureEntry(_ e: TranscriptEntry) { entries.append(e) }

    public func setFixtureStatus(_ s: ConnectionStatus) { status = s }
}
