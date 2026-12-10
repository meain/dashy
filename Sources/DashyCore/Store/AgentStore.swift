import Foundation
import Observation

public struct Overlap: Sendable, Hashable, Identifiable {
    public var otherAgent: UUID
    public var otherTitle: String
    public var path: String
    public var date: Date
    public var id: String { "\(otherAgent)-\(path)" }
}

public struct NewAgentRequest: Sendable {
    public var prompt: String
    public var projectPath: String
    public var isolation: Isolation
    /// The provider to run on (`ProviderID` raw value). Nil = the default provider in Settings.
    public var provider: String?
    public var mode: String?
    public var model: String?
    public var effort: String?
    public var resumeSessionId: String?
    public var title: String?
    /// Create the card with the prompt stored but don't start the agent.
    public var planOnly: Bool
    /// Full first message including attachments, and the text shown in the transcript. Replaces `prompt` when sending.
    public var blocks: [ContentBlock]?
    public var display: String?
    /// Caps stamped on the new agent's record (a schedule's per-run limit, or `new --budget`).
    public var budget: AgentBudget?
    /// With `planOnly`: the planned agent starts by itself at this time (PlannedStart.swift).
    public var startAt: Date?
    /// Card tag set at creation (same value `set_tag` would set).
    public var tag: String?

    public init(prompt: String, projectPath: String, isolation: Isolation = .sameDirectory, mode: String? = nil,
                model: String? = nil, effort: String? = nil, resumeSessionId: String? = nil, title: String? = nil,
                planOnly: Bool = false, blocks: [ContentBlock]? = nil, display: String? = nil, budget: AgentBudget? = nil,
                startAt: Date? = nil, tag: String? = nil, provider: String? = nil)
    {
        self.provider = provider
        self.tag = tag
        self.budget = budget
        self.startAt = startAt
        self.planOnly = planOnly
        self.blocks = blocks
        self.display = display
        self.prompt = prompt
        self.projectPath = projectPath
        self.isolation = isolation
        self.mode = mode
        self.model = model
        self.effort = effort
        self.resumeSessionId = resumeSessionId
        self.title = title
    }
}

@MainActor
@Observable
public final class AgentStore {
    public internal(set) var agents: [AgentSession] = []
    /// Live sessions of versions that aren't on screen, by card and version: a version keeps running when another is
    /// shown. Held strongly, since the runtime only keeps weak references to sessions. The card's own session (the one in
    /// `agents`) is not in here.
    public internal(set) var versionSessions: [UUID: [String: AgentSession]] = [:]
    /// Another session of a card took its place on screen (the old one, the new one).
    @ObservationIgnored public var onForegroundSwap: ((AgentSession, AgentSession) -> Void)?
    public private(set) var archived: [AgentRecord] = []
    public var selectedId: UUID?
    public var comments: [ReviewComment] = [] { didSet { scheduleSave() } }
    public var reviewMarks: [ReviewMark] = [] { didSet { scheduleSave() } }
    public var fileMarks: [FileMark] = [] { didSet { fileMarkIndex = nil; scheduleSave() } }
    /// `fileMarks` by key, rebuilt on the first lookup after a change (the review asks per file on every render).
    @ObservationIgnored private var fileMarkIndex: FileMarkIndex?
    public var recentProjects: [String] = []
    public var settings = AppSettings() { didSet { ProjectIndex.roots = settings.projectRootPaths; scheduleSave() } }
    public var schedules: [Schedule] = [] { didSet { scheduleSave() } }
    public var lastError: String?
    /// Titles and states looked up for links, by URL.
    public var linkMeta: [String: LinkMeta] = [:] { didSet { scheduleSave() } }
    public var pinnedLinks: Set<String> = [] { didSet { scheduleSave() } }
    public var hiddenLinks: Set<String> = [] { didSet { scheduleSave() } }
    /// What background agents posted for the user to read later (see Board.swift).
    public var board: [BoardEntry] = [] { didSet { boardChanged(from: oldValue) } }
    /// Agents that were sent a board reply and haven't answered it with `board_reply` yet, by entry id.
    @ObservationIgnored var boardWakes: [UUID: UUID] = [:]
    var linkQueue: [String] = []
    var linkInflight: Set<String> = []

    @ObservationIgnored private let persistence: Persistence?
    /// One file per board entry, in a `board` folder next to `state.json`. Nil without persistence.
    @ObservationIgnored let boardFiles: BoardFiles?
    /// Entries `pruneBoard` is about to drop that should be archived on disk, not deleted.
    @ObservationIgnored var boardToArchive: Set<UUID> = []
    /// True while `board` is being filled from disk, so the load isn't written straight back.
    @ObservationIgnored var boardLoading = false
    @ObservationIgnored private var restoring = false
    /// One adapter process per provider, started on first use. A crash of one never touches the others.
    @ObservationIgnored private var runtimes: [ProviderID: AgentRuntime] = [:]
    @ObservationIgnored private var hostTasks: [ProviderID: Task<AgentRuntime, Error>] = [:]
    @ObservationIgnored private var commandProbes: [String: (commands: [AvailableCommand], at: Date)] = [:]
    @ObservationIgnored private var commandProbeTasks: [String: Task<[AvailableCommand]?, Never>] = [:]
    @ObservationIgnored private var hostCrashes: [ProviderID: [Date]] = [:]
    @ObservationIgnored var schedulerTask: Task<Void, Never>?
    @ObservationIgnored var idleCompactionTask: Task<Void, Never>?
    @ObservationIgnored var snoozeTask: Task<Void, Never>?
    /// App hooks (notifications, dock badge).
    @ObservationIgnored public var onPending: ((AgentSession, PendingRequest) -> Void)?
    @ObservationIgnored public var onTurnEnd: ((AgentSession, StopReason) -> Void)?
    /// A message is about to be sent to an agent from the app (composer, card, CLI).
    @ObservationIgnored public var onUserSend: ((AgentSession) -> Void)?
    /// An agent asked (`archive_when_done`) to be archived once its turn ends.
    @ObservationIgnored public var onArchiveWhenDone: ((AgentSession) -> Void)?

    public init(persistence: Persistence? = Persistence()) {
        self.persistence = persistence
        boardFiles = persistence.map { BoardFiles(directory: $0.url.deletingLastPathComponent().appendingPathComponent("board", isDirectory: true)) }
        activity = ActivityLog(file: persistence.map { $0.url.deletingLastPathComponent().appendingPathComponent("activity.jsonl") })
    }

    /// When each agent worked or waited on you (the Timeline tab).
    @ObservationIgnored public let activity: ActivityLog

    /// Note every agent's state in the activity log. The app calls it inside observation tracking, so it runs
    /// again whenever a state changes.
    public func recordActivity(at now: Date = Date()) {
        let roots = agents.filter { !$0.isSubagent }
        for a in roots { activity.record(a.id, title: a.title, kind: ActivityKind(a.state), at: now) }
        activity.retain(only: Set(roots.map(\.id)), at: now)
    }

    // MARK: Loading

    /// Restore agents from disk. Sessions start lazily (on selection or send) via `ensureStarted`.
    public func restore() {
        guard let p = persistence else { return }
        restoring = true
        let s = p.load()
        // Agents that couldn't be read are gone from this session; say so, and where the file was kept.
        if let problem = p.loadProblem { lastError = problem }
        settings = s.settings
        schedules = s.schedules ?? []
        comments = s.comments
        reviewMarks = s.reviewMarks
        fileMarks = s.fileMarks ?? []
        recentProjects = s.recentProjects
        linkMeta = s.linkMeta ?? [:]
        pinnedLinks = Set(s.pinnedLinks ?? [])
        hiddenLinks = Set(s.hiddenLinks ?? [])
        boardLoading = true
        board = boardFiles?.loadAll() ?? []
        boardLoading = false
        pruneBoard()
        // Archives from before snapshots were pruned on archive shrink on the next save.
        archived = s.agents.filter(\.archived).map { r in
            var r = r
            r.pruneTurnSnapshots(keepLast: 0)
            return r
        }
        agents = s.agents.filter { !$0.archived }.map { r in
            var r = r
            r.pruneTurnSnapshots()
            // The turns a queued message waited on were cut short by the quit: keep it, but don't send it by itself.
            if r.afterFree != nil { r.afterFree?.held = true }
            return makeSession(r)
        }
        restoring = false
        settleWelcome()
        repairLeakedForkTitles()
        linkLegacyForks()
        watchQueue()
        loadPreviews()
    }

    /// An install that upgraded from before the welcome card existed already has its own things: it never sees the
    /// card. Only a fresh install (nothing restored, flag unset) does.
    public func settleWelcome() {
        guard settings.welcomeDismissed == nil else { return }
        if !agents.isEmpty || !archived.isEmpty || !schedules.isEmpty || !board.isEmpty { settings.welcomeDismissed = true }
    }

    /// Hide the welcome card for good ("Not now", or the tour started).
    public func dismissWelcome() {
        guard settings.welcomeDismissed != true else { return }
        settings.welcomeDismissed = true
    }

    /// Cards the adapter renamed "X (fork)" once per fork get their own title back, from the first version.
    public func repairLeakedForkTitles() {
        var changed = false
        for a in agents where !a.isSubagent {
            if let t = a.record.titleWithoutLeakedForkSuffixes() { a.record.title = t; changed = true }
        }
        if changed { save() }
    }

    /// Cards forked before forks recorded their parent: one titled "Fork of X" (or "X (fork)") in the same project as
    /// exactly one older card titled X is linked to it, so the parent's Versions lists it. Anything unclear is left alone.
    public func linkLegacyForks() {
        var changed = false
        for a in agents where a.record.forkedFrom == nil && !a.isSubagent {
            let title = a.record.title
            let parentTitle: String
            if title.hasPrefix("Fork of ") { parentTitle = String(title.dropFirst("Fork of ".count)) }
            else if title.hasSuffix(" (fork)") { parentTitle = String(title.dropLast(" (fork)".count)) }
            else { continue }
            let parents = agents.filter {
                $0.id != a.id && !$0.isSubagent && $0.record.title == parentTitle
                    && $0.record.projectPath == a.record.projectPath && $0.record.createdAt <= a.record.createdAt
            }
            guard parents.count == 1 else { continue }
            a.record.forkedFrom = ForkOrigin(agentId: parents[0].id, title: parentTitle)
            changed = true
        }
        if changed { save() }
    }

    /// Fill not-started agents' transcripts from Claude Code's session logs, off the main thread.
    public func loadPreviews() { loadPreviews(for: agents) }

    /// The same for some agents only (an unarchived one).
    func loadPreviews(for list: [AgentSession]) {
        for a in list where a.status == .notStarted && a.features.sessionLog {
            guard let sid = a.sessionId else { continue }
            let cwd = a.record.cwd
            Task.detached(priority: .utility) {
                guard let p = SessionLog.preview(sessionId: sid, cwd: cwd) else { return }
                await MainActor.run { a.applyPreview(p) }
            }
        }
    }

    public func save(immediately: Bool = false) {
        guard let p = persistence, !restoring else { return }
        var s = PersistedState()
        s.agents = agents.map(\.persistedRecord) + archived
        s.comments = comments
        s.reviewMarks = reviewMarks
        s.fileMarks = fileMarks
        s.recentProjects = recentProjects
        s.settings = settings
        s.schedules = schedules
        s.linkMeta = linkMeta.isEmpty ? nil : linkMeta
        s.pinnedLinks = pinnedLinks.isEmpty ? nil : pinnedLinks.sorted()
        s.hiddenLinks = hiddenLinks.isEmpty ? nil : hiddenLinks.sorted()
        p.save(s, immediately: immediately)
    }

    private func scheduleSave() { save() }

    /// Insert pre-built sessions (fixtures, previews).
    public func load(fixtures: [AgentSession], archived: [AgentRecord]? = nil) {
        agents = fixtures
        for a in fixtures { wire(a) }
        if let archived { self.archived = archived }
        watchQueue()
    }

    // MARK: Lookup and ordering

    public func agent(_ id: UUID?) -> AgentSession? {
        guard let id else { return nil }
        return agents.first { $0.id == id }
    }

    public var selected: AgentSession? { agent(selectedId) }

    /// Agents in the order you arranged them. State changes never reshuffle this.
    public var ordered: [AgentSession] { agents }

    /// Move an agent to sit just before another (or to the end when `target` is nil).
    public func moveAgent(_ id: UUID, before target: UUID?) {
        guard id != target, let from = agents.firstIndex(where: { $0.id == id }) else { return }
        let moved = agents.remove(at: from)
        let to = target.flatMap { t in agents.firstIndex { $0.id == t } } ?? agents.count
        agents.insert(moved, at: to)
        save()
    }

    /// How Overview lays out the active agents. `manual` is the drag-arranged order.
    public enum Sort: String, CaseIterable, Identifiable, Sendable {
        case manual = "Manual", status = "Status", updated = "Last updated", newest = "Newest"
        case project = "Project", name = "Name"
        public var id: String { rawValue }
    }

    /// `agents` in the given order. Every sort is stable, so ties keep the manual order.
    public func sorted(_ list: [AgentSession], by sort: Sort) -> [AgentSession] {
        func text(_ a: String, _ b: String, tie: Bool) -> Bool {
            let c = a.localizedCaseInsensitiveCompare(b)
            return c == .orderedSame ? tie : c == .orderedAscending
        }
        let indexed = Array(list.enumerated())
        let ordered: [(offset: Int, element: AgentSession)]
        switch sort {
        case .manual: return list
        case .status:
            ordered = indexed.sorted { $0.element.state == $1.element.state ? $0.offset < $1.offset : $0.element.state < $1.element.state }
        case .updated:
            ordered = indexed.sorted {
                let (a, b) = ($0.element.record.lastActivityAt, $1.element.record.lastActivityAt)
                return a == b ? $0.offset < $1.offset : a > b
            }
        case .newest:
            ordered = indexed.sorted {
                let (a, b) = ($0.element.record.createdAt, $1.element.record.createdAt)
                return a == b ? $0.offset < $1.offset : a > b
            }
        case .project:
            ordered = indexed.sorted { text($0.element.record.projectName, $1.element.record.projectName, tie: $0.offset < $1.offset) }
        case .name:
            ordered = indexed.sorted { text($0.element.record.title, $1.element.record.title, tie: $0.offset < $1.offset) }
        }
        return ordered.map(\.element)
    }

    /// One titled run of cards in a grouped sort.
    public struct SortSection: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let agents: [AgentSession]
    }

    /// Whether `sort` lays Overview out in titled sections.
    public static func groups(_ sort: Sort) -> Bool { sort == .project || sort == .status }

    /// `list` (already in `sort` order) cut into the sections of a grouped sort: Project by project, Status by
    /// `Group`. Empty for any other sort. Each section keeps the order it had in `list`.
    public func sections(_ list: [AgentSession], by sort: Sort) -> [SortSection] {
        switch sort {
        case .status:
            return Group.allCases.compactMap { g in
                let items = list.filter { AgentStore.group(for: $0.state) == g }
                return items.isEmpty ? nil : SortSection(id: "status:\(g.rawValue)", title: g.rawValue, agents: items)
            }
        case .project:
            var order: [String] = []
            var byPath: [String: [AgentSession]] = [:]
            for a in list {
                let key = a.record.projectPath
                if byPath[key] == nil { order.append(key) }
                byPath[key, default: []].append(a)
            }
            // Two repos with the same folder name get their parent folder too, so the headers differ.
            var names: [String: Int] = [:]
            for k in order { names[byPath[k]![0].record.projectName, default: 0] += 1 }
            return order.map { k in
                let first = byPath[k]![0].record
                var title = first.projectName
                if names[title, default: 0] > 1 {
                    title += " (\(((k as NSString).deletingLastPathComponent as NSString).lastPathComponent))"
                }
                return SortSection(id: "project:\(k)", title: title, agents: byPath[k]!)
            }
        default:
            return []
        }
    }

    public enum Group: String, CaseIterable, Identifiable, Sendable {
        case needsYou = "Needs you", working = "Working", idle = "Idle"
        public var id: String { rawValue }
    }

    public static func group(for s: AgentState) -> Group {
        switch s {
        case .needsYou, .error: return .needsYou
        case .working, .connecting: return .working
        case .unread, .background, .idle: return .idle
        }
    }

    public var grouped: [(Group, [AgentSession])] {
        // One pass: read each agent's state once instead of once per group.
        var buckets: [Group: [AgentSession]] = [:]
        for a in ordered { buckets[AgentStore.group(for: a.state), default: []].append(a) }
        return Group.allCases.compactMap { g in
            buckets[g].map { (g, $0) }
        }
    }

    public var needsYouCount: Int { agents.filter { $0.state == .needsYou }.count }

    /// Pending requests across all agents, oldest first.
    public var allPending: [(AgentSession, PendingRequest)] {
        agents.flatMap(\.allPending).sorted { $0.1.createdAt < $1.1.createdAt }
    }

    /// ⌘J: the next agent waiting on you after the current selection.
    public func nextNeedingAttention() -> AgentSession? {
        let waiting = ordered.filter { $0.state == .needsYou }
        guard !waiting.isEmpty else { return nil }
        if let cur = selectedId, let i = waiting.firstIndex(where: { $0.id == cur }) {
            return waiting[(i + 1) % waiting.count]
        }
        return waiting.first
    }

    /// All agents, archived included (the toolbar total).
    public var totalAgentCount: Int { agents.count + archived.count }

    /// Files this agent touched that another agent in the same repo touched within `window`.
    public func overlaps(for a: AgentSession, window: TimeInterval = 30 * 60) -> [Overlap] {
        let cutoff = Date().addingTimeInterval(-window)
        let mine = a.touched.filter { $0.value >= cutoff }
        guard !mine.isEmpty else { return [] }
        func rel(_ s: AgentSession, _ p: String) -> String {
            for base in [s.record.cwd, s.record.projectPath] where p.hasPrefix(base + "/") { return String(p.dropFirst(base.count + 1)) }
            return p
        }
        let myRel = Dictionary(mine.map { (rel(a, $0.key), $0.value) }, uniquingKeysWith: max)
        var result: [Overlap] = []
        for other in agents where other.id != a.id && other.record.projectPath == a.record.projectPath {
            for (p, d) in other.touched where d >= cutoff {
                let r = rel(other, p)
                if myRel[r] != nil { result.append(Overlap(otherAgent: other.id, otherTitle: other.title, path: r, date: d)) }
            }
        }
        return result.sorted { $0.date > $1.date }
    }

    // MARK: Creating

    /// The agent, live or archived, whose session is `sessionId`. Resuming that session as a second agent would
    /// route both agents' traffic to whichever registered last, so it is refused.
    public func agentUsingSession(_ sessionId: String) -> (record: AgentRecord, archived: Bool)? {
        if let s = agents.first(where: { $0.record.sessionId == sessionId }) { return (s.record, false) }
        if let r = archived.first(where: { $0.sessionId == sessionId }) { return (r, true) }
        return nil
    }

    /// Why `sessionId` can't be resumed as a new agent, or nil when it is free.
    public func resumeConflict(_ sessionId: String) -> String? {
        guard let (r, isArchived) = agentUsingSession(sessionId) else { return nil }
        let short = r.id.uuidString.prefix(8)
        return isArchived
            ? "Session \(sessionId) belongs to the archived agent \"\(r.title)\" (\(short)). Unarchive it to continue that chat."
            : "Session \(sessionId) is already open in \"\(r.title)\" (\(short)). Fork that agent to get a second one on the same history."
    }

    @discardableResult
    public func create(_ req: NewAgentRequest, keepSelection: Bool = false,
                       onCreated: (@MainActor (AgentSession) -> Void)? = nil) async -> AgentSession? {
        if let sid = req.resumeSessionId, let why = resumeConflict(sid) {
            lastError = why
            return nil
        }
        let providerId = req.provider.map(ProviderID.resolve) ?? settings.defaultProviderID
        guard settings.provider(providerId) != nil, settings.isEnabled(providerId) else {
            lastError = "\(providerId.rawValue) isn't set up. Turn it on in Settings › Providers."
            return nil
        }
        let defaults = settings.defaults(for: providerId)
        let project = (req.projectPath as NSString).standardizingPath
        var cwd = project
        var workspaceName: String?
        // A planned agent makes its workspace when it starts (`startPlanned`), so check now that it can.
        let deferIsolation = req.planOnly && req.isolation != .sameDirectory
        do {
            if deferIsolation {
                guard await VCSDetector.detected(project) != nil else {
                    throw ShellError(command: "detect", status: 1, stderr: "\(project) is not a jj or git repository")
                }
            } else {
                switch req.isolation {
                case .sameDirectory: break
                case .jjWorkspace, .gitWorktree:
                    var hint = req.title ?? req.prompt
                    if settings.aiNamesEnabled, !req.prompt.isEmpty, let named = await Summarizer.workspaceName(for: req.prompt) { hint = named }
                    let (path, name) = try await createIsolation(req.isolation, project: project, hint: hint)
                    cwd = path
                    workspaceName = name
                }
            }
        } catch {
            lastError = "Couldn't create \(req.isolation.label.lowercased()): \(error)"
            return nil
        }
        var record = AgentRecord(title: req.title ?? "New agent", cwd: cwd, projectPath: project,
                                 isolation: deferIsolation ? .sameDirectory : req.isolation,
                                 workspaceName: workspaceName, model: req.model ?? defaults.model,
                                 mode: req.mode ?? defaults.mode)
        record.provider = providerId.stored
        record.sessionId = req.resumeSessionId
        if let b = req.budget, !b.isEmpty { record.budget = b }
        if let t = req.tag?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { record.tag = t }
        if req.planOnly {
            record.plannedPrompt = req.prompt
            record.plannedEffort = req.effort
            if deferIsolation { record.plannedIsolation = req.isolation }
            if req.title == nil { record.title = String(req.prompt.split(separator: "\n").first?.prefix(60) ?? "Planned agent") }
        }
        if settings.focusAll == true { record.focus = true }
        let s = makeSession(record)
        agents.append(s)
        onCreated?(s)
        // A background start (remote, schedule, quick start) leaves the highlight alone from the beginning.
        // Moving it back after the ACP connection is up would rebuild the right pane and move keyboard focus.
        if !keepSelection || selectedId == nil { selectedId = s.id }
        rememberProject(project)
        save()
        if req.planOnly, let at = req.startAt { setStartTime(s, at: at) }
        if !req.planOnly {
            await start(s, initialPrompt: req.prompt.isEmpty ? nil : req.prompt, blocks: req.blocks, display: req.display,
                        effort: req.effort)
        }
        // A session that couldn't be resumed leaves nothing to keep: the agent never had a conversation of its
        // own, so drop it rather than leave an errored "New agent" behind.
        if let sid = req.resumeSessionId, !req.planOnly, s.status != .ready {
            let why: String
            if case .failed(let m) = s.status { why = m } else { why = lastError ?? "the session didn't load" }
            agents.removeAll { $0.id == s.id }
            if selectedId == s.id { selectedId = agents.first?.id }
            save()
            lastError = "Couldn't resume \(sid): \(why)"
            return nil
        }
        return s
    }

    /// Start a planned agent and send its stored prompt. `mode` overrides the agent's own mode, e.g. "plan" to only plan first.
    public func startPlanned(_ s: AgentSession, mode: String? = nil) {
        guard let prompt = s.record.plannedPrompt, s.status == .notStarted || s.status == .stopped,
              !starting.contains(s.id) else { return }
        if let mode { s.record.mode = mode }
        let effort = s.record.plannedEffort
        s.record.plannedPrompt = nil
        s.record.plannedEffort = nil
        // Started by hand while it was queued or waiting for its time: it leaves the queue and the clock.
        s.record.afterFree = nil
        s.record.plannedStartAt = nil
        if s.record.isSnoozed { wake(s.id) }
        guard let iso = s.record.plannedIsolation else {
            Task { await start(s, initialPrompt: prompt, effort: effort) }
            return
        }
        // The workspace is made now, from where the repo is today. A failure puts the plan back.
        starting.insert(s.id)
        Task {
            do {
                var hint = s.record.title
                if settings.aiNamesEnabled, let named = await Summarizer.workspaceName(for: prompt) { hint = named }
                let (path, name) = try await createIsolation(iso, project: s.record.projectPath, hint: hint)
                s.record.cwd = path
                s.record.isolation = iso
                s.record.workspaceName = name
                s.record.plannedIsolation = nil
                save()
                starting.remove(s.id)
                await start(s, initialPrompt: prompt, effort: effort)
            } catch {
                starting.remove(s.id)
                lastError = "Couldn't create \(iso.label.lowercased()): \(error)"
                s.record.plannedPrompt = prompt
                s.record.plannedEffort = effort
                save()
            }
        }
    }

    /// Change what a planned agent that hasn't started will run: only the values passed are touched. A blank
    /// prompt or title is ignored, and "default" for effort clears it. Project and isolation can't change here.
    public func updatePlanned(_ s: AgentSession, title: String? = nil, prompt: String? = nil, model: String? = nil,
                              mode: String? = nil, effort: String? = nil) {
        guard s.record.plannedPrompt != nil, s.status != .ready else { return }
        if let prompt {
            let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { s.record.plannedPrompt = trimmed }
        }
        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { s.record.title = String(trimmed.prefix(200)) }
        }
        if let model { s.record.model = model }
        if let mode { s.record.mode = mode }
        if let effort { s.record.plannedEffort = effort == "default" ? nil : effort }
        save()
    }

    /// Called when a message couldn't be delivered (the agent failed to start), so the UI can restore the draft.
    @ObservationIgnored public var onSendFailed: ((AgentSession, String) -> Void)?
    /// An agent asked for a notification (title, body, level info|warn|error). The app posts it.
    @ObservationIgnored public var onNotify: ((AgentSession, String, String, String) -> Void)?
    /// A scheduled run failed or was skipped (schedule id, the agent it concerns if any, title, body). The app posts it.
    @ObservationIgnored public var onScheduleAlert: ((UUID, AgentSession?, String, String) -> Void)?
    /// An agent asked the UI to show something: "agent", "thread", "widgets", "files" or "review".
    @ObservationIgnored public var onOpen: ((AgentSession, String) -> Void)?
    /// An agent asked the Review's Files tab to open a file (repo root, path relative to it, first and last line to scroll to and mark).
    @ObservationIgnored public var onOpenCode: ((AgentSession, String, String, Int?, Int?) -> Void)?
    /// The notes drawer's store, set by the app; the `note_*` MCP tools and control commands work on it.
    @ObservationIgnored public var notes: NoteStore?
    /// An agent asked the Review to show one commit: the repo root and the commit's change id (a sha for git).
    @ObservationIgnored public var onShowCommit: ((AgentSession, String, String) -> Void)?
    @ObservationIgnored var starting: Set<UUID> = []
    /// Project queue (ProjectQueue.swift): the message each queued agent sends, with its attachments, while Dashy runs.
    @ObservationIgnored var afterFreeBlocks: [UUID: [ContentBlock]] = [:]
    /// Per checkout root, the agent just released and when, until its turn starts (it isn't Working before then).
    @ObservationIgnored var queueReleased: [String: (id: UUID, at: Date)] = [:]
    @ObservationIgnored var queueWatchArmed = false
    @ObservationIgnored var checkoutRoots: [String: String] = [:]

    /// Send a message, starting (resuming) the agent first if it isn't running yet.
    public func send(_ text: String, to s: AgentSession, interrupt: Bool = false) {
        send(blocks: [.text(text)], display: text, to: s, interrupt: interrupt)
    }

    /// A `!command` from the composer: run it in the agent's working directory, then either send the output to the
    /// agent as a turn (`send`) or keep it for the next message. The transcript shows the whole output either way.
    public func runShell(_ command: String, in s: AgentSession, send: Bool) {
        guard s.runningShell == nil else { return }
        s.runningShell = command
        let live = LiveShell(command: command)
        s.liveShell = live
        let cwd = s.record.cwd
        Task {
            let run = await BangShell.run(command, cwd: cwd, live: live)
            s.runningShell = nil
            s.liveShell = nil
            if run.cancelled {
                // You stopped it: the card stays, and the agent hears nothing unless you send the output.
                s.addShellNote(run)
            } else if send {
                s.nextUserShell = run
                self.send(blocks: [.text(run.contextText)], display: "$ \(command)", to: s)
            } else {
                s.addShellContext(run)
            }
        }
    }

    /// Stops the `!command` that is running, if any. Returns whether there was one.
    @discardableResult
    public func cancelShell(in s: AgentSession) -> Bool {
        guard let live = s.liveShell else { return false }
        live.cancel()
        return true
    }

    /// "Send output to agent" on a cancelled `!command`'s card: the card moves to your message and the agent gets
    /// what it printed.
    public func sendShellOutput(_ run: ShellRun, to s: AgentSession) {
        s.removeShellNote(run)
        s.nextUserShell = run
        send(blocks: [.text(run.contextText)], display: "$ \(run.command)", to: s)
    }

    /// `display` is what the transcript and a restored draft show; `blocks` is what goes to the agent.
    public func send(blocks: [ContentBlock], display: String, to s: AgentSession, interrupt: Bool = false) {
        onUserSend?(s)
        if s.status == .ready {
            if interrupt && s.isWorking { s.interrupt(blocks: blocks, display: display) } else { s.send(blocks: blocks, display: display) }
            return
        }
        Task {
            if s.status == .connecting || starting.contains(s.id) {
                // Already starting: wait for it (no polling), then send.
                while s.status == .connecting || starting.contains(s.id) {
                    if starting.contains(s.id) {
                        await withCheckedContinuation { startWaiters[s.id, default: []].append($0) }
                    } else {
                        await s.waitWhileConnecting()
                    }
                }
                if s.status == .ready { s.send(blocks: blocks, display: display) } else { onSendFailed?(s, display) }
                return
            }
            starting.insert(s.id)
            s.record.plannedPrompt = nil
            await start(s, initialPrompt: nil, effort: nil)
            starting.remove(s.id)
            if s.status == .ready { s.send(blocks: blocks, display: display) } else { onSendFailed?(s, display) }
            // Messages that came in meanwhile go after this one.
            for w in startWaiters.removeValue(forKey: s.id) ?? [] { w.resume() }
        }
    }

    /// Sends waiting for `starting` to clear, by agent.
    @ObservationIgnored private var startWaiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]

    /// The error banner's Retry: send the messages whose prompt failed with a transient error once more.
    /// They are taken first, so a second click sends nothing. False when there was nothing to retry.
    @discardableResult
    public func retryFailedPrompt(_ s: AgentSession) -> Bool {
        guard let r = s.takeRetry() else { return false }
        send(blocks: r.blocks, display: r.display, to: s)
        return true
    }

    /// The Continue chip on an "Adapter exited… interrupted" row: a short prompt to pick the turn back up.
    /// Only while that row still offers it (idle, nothing sent since).
    @discardableResult
    public func continueInterrupted(_ s: AgentSession) -> Bool {
        guard s.continueEntryId != nil else { return false }
        send(AgentSession.continuePrompt, to: s)
        return true
    }

    /// Compact an agent's conversation (see `AgentSession.compact`), resuming it first if it isn't running.
    @discardableResult
    public func compact(_ s: AgentSession, trigger: CompactionMark.Trigger = .manual) async throws -> CompactionMark {
        if s.status == .notStarted || s.status == .stopped { await start(s, initialPrompt: nil, effort: nil) }
        return try await s.compactAndWait(trigger: trigger)
    }

    /// The transcript entry to act on, after resuming the agent if it isn't running. The replay gives every
    /// entry a new id, so the entry is found again by its message id and text.
    func startedEntry(_ s: AgentSession, _ entryId: String) async throws -> String {
        guard s.status == .notStarted || s.status == .stopped, let ref = s.entries.first(where: { $0.id == entryId })
        else { return entryId }
        await start(s, initialPrompt: nil, effort: nil)
        let same = s.entries.filter { $0.kind == ref.kind && $0.text == ref.text }
        guard let match = same.first(where: { $0.messageId != nil && $0.messageId == ref.messageId }) ?? same.first
        else { throw ACPError(code: ACPError.invalidParams, message: "Message not found after resuming") }
        return match.id
    }

    public func ensureStarted(_ s: AgentSession) {
        guard s.status == .notStarted || s.status == .stopped else { return }
        Task { await start(s, initialPrompt: nil, effort: nil) }
    }

    /// Restart a failed or stopped agent.
    public func restart(_ s: AgentSession) {
        s.stop()
        Task { await start(s, initialPrompt: nil, effort: nil) }
    }

    /// Reload the agent so it picks up the project's current direnv environment.
    public func reloadEnv(_ s: AgentSession) {
        if let root = s.envState.root ?? s.envSnapshot?.root { ProjectEnv.shared.forget(root: root) }
        restart(s)
    }

    /// Give up waiting for the project's environment: the agent starts without it.
    public func skipEnvLoad(_ s: AgentSession) { ProjectEnv.shared.cancel(cwd: s.record.cwd) }

    /// Run `direnv allow` for a blocked `.envrc` (the user asked for it), then reload the agent.
    public func allowDirenv(_ s: AgentSession) async throws {
        guard case .blocked(let root) = s.envState else { throw ControlError("\(s.title) has no blocked .envrc") }
        guard let direnv = ShellEnvironment.shared.which("direnv") else { throw ControlError("direnv isn't on the PATH") }
        _ = try await Shell.run(direnv, ["allow", root], cwd: root)
        reloadEnv(s)
    }

    /// Skip direnv for this agent's project from now on, and reload without it.
    public func disableDirenv(_ s: AgentSession) {
        if let root = s.envState.root ?? s.envSnapshot?.root {
            var roots = settings.direnvOffRoots ?? []
            if !roots.contains(root) { roots.append(root) }
            settings.direnvOffRoots = roots
        }
        restart(s)
    }

    // MARK: Adapter host

    /// Process id of the running Claude adapter (the e2e check kills it).
    public var adapterPid: Int32? { runtimes[.claude].map { $0.process.pid } }

    /// Start the Claude adapter now (app launch) instead of on the first agent start. Other providers start on first use.
    public func startHost() {
        Task {
            do { _ = try await ensureHost() } catch { lastError = "\(error)" }
        }
    }

    /// For tests: use this runtime (on a fake adapter) instead of launching one.
    func useRuntimeForTests(_ rt: AgentRuntime, provider: ProviderID = .claude) {
        rt.provider = settings.provider(provider) ?? .claude
        runtimes[provider] = rt
    }

    /// The running adapter for a provider, if it has been started.
    func runtime(for provider: ProviderID) -> AgentRuntime? { runtimes[provider] }

    /// The adapter for `id`, started if it isn't running.
    func ensureHost(_ id: ProviderID = .claude) async throws -> AgentRuntime {
        if let rt = runtimes[id], rt.isAlive { return rt }
        if let t = hostTasks[id] { return try await t.value }
        guard let provider = settings.provider(id), settings.isEnabled(id) else {
            throw ACPError(code: -1, message: "\(id.rawValue) isn't set up. Turn it on in Settings › Providers.")
        }
        let claudeOverride = settings.claudePath
        // Set before the first await, so a second caller waits for this one instead of starting another adapter.
        let task = Task { [weak self] () throws -> AgentRuntime in
            guard let self else { throw CancellationError() }
            // Finding the binaries can wait on the login-shell PATH probe: keep it off the main actor.
            let config = try await Task.detached(priority: .userInitiated) {
                try AdapterConfig.discover(provider: provider, cwd: NSHomeDirectory(),
                                           logName: id == .claude ? "adapter" : "adapter-\(id.rawValue)",
                                           claudeOverride: claudeOverride)
            }.value
            let rt = AgentRuntime(config: config)
            rt.provider = provider
            rt.toolsProvider = { [weak self] agent in
                guard self?.settings.dashyTools != false else { return .none }
                let tools = DashyMCP.tools(agentId: agent)
                // The instructions and plugin ride in Claude-only `_meta`; another provider gets just the server.
                return provider.features.plugin ? tools : SessionTools(servers: tools.servers, meta: nil)
            }
            rt.envEnabled = { [weak self] cwd in
                provider.features.sessionEnv && (self?.settings.direnvEnabled(forCwd: cwd) ?? false)
            }
            rt.extraEnv = { [weak self] in
                provider.features.claudeEnv && self?.settings.forceOneHourCache == true
                    ? ["CLAUDE_CODE_PROMPT_CACHE_TTL": "1h"] : [:]
            }
            rt.onExit = { [weak self, weak rt] in
                guard let self, let rt else { return }
                self.hostExited(rt)
            }
            do { try await rt.launch() } catch {
                rt.shutdown()
                throw error
            }
            self.runtimes[id] = rt
            return rt
        }
        hostTasks[id] = task
        defer { hostTasks[id] = nil }
        return try await task.value
    }

    /// The adapter died. Agents that were working or waiting on you reload right away; the rest
    /// resume on their next message. A crash loop (3 in a minute) stops the automatic reloads.
    private func hostExited(_ rt: AgentRuntime) {
        guard let id = runtimes.first(where: { $0.value === rt })?.key else { return }
        runtimes[id] = nil
        let roots = rt.rootSessions
        let active = roots.filter(\.isActive)
        let tail = rt.process.recentStderr.split(separator: "\n").last(where: { !$0.isEmpty }).map(String.init)
        let now = Date()
        let crashes = (hostCrashes[id] ?? []).filter { now.timeIntervalSince($0) < 60 } + [now]
        hostCrashes[id] = crashes
        let giveUp = crashes.count > 3
        for s in roots {
            s.hostLost(wasActive: active.contains { $0 === s }, detail: tail, giveUp: giveUp)
        }
        guard !giveUp else {
            let who = id == .claude ? "The adapter" : rt.provider.name
            lastError = "\(who) keeps crashing" + (tail.map { ": \($0)" } ?? "")
            return
        }
        for s in active { Task { await start(s, initialPrompt: nil, effort: nil) } }
    }

    /// A provider's past sessions in a project, for the new-agent sheet.
    public func listSessions(cwd: String, provider: ProviderID = .claude) async throws -> [SessionInfo] {
        let rt = try await ensureHost(provider)
        var all: [SessionInfo] = []
        var cursor: String?
        repeat {
            try Task.checkCancellation()
            let r = try await rt.client.listSessions(cwd: cwd, cursor: cursor)
            all += r.sessions
            cursor = r.nextCursor
        } while cursor != nil && all.count < 200
        return all.sorted { ($0.updatedDate ?? .distantPast) > ($1.updatedDate ?? .distantPast) }
    }

    func start(_ s: AgentSession, initialPrompt: String?, blocks: [ContentBlock]? = nil, display: String? = nil,
                       effort: String?) async
    {
        do {
            let rt = try await ensureHost(s.record.providerID)
            await s.start(runtime: rt, initialPrompt: nil)
            if s.status == .ready { refreshCacheClock(s) }
            if let effort, s.status == .ready { await s.setOption(categoryOrId: "effort", value: effort) }
            if s.status == .ready {
                if let blocks, !blocks.isEmpty {
                    s.send(blocks: blocks, display: display ?? initialPrompt ?? "")
                } else if let p = initialPrompt {
                    s.send(p)
                }
            }
        } catch {
            lastError = "\(error)"
            s.record.lastActivityAt = Date()
        }
    }

    // MARK: Quick start helper

    /// What a helper run shows while it works: the answer so far (nil until it starts, or for an agent outcome)
    /// and a short line for what it is doing.
    public struct QuickProgress: Equatable, Sendable {
        public var answer: String?
        public var activity: String
    }

    /// Run the quick-start helper as a hidden haiku session on the shared adapter: it is never in `agents`, is
    /// told to save nothing, and any permission it asks for is refused (what it may do is already allowed through
    /// the session options). `onProgress` gets the streamed text every ~150 ms.
    public func quickAsk(_ p: QuickStart.Prepared, timeout: TimeInterval = 90,
                         onProgress: @escaping @MainActor (QuickProgress) -> Void) async throws -> QuickStart.Outcome
    {
        // The helper runs on the Settings › Defaults quick-agent provider and model (Claude's haiku when unset).
        let pid = settings.quickProviderID
        let rt = try await ensureHost(pid)
        let dir = NSTemporaryDirectory()
        var rec = AgentRecord(title: "Quick helper", cwd: dir, projectPath: dir,
                              model: settings.quickAgentModel ?? (pid == .claude ? "haiku" : nil),
                              mode: pid == .opencode ? OpenCodeModes.readOnly.id : nil)
        rec.provider = pid.stored
        let s = AgentSession(record: rec)
        // Claude takes the system prompt and its hard limits (tools, budget) as session `_meta`. Another provider has
        // neither, so the prompt leads the first message, permissions are refused below and the timeout ends it.
        s.toolsOverride = SessionTools(servers: [], meta: pid == .claude ? p.meta : .object([:]))
        s.onPending = { session, pending in
            Task { @MainActor in
                switch pending.kind {
                case .permission: session.rejectPermission(pending.id)
                case .question, .form, .url: session.cancelElicitation(pending.id)
                }
            }
        }
        // However this ends (answer, cancel, timeout), drop the session so nothing lingers on the adapter.
        defer { Task { @MainActor in _ = s.cancel(); s.stop(closing: true) } }
        await s.start(runtime: rt)
        if case .failed(let m) = s.status { throw QuickStart.Failure.failed(m) }
        guard s.status == .ready else { throw QuickStart.Failure.failed("The helper didn't start") }
        s.send(pid == .claude ? p.input : QuickStart.plainInput(p))
        let began = Date()
        func reply() -> String { s.entries.last { $0.kind == .agent }?.text ?? "" }
        while s.turn < 1 || s.isWorking {
            try Task.checkCancellation()
            if case .failed(let m) = s.status { throw QuickStart.Failure.failed(m) }
            if Date().timeIntervalSince(began) > (p.forceAnswer ? max(timeout, 300) : timeout) { throw QuickStart.Failure.timedOut }
            onProgress(QuickProgress(answer: QuickStart.partialAnswer(in: reply()), activity: s.activityLine))
            try await Task.sleep(for: .milliseconds(150))
        }
        let text = reply()
        guard !text.isEmpty else { throw QuickStart.Failure.unreadable }
        do {
            return try QuickStart.outcome(text, defaults: p.defaults, candidates: p.candidates, linked: p.linked, forceAgent: p.forceAgent, forceAnswer: p.forceAnswer, provider: p.agentProvider)
        } catch QuickStart.Failure.unreadable {
            throw QuickStart.Failure.failed("Unreadable reply: \(text.prefix(300))")
        }
    }

    /// Slash commands and skills Claude Code offers in `cwd`, asked of a throwaway session on the shared adapter
    /// (plugin and bundled skills included, which a disk scan misses). The session is never in `agents`, gets no
    /// MCP servers or project env, and is never prompted, so it writes no session log. It loads the bundled plugin only. Cached for a minute per folder;
    /// returns nil when the adapter can't be reached or sends nothing within `timeout`.
    public func probeCommands(cwd: String, provider: ProviderID = .claude, timeout: TimeInterval = 8) async -> [AvailableCommand]? {
        let key = provider == .claude ? cwd : "\(provider.rawValue)|\(cwd)"
        if let c = commandProbes[key], Date().timeIntervalSince(c.at) < 60 { return c.commands }
        if let t = commandProbeTasks[key] { return await t.value }
        let task = Task { @MainActor () -> [AvailableCommand]? in
            defer { commandProbeTasks[key] = nil }
            guard let rt = try? await ensureHost(provider) else { return nil }
            var rec = AgentRecord(title: "Command probe", cwd: cwd, projectPath: cwd, model: provider == .claude ? "haiku" : nil)
            rec.provider = provider.stored
            let s = AgentSession(record: rec)
            // The bundled plugin is loaded here too, so the list shows `dashy:dashy` like a real agent's does.
            s.toolsOverride = SessionTools(servers: [], meta: provider == .claude ? (DashyMCP.pluginMeta().map { ["claudeCode": $0] } ?? .object([:])) : .object([:]))
            defer { s.stop(closing: true) }
            await s.start(runtime: rt)
            guard s.status == .ready else { return nil }
            let deadline = Date().addingTimeInterval(timeout)
            while s.availableCommands.isEmpty, Date() < deadline, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
            let found = s.availableCommands
            guard !found.isEmpty else { return nil }
            commandProbes[key] = (found, Date())
            return found
        }
        commandProbeTasks[key] = task
        return await task.value
    }

    func makeSession(_ r: AgentRecord) -> AgentSession {
        let s = AgentSession(record: r)
        wire(s)
        return s
    }

    func wire(_ s: AgentSession) {
        s.onRecordChange = { [weak self] _ in self?.save() }
        s.aiSummariesEnabled = { [weak self] in self?.settings.aiSummariesEnabled ?? false }
        s.aiRepliesEnabled = { [weak self] in self?.settings.aiRepliesEnabled ?? false }
        s.aiForkNamesEnabled = { [weak self] in self?.settings.aiForkNamesEnabled ?? true }
        s.onPending = { [weak self] session, p in
            self?.wake(Self.top(of: session).id, forRequest: true); self?.noteScheduleAskedYou(Self.top(of: session)); self?.onPending?(session, p)
        }
        s.siblingActivities = { [weak self, weak s] in
            guard let self, let s, let list = self.versionSessions[s.id] else { return [] }
            return list.values.filter { $0 !== s }.map(\.activity)
        }
        s.otherVersionsCost = { [weak self, weak s] in self?.otherVersionsCost(of: s) ?? 0 }
        s.onTurnEnd = { [weak self] session, stop in
            self?.wake(Self.top(of: session).id, onlyIfUntilMessage: true)
            // A version off screen isn't the card's outcome; it only counts as recent activity.
            if session.isDetached { self?.agent(session.id)?.record.lastActivityAt = Date() } else { self?.recordScheduleOutcome(session, stop: stop) }
            self?.save()
            self?.refreshCommentHints(for: session)
            self?.refreshCacheClock(session)
            self?.onTurnEnd?(session, stop)
        }
        s.onBudgetTrip = { [weak self] session, text in
            for other in self?.versionSessions[session.id]?.values ?? [:].values where other !== session { _ = other.cancel() }
            if let card = self?.agent(session.id), card !== session { _ = card.cancel() }
            self?.recordScheduleOutcome(session, stop: .cancelled)
            self?.onNotify?(session, "\(session.title): budget reached", "\(text). The run was stopped.", "warn")
        }
        s.onTurnStart = { [weak self] session, turn in
            self?.recordSnapshot(session, turn: turn)
            self?.queueTurnStarted(session)
        }
        s.onSilentTurnEnd = { [weak self] session, _ in
            self?.save()
            self?.refreshCacheClock(session)
        }
        s.idleCompactionConfig = { [weak self] in self?.settings.idleCompactionConfig ?? .off }
    }

    private func rememberProject(_ path: String) {
        recentProjects.removeAll { $0 == path }
        recentProjects.insert(path, at: 0)
        if recentProjects.count > 12 { recentProjects.removeLast(recentProjects.count - 12) }
    }

    // MARK: Isolation

    nonisolated static func slug(_ s: String) -> String {
        let words = s.lowercased().split { !$0.isLetter && !$0.isNumber }.prefix(4)
        let base = words.joined(separator: "-")
        return base.isEmpty ? "agent" : String(base.prefix(32))
    }

    func workspacePath(project: String, name: String) -> String {
        let repo = URL(fileURLWithPath: project).lastPathComponent
        if let root = settings.workspacesRoot, !root.isEmpty {
            let expanded = (root as NSString).expandingTildeInPath
            let parentFolder = URL(fileURLWithPath: project).deletingLastPathComponent().lastPathComponent
            return "\(expanded)/\(parentFolder)/\(repo)-\(name)"
        }
        return URL(fileURLWithPath: project).deletingLastPathComponent().appendingPathComponent("\(repo)-\(name)").path
    }

    private func createIsolation(_ iso: Isolation, project: String, hint: String) async throws -> (String, String) {
        guard let vcs = await VCSDetector.detected(project) else {
            throw ShellError(command: "detect", status: 1, stderr: "\(project) is not a jj or git repository")
        }
        var name = AgentStore.slug(hint)
        var path = workspacePath(project: vcs.root, name: name)
        var n = 2
        while FileManager.default.fileExists(atPath: path) {
            name = "\(AgentStore.slug(hint))-\(n)"
            path = workspacePath(project: vcs.root, name: name)
            n += 1
        }
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        switch iso {
        case .jjWorkspace:
            guard let jj = vcs as? JJ else {
                throw ShellError(command: "jj", status: 1, stderr: "\(project) is not a jj repository")
            }
            try await jj.addWorkspace(name: name, path: path)
        case .gitWorktree:
            let git = Git(root: vcs.root)
            try await git.addWorktree(path: path, branch: "dashy/\(name)")
        case .sameDirectory:
            break
        }
        return (path, name)
    }

    // MARK: Archive

    /// Forget the agent's jj workspace or git worktree and delete its folder. Returns an error message on failure.
    private func removeIsolation(_ r: AgentRecord) async -> String? {
        guard r.isolation != .sameDirectory else { return nil }
        do {
            switch r.isolation {
            case .jjWorkspace:
                if let name = r.workspaceName { try await JJ(root: r.projectPath).forgetWorkspace(name: name) }
                let cwd = r.cwd
                await Task.detached { try? FileManager.default.removeItem(atPath: cwd) }.value
            case .gitWorktree:
                try await Git(root: r.projectPath).removeWorktree(path: r.cwd)
            case .sameDirectory: break
            }
            return nil
        } catch {
            return "\(error)"
        }
    }

    public func archive(_ s: AgentSession, removeWorkspace: Bool, waitForRemoval: Bool = true) async {
        recordScheduleOutcome(s, archiving: true)
        s.stop()
        dropVersionSessions(of: s.id)
        var r = s.persistedRecord
        r.archived = true
        r.archivedAt = Date()
        r.pinned = nil
        // Only the first turn's snapshot is read later (where the session started); the rest is dead weight.
        r.pruneTurnSnapshots(keepLast: 0)
        let index = agents.firstIndex { $0.id == s.id }
        agents.removeAll { $0.id == s.id }
        archived.append(r)
        // The card that slides into its place, rather than jumping back to the first one.
        if selectedId == s.id { selectedId = index.flatMap { agents.isEmpty ? nil : agents[min($0, agents.count - 1)].id } }
        save()
        guard removeWorkspace else { return }
        // Remove the workspace after the card is gone, so archiving feels instant. Skipped if the user
        // already undid the archive; on failure the agent comes back with the error.
        let id = r.id
        let removal = Task { [weak self] in
            guard let self, self.archived.contains(where: { $0.id == id }) else { return }
            if let e = await self.removeIsolation(r) {
                self.unarchive(id)
                self.lastError = "Couldn't remove the workspace, so the agent is back: \(e)"
            }
        }
        // Scripted callers (dashy-cli, control socket, tests) want the folder gone when this returns.
        if waitForRemoval { await removal.value }
    }

    public func unarchive(_ id: UUID) {
        guard let i = archived.firstIndex(where: { $0.id == id }) else { return }
        var r = archived.remove(at: i)
        r.archived = false
        r.archivedAt = nil
        let s = makeSession(r)
        agents.append(s)
        save()
        loadPreviews(for: [s])
    }

    /// Forget an archived agent for good, with its review comments and marks. Claude Code's own session log
    /// in `~/.claude` stays, so `claude --resume` still finds it. A workspace that is still on disk goes too
    /// when `removeWorkspace` is set (archiving may already have removed it).
    public func deleteArchived(_ id: UUID, removeWorkspace: Bool = false) async {
        guard let i = archived.firstIndex(where: { $0.id == id }) else { return }
        guard !archived[i].isBookmarked else { lastError = "Remove the bookmark before deleting \"\(archived[i].title)\""; return }
        let r = archived.remove(at: i)
        comments.removeAll { $0.agentId == id }
        reviewMarks.removeAll { $0.agentId == id }
        fileMarks.removeAll { $0.agentId == id }
        for j in schedules.indices where schedules[j].lastAgentId == id { schedules[j].lastAgentId = nil }
        save()
        if removeWorkspace, FileManager.default.fileExists(atPath: r.cwd), let e = await removeIsolation(r) {
            lastError = "Deleted, but couldn't remove the workspace: \(e)"
        }
    }

    /// Continue from a copy of this agent's conversation as a new agent next to it. The fork shares the
    /// original's folder, so archiving it never removes the workspace. `prompt` is sent once it is running.
    @discardableResult
    public func fork(_ s: AgentSession, at entryId: String? = nil, title: String? = nil, prompt: String? = nil) async throws -> AgentSession {
        guard !s.isSubagent else { throw ControlError("Can't fork a subagent") }
        // After a resume the replay gives every entry a new id, so a message is found again once it is running.
        var forkEntry: String?
        if let entryId { forkEntry = try await startedEntry(s, entryId) }
        if s.status != .ready { await start(s, initialPrompt: nil, effort: nil) }
        guard s.status == .ready, let sid = s.record.sessionId else {
            throw ControlError("Couldn't start \(s.title) to fork it")
        }
        var messageId: String?
        if let forkEntry {
            let point = s.forkPoint(at: forkEntry)
            guard point.ok, let mid = point.messageId else { throw ControlError("There is nothing before that message to fork from") }
            messageId = mid
        }
        let rt = try await ensureHost(s.record.providerID)
        // Named by the on-device model after the first reply (see `AgentSession.requestVersionLabel`), or with the
        // name Claude gives a fork when that is off.
        let forkTitle = title ?? (settings.aiForkNamesEnabled ? "Fork of \(s.title)" : "\(s.title) (fork)")
        let r = try await rt.client.forkSession(id: sid, cwd: s.record.cwd, messageId: messageId, title: forkTitle,
                                              claudeExtensions: rt.provider.features.claudeExtensions)
        // The adapter opens the copy; close it so the normal resume path can load it.
        rt.closeSession(r.sessionId, subagents: [])
        var record = AgentRecord(title: forkTitle, cwd: s.record.cwd, projectPath: s.record.projectPath,
                                 isolation: .sameDirectory, workspaceName: nil, model: s.record.model, mode: s.record.mode)
        record.effort = s.record.effort
        record.sessionId = r.sessionId
        record.focus = s.record.focus
        // The fork point: before a user message keeps the turns ahead of it, after an agent message keeps its own.
        let pointTurn: Int = forkEntry.flatMap { id in s.entries.first { $0.id == id } }
            .map { $0.kind == .user ? max($0.turn - 1, 0) : $0.turn } ?? s.turn
        record.forkedFrom = ForkOrigin(agentId: s.id, title: s.title, turn: pointTurn)
        let f = makeSession(record)
        let at = agents.firstIndex { $0.id == s.id }.map { $0 + 1 } ?? agents.count
        agents.insert(f, at: at)
        save()
        await start(f, initialPrompt: nil, effort: nil)
        if let prompt, !prompt.isEmpty, f.status == .ready { f.send(prompt) }
        return f
    }

    /// How many side chats an agent keeps; the oldest go first.
    public static let keptSideChats = 30

    /// A /btw side chat on this agent. Nothing is forked until the first question: the fork answers from the
    /// conversation so far (the agent is started first when it isn't running). Pass an earlier chat to read it
    /// again and continue it. With `persist`, the chat is saved on the agent as it goes.
    public func makeSideChat(_ s: AgentSession, resuming record: SideChatRecord? = nil, persist: Bool = true) -> SideChat {
        let chat = SideChat(agentId: s.id, agentTitle: s.title, record: record) { [weak self, weak s] from in
            guard let self, let s else { throw ControlError("The agent is gone") }
            guard !s.isSubagent else { throw ControlError("Can't ask a side question of a subagent") }
            if s.status != .ready { await self.start(s, initialPrompt: nil, effort: nil) }
            guard s.status == .ready, let main = s.record.sessionId else {
                throw ControlError("Couldn't start \(s.title) for a side question")
            }
            let rt = try await self.ensureHost(s.record.providerID)
            let f = try await rt.forkForSideChat(from: from ?? main, for: s)
            return (rt, f.sessionId, f.mode)
        }
        if persist {
            chat.onChange = { [weak self, weak s] c in
                guard let self, let s else { return }
                self.saveSideChat(c.record, for: s)
            }
        }
        return chat
    }

    /// Saves (or updates) a side chat on its agent. An empty one isn't kept.
    func saveSideChat(_ r: SideChatRecord, for s: AgentSession) {
        guard !r.turns.isEmpty else { return }
        var list = s.record.sideChats ?? []
        if let i = list.firstIndex(where: { $0.id == r.id }) { list[i] = r } else { list.insert(r, at: 0) }
        s.record.sideChats = Array(list.prefix(Self.keptSideChats))
        save()
    }

    public func deleteSideChat(_ id: UUID, for s: AgentSession) {
        s.record.sideChats?.removeAll { $0.id == id }
        if s.record.sideChats?.isEmpty == true { s.record.sideChats = nil }
        save()
    }

    public func shutdown() {
        schedulerTask?.cancel()
        idleCompactionTask?.cancel()
        snoozeTask?.cancel()
        for a in agents { a.stop(closing: false) }
        for d in versionSessions.values.flatMap(\.values) { d.stop(closing: false) }
        for rt in runtimes.values { rt.shutdown() }
        runtimes = [:]
        save(immediately: true)
        persistence?.flush()
        activity.closeAll()
        activity.flush()
    }

    // MARK: Snapshots

    private func recordSnapshot(_ s: AgentSession, turn: Int) {
        let cwd = s.record.cwd
        Task {
            guard let vcs = await VCSDetector.detected(cwd), let snap = try? await vcs.snapshot() else { return }
            var snaps = s.record.turnSnapshots
            snaps[turn] = snap
            s.record.turnSnapshots = AgentRecord.pruned(snaps)
            save()
        }
    }

    // MARK: Comments

    public func comments(for agent: UUID) -> [ReviewComment] { comments.filter { $0.agentId == agent } }

    public func addComment(_ c: ReviewComment) { comments.append(c) }

    public func updateComment(_ id: UUID, _ f: (inout ReviewComment) -> Void) {
        guard let i = comments.firstIndex(where: { $0.id == id }) else { return }
        f(&comments[i])
    }

    public func deleteComment(_ id: UUID) { comments.removeAll { $0.id == id } }

    /// Can the agent answer comments through the `dashy` tools? A running agent only has them if it was
    /// started or loaded with the server; one that isn't running will be loaded with it when the prompt goes out.
    public func canReplyByTool(_ s: AgentSession) -> Bool {
        guard settings.dashyTools != false, DashyMCP.cliPath() != nil else { return false }
        return s.status == .ready ? s.hasDashyTools : true
    }

    /// Send the given comments (drafts) as one prompt.
    public func sendReview(_ ids: [UUID], to s: AgentSession) {
        let batch = comments.filter { ids.contains($0.id) }
        guard !batch.isEmpty else { return }
        let byTool = canReplyByTool(s)
        let wasReady = s.status == .ready
        send(ReviewPrompt.build(batch, replyTool: byTool), to: s)
        // An agent that isn't running starts first, so its turn counter moves later.
        let turn = wasReady ? s.turn : s.turn + 1
        for id in ids {
            updateComment(id) {
                $0.repliesByTool = byTool
                $0.state = .sent
                $0.sentAt = Date()
                $0.sentTurn = turn
                $0.hint = .none
            }
        }
    }

    /// Reads each commented file off the main actor, then applies only the hints that changed.
    @discardableResult
    public func refreshCommentHints(for s: AgentSession) -> Task<Void, Never> {
        let cwd = s.record.cwd
        let sent = comments.filter { $0.agentId == s.id && $0.state == .sent && $0.anchor.pointsAtWorkingFile }
        return Task {
            guard !sent.isEmpty else { return }
            let hints = await Task.detached(priority: .utility) { () -> [(UUID, ReviewComment.Hint)] in
                sent.map { c in
                    let base = c.anchor.repoRoot ?? cwd
                    let path = c.anchor.path.hasPrefix("/") ? c.anchor.path : (base as NSString).appendingPathComponent(c.anchor.path)
                    return (c.id, ReviewPrompt.hint(for: c, currentFile: try? String(contentsOfFile: path, encoding: .utf8)))
                }
            }.value
            for (id, h) in hints where comments.first(where: { $0.id == id })?.hint != h {
                updateComment(id) { $0.hint = h }
            }
        }
    }

    // MARK: Review marks

    public func mark(for agent: UUID, repoRoot: String, change: String) -> ReviewMark? {
        reviewMarks.last { $0.agentId == agent && $0.repoRoot == repoRoot && $0.change == change }
    }

    public func setReviewed(_ agent: UUID, repoRoot: String, change: String, commitId: String, reviewed: Bool) {
        reviewMarks.removeAll { $0.agentId == agent && $0.repoRoot == repoRoot && $0.change == change }
        if reviewed { reviewMarks.append(ReviewMark(agentId: agent, change: change, commitId: commitId, repoRoot: repoRoot)) }
    }

    // MARK: File marks

    public func fileMark(for agent: UUID, repoRoot: String, change: String, path: String) -> FileMark? {
        let marks = fileMarks   // read first, so callers still observe the marks
        if fileMarkIndex == nil { fileMarkIndex = FileMarkIndex(marks) }
        return fileMarkIndex?.mark(agent: agent, repoRoot: repoRoot, change: change, path: path)
    }

    /// Mark a file reviewed at `fingerprint` (see `FileMark.fingerprint`), or clear the mark.
    public func setFileReviewed(_ agent: UUID, repoRoot: String, change: String, commitId: String?, path: String,
                                fingerprint: String, reviewed: Bool)
    {
        fileMarks.removeAll { $0.agentId == agent && $0.repoRoot == repoRoot && $0.change == change && $0.path == path }
        if reviewed {
            fileMarks.append(FileMark(agentId: agent, repoRoot: repoRoot, change: change, commitId: commitId, path: path, fingerprint: fingerprint))
        }
    }

    /// Reviews made before they covered several repos have no repo; they belong to the agent's own repository.
    public func adoptLegacyReview(of agent: UUID, repoRoot: String) {
        for i in comments.indices where comments[i].agentId == agent && comments[i].anchor.repoRoot == nil {
            comments[i].anchor.repoRoot = repoRoot
        }
        for i in reviewMarks.indices where reviewMarks[i].agentId == agent && reviewMarks[i].repoRoot == nil {
            reviewMarks[i].repoRoot = repoRoot
        }
    }
}

// MARK: Bookmarks

extension AgentStore {
    /// Bookmark or un-bookmark an agent, active or archived.
    public func setBookmarked(_ id: UUID, _ on: Bool) {
        if let s = agents.first(where: { $0.id == id }) {
            s.record.bookmarked = on ? true : nil
        } else if let i = archived.firstIndex(where: { $0.id == id }) {
            archived[i].bookmarked = on ? true : nil
        } else {
            return
        }
        save()
    }

    /// Rename an archived agent (live agents are renamed through their session's record).
    public func renameArchived(_ id: UUID, _ title: String) {
        guard let i = archived.firstIndex(where: { $0.id == id }), archived[i].title != title else { return }
        archived[i].title = title
        save()
    }

    /// Pin or unpin an open agent. Pinned agents keep their manual order, whatever the sort.
    public func setPinned(_ id: UUID, _ on: Bool) {
        guard let s = agents.first(where: { $0.id == id }), !s.isSubagent, s.record.isPinned != on else { return }
        s.record.pinned = on ? true : nil
        save()
    }

    /// Turn focus mode (conversation only, tool calls folded) on or off for an agent.
    public func setFocus(_ id: UUID, _ on: Bool) {
        guard let s = agents.first(where: { $0.id == id }), s.record.isFocus != on else { return }
        s.record.focus = on ? true : nil
        save()
    }

    /// Global focus mode: set every agent (open and archived) to `on` and remember it for agents started later.
    /// Per-agent toggles still override it until this is changed again.
    public func setFocusAll(_ on: Bool) {
        settings.focusAll = on ? true : nil
        for s in agents { s.record.focus = on ? true : nil }
        for i in archived.indices { archived[i].focus = on ? true : nil }
        save()
    }

    /// Tag an agent, active or archived. Empty text removes the tag.
    public func setTag(_ id: UUID, _ text: String?) {
        let t = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let tag = (t?.isEmpty ?? true) ? nil : t
        if let s = agents.first(where: { $0.id == id }) {
            s.record.tag = tag
        } else if let i = archived.firstIndex(where: { $0.id == id }) {
            archived[i].tag = tag
        } else {
            return
        }
        save()
    }

    // MARK: Agent tools (the `dashy` MCP server)

    /// Set (or, with empty text, clear) the live status line.
    public func setStatus(_ s: AgentSession, text: String?, progress: Double?, keep: Bool) {
        let t = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        s.record.statusLine = t.isEmpty ? nil : AgentStatusLine(text: String(t.prefix(120)), progress: progress.map { min(1, max(0, $0)) },
                                                                keep: keep, at: Date())
        save()
    }

    /// A widget set again keeps its place, the user's open or collapsed choice and (unless it says otherwise) its pin;
    /// a new one goes first. Expired widgets are dropped on the way.
    public func setWidget(_ s: AgentSession, _ w: AgentWidget) throws {
        var w = w
        var list = (s.record.widgets ?? []).filter { !$0.isExpired() }
        if let i = list.firstIndex(where: { $0.id == w.id }) {
            w.open = list[i].open
            if w.pin == nil { w.pin = list[i].pin }
            list[i] = w
        } else {
            guard list.count < WidgetLimits.widgetsPerAgent else {
                throw ControlError("This agent already has \(WidgetLimits.widgetsPerAgent) widgets. Remove one first.")
            }
            list.insert(w, at: 0)
        }
        s.record.widgets = list
        save()
    }

    /// Edit blocks (by id or index: replace, insert, remove, add rows, update a row, add log lines) and optionally
    /// retitle, change the summary (empty text clears it), pin or set an expiry (0 clears it). Returns the widget.
    @discardableResult
    public func patchWidget(_ s: AgentSession, id: String, title: String?, summary: WidgetSummary? = nil, pin: Bool? = nil,
                            ttlMinutes: Int? = nil, edits: [WidgetEdit]) throws -> AgentWidget {
        guard var list = s.record.widgets, let i = list.firstIndex(where: { $0.id == id }) else { throw ControlError("No widget \"\(id)\"") }
        var w = list[i]
        for e in edits { try w.apply(e) }
        if let title { w.title = title }
        if let summary { w.summary = summary.text.isEmpty ? nil : summary }
        if let pin { w.pin = pin ? true : nil }
        if let ttlMinutes { w.expiresAt = try AgentWidget.expiry(ttlMinutes) }
        w.updatedAt = Date()
        list[i] = w
        s.record.widgets = list
        save()
        return w
    }

    @discardableResult
    public func removeWidget(_ s: AgentSession, id: String) -> Bool {
        guard var list = s.record.widgets, let i = list.firstIndex(where: { $0.id == id }) else { return false }
        list.remove(at: i)
        s.record.widgets = list.isEmpty ? nil : list
        save()
        return true
    }

    /// The user opened or collapsed a card, or pinned it.
    public func setWidgetView(_ s: AgentSession, id: String, open: Bool? = nil, pin: Bool? = nil) {
        guard var list = s.record.widgets, let i = list.firstIndex(where: { $0.id == id }) else { return }
        if let open { list[i].open = open }
        if let pin { list[i].pin = pin ? true : nil }
        s.record.widgets = list
        save()
    }

    /// The user ticked (or unticked) a checklist row. Returns the row's text, whether it is now done and whether
    /// the block wants the agent told, or nil when the row is gone.
    public func toggleWidgetItem(_ s: AgentSession, widget id: String, block: Int, item: Int) -> (text: String, done: Bool, notify: Bool)? {
        guard var list = s.record.widgets, let i = list.firstIndex(where: { $0.id == id }),
              list[i].blocks.indices.contains(block), list[i].blocks[block].type == "checklist",
              var items = list[i].blocks[block].items, items.indices.contains(item) else { return nil }
        let now = items[item].done != true
        items[item].done = now
        list[i].blocks[block].items = items
        s.record.widgets = list
        save()
        return (items[item].text, now, list[i].blocks[block].notify == true)
    }

    /// The user ticked (or unticked) a "- [ ]" line in a markdown block. Returns the line's text and whether it is
    /// now done, or nil when the line is gone.
    @discardableResult
    public func toggleWidgetLine(_ s: AgentSession, widget id: String, block: Int, line: Int) -> (text: String, done: Bool)? {
        guard var list = s.record.widgets, let i = list.firstIndex(where: { $0.id == id }),
              list[i].blocks.indices.contains(block), list[i].blocks[block].type == "markdown",
              let t = list[i].blocks[block].text, let r = WidgetMarkdown.toggling(t, line: line) else { return nil }
        list[i].blocks[block].text = r.text
        s.record.widgets = list
        save()
        return (r.label, r.done)
    }

    /// Bookmarked agents that are still open, and bookmarked ones that were archived.
    public var bookmarkedActive: [AgentSession] { agents.filter { $0.record.isBookmarked && !$0.isSubagent } }
    public var bookmarkedArchived: [AgentRecord] { archived.filter(\.isBookmarked) }
    public var bookmarkCount: Int { bookmarkedActive.count + bookmarkedArchived.count }
}
