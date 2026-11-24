import AppKit
import DashyCore
import SwiftUI

/// The Session tab: headline numbers, what the agent runs with and where, tokens, tools and the environment.
/// The files it changed are in the Files tab and Review; subagents and background work have their own tabs.
struct InspectorView: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model
    @ViewState private var log = LogStats()
    @ViewState private var tools = ToolStats()
    @ViewState private var touched: [TouchedDirectory] = []
    @ViewState private var exportOpen = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                tiles
                setupLine
                badges
                if !agent.isReplaying, !agent.plan.isEmpty { plan }
                let overlaps = model.store.overlaps(for: agent)
                if !overlaps.isEmpty { overlapBox(overlaps) }
                Divider()
                whereAndWhen
                Divider()
                tokens
                Divider()
                activity
                Divider()
                environment
                Divider()
                identifiers
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Re-read when a turn starts or ends: the log is rewritten as the agent works, and parsing it is not free.
        .task(id: "\(agent.turn)-\(agent.isWorking)-\(agent.isReplaying)") { await refresh() }
    }

    private func refresh() async {
        guard !agent.isReplaying else { return }
        let toolCalls = agent.orderedTools
        let cwd = agent.record.cwd
        let url = agent.sessionId.flatMap { SessionLog.file(sessionId: $0, cwd: cwd) }
        let (t, dirs, l) = await Task.detached {
            (ToolStats.scan(toolCalls), TouchedRepos.scan(tools: toolCalls, cwd: cwd), url.map(SessionStatsReader.read) ?? LogStats())
        }.value
        tools = t
        touched = dirs.filter { $0.root != cwd && ($0.isActive || $0.reads > 0) }
        log = l
    }

    // MARK: Headline

    private var tiles: some View {
        HStack(spacing: 8) {
            tile("Context", agent.usage.map { "\(Int(($0.fraction * 100).rounded()))%" } ?? "—") {
                if let u = agent.usage {
                    Meter(fraction: u.fraction, height: 4)
                    Text("\(Format.tokens(u.used)) / \(Format.tokens(u.size))").font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary)
                }
            }
            tile("Cost", Format.cost(agent.cost)) {
                Text("\(agent.turn) turn\(agent.turn == 1 ? "" : "s")").font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary)
            }
            // Running: a live timer. Idle: how long the last turn took, when this run of the app saw one.
            tile("Turn time", agent.turnStartedAt == nil ? agent.lastTurnDuration.map(Format.duration) ?? "—" : "") {
                if let start = agent.turnStartedAt {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Text(Format.duration(ctx.date.timeIntervalSince(start))).font(Typo.ui(size: 16, weight: .semibold))
                    }
                    Text("running").font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary)
                } else {
                    Text(agent.lastTurnDuration == nil ? "idle" : "last turn").font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func tile(_ label: String, _ value: String, @ViewBuilder detail: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(Typo.ui(size: 10.5)).foregroundStyle(.secondary)
            if !value.isEmpty { Text(value).font(Typo.ui(size: 16, weight: .semibold)) }
            detail()
        }
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
        .padding(.horizontal, 9).padding(.vertical, 7)
        .background(Palette.subtle.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.line))
    }

    /// "claude-opus-5-5 · Accept edits · high".
    private var setupLine: some View {
        func name(_ o: SessionConfigOption?) -> String? {
            guard let o else { return nil }
            return o.options.first { $0.value == o.currentString }?.name ?? o.currentString
        }
        let parts = [name(agent.modelOption) ?? agent.record.model, name(agent.modeOption) ?? agent.record.mode, name(agent.effortOption)]
            .compactMap { $0 }.filter { !$0.isEmpty }
        return Group {
            if !parts.isEmpty {
                Text(parts.joined(separator: " · ")).font(Typo.ui(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }

    private var badges: some View {
        let r = agent.record
        return Group {
            if r.isPinned || r.isBookmarked || r.tag != nil || r.archived {
                FlowRow(spacing: 6) {
                    if r.isPinned { Pill(text: "Pinned", systemImage: "pin.fill") }
                    if r.isBookmarked { Pill(text: "Bookmarked", systemImage: "bookmark.fill") }
                    if r.archived { Pill(text: "Archived", systemImage: "archivebox") }
                    if let tag = r.tag, !tag.isEmpty { TagChip(tag: tag) }
                }
            }
        }
    }

    private var plan: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader("Plan", trailing: "\(agent.plan.filter { $0.status == .completed }.count)/\(agent.plan.count)")
            PlanSteps(plan: agent.plan)
        }
    }

    private func overlapBox(_ overlaps: [Overlap]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Overlap", systemImage: "exclamationmark.triangle.fill").font(Typo.ui(size: 12, weight: .semibold))
                .foregroundStyle(Palette.need)
            ForEach(overlaps.prefix(4)) { o in
                (Text("“\(o.otherTitle)” touched ") + Text(o.path).font(Typo.ui(size: 11.5, design: .monospaced))
                    + Text(Format.ago(o.date) == "now" ? " just now" : " \(Format.ago(o.date)) ago"))
                    .font(Typo.ui(size: 12))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.needBackground, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.need.opacity(0.4)))
    }

    // MARK: Sections

    private var whereAndWhen: some View {
        let r = agent.record
        let schedule = r.scheduleId.flatMap { id in model.store.schedules.first { $0.id == id } }
        return VStack(alignment: .leading, spacing: 7) {
            SectionHeader("Where and when")
            row("Project", r.projectName)
            row("Isolation", r.isolation == .sameDirectory ? r.isolation.label : "\(r.isolation.label) · \(r.workspaceName ?? r.directoryName)")
            row("Directory", Format.tildify(r.cwd))
            row("Started", "\(r.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(Format.agoPhrase(r.createdAt))")
            row("Last activity", Format.agoPhrase(r.lastActivityAt))
            if let schedule { row("Started by", "\(schedule.name) · \(schedule.spec)") }
        }
    }

    private var tokens: some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionHeader("Tokens and trend")
            if log.isEmpty {
                Text(agent.sessionId == nil ? "No session yet" : "No log yet").font(Typo.ui(size: 12)).foregroundStyle(.tertiary)
            } else {
                row("Input", Self.count(log.inputTokens))
                row("Output", Self.count(log.outputTokens))
                row("Cache read", Self.count(log.cacheRead))
                row("Cache write", Self.count(log.cacheWrite))
                if let hit = log.cacheHit {
                    row("Cache hit", "\(Int((hit * 100).rounded()))%")
                    Meter(fraction: hit, height: 4)
                }
                if log.thinkingSeconds > 0 { row("Thinking", Format.duration(TimeInterval(log.thinkingSeconds))) }
                if log.speed != nil || log.serviceTier != nil {
                    row("Speed · tier", [log.speed, log.serviceTier].compactMap { $0 }.joined(separator: " · "))
                }
            }
            let turnCosts = costPerTurn
            if turnCosts.count >= 2 {
                caption("Cost per turn")
                StackedBars(bars: costSplit(turnCosts))
                HStack(spacing: 10) {
                    legend("Cache read", .green)
                    legend("Cache write", .orange)
                    legend("Input and output", .secondary)
                }
                Text("Split is estimated from token counts and price ratios.").font(Typo.ui(size: 10)).foregroundStyle(.tertiary)
            }
            if log.context.count >= 2 {
                caption("Context over the session")
                LineChart(values: log.context.map(Double.init), color: Color.accentColor)
            }
        }
    }

    /// Cumulative cost differences between the turns that reported usage.
    private var costPerTurn: [Double] {
        var previous = 0.0
        return (agent.record.turnCosts ?? [:]).sorted { $0.key < $1.key }.map { _, total in
            defer { previous = total }
            return max(0, total - previous)
        }
    }

    private func legend(_ text: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 1).fill(color).frame(width: 8, height: 8)
            Text(text).font(Typo.ui(size: 10)).foregroundStyle(.secondary)
        }
    }

    /// Each turn's cost split into cache read, cache write and the rest. Uses the log's per-turn tokens when
    /// its turns line up with the costed ones; otherwise the whole session's token mix for every turn.
    private func costSplit(_ costs: [Double]) -> [StackedBars.Bar] {
        let perTurn = log.turns.count == costs.count
        let overall = log.turns.reduce(TurnUsage(), +).costShares
        return costs.enumerated().map { i, cost in
            let s = (perTurn ? log.turns[i].costShares : nil) ?? overall ?? (0, 0, 1)
            return StackedBars.Bar(read: cost * s.read, write: cost * s.write, normal: cost * s.normal)
        }
    }

    private var activity: some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionHeader("Tools, repos, skills, MCP", trailing: tools.total > 0 ? "\(tools.total) calls" : nil)
            if tools.total == 0 {
                Text(agent.isReplaying ? "Loading session…" : "No tool calls yet").font(Typo.ui(size: 12)).foregroundStyle(.tertiary)
            } else {
                FlowRow(spacing: 6) {
                    ForEach(tools.byKind, id: \.kind) { Pill(text: "\(Self.label($0.kind)) \($0.count)") }
                    if tools.failed > 0 { Pill(text: "\(tools.failed) failed", style: .need) }
                }
            }
            if !tools.slowest.isEmpty {
                caption("Slowest")
                ForEach(Array(tools.slowest.enumerated()), id: \.offset) { _, t in row(t.title, Format.duration(t.seconds)) }
            }
            if !touched.isEmpty {
                caption("Other repos and directories")
                ForEach(touched) { d in
                    row(Format.tildify(d.root), Self.touchSummary(d), truncate: .head)
                }
            }
            let skills = tools.skills.merging(log.skills) { max($0, $1) }
            if !skills.isEmpty {
                caption("Skills")
                FlowRow(spacing: 6) {
                    ForEach(skills.keys.sorted(), id: \.self) { Pill(text: skills[$0]! > 1 ? "\($0) ×\(skills[$0]!)" : $0, style: .mono) }
                }
            }
            if !tools.mcp.isEmpty {
                caption("MCP")
                ForEach(tools.mcp, id: \.server) { row($0.server, "\($0.count) call\($0.count == 1 ? "" : "s")") }
            }
        }
    }

    private var environment: some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionHeader("Environment")
            row("direnv", Self.envText(agent.envState))
            if let v = log.version { row("Claude Code", v) }
            if let v = Self.adapterVersion { row("Adapter", "claude-agent-acp \(v)") }
        }
    }

    private var identifiers: some View {
        let sid = agent.sessionId
        let file = sid.flatMap { SessionLog.file(sessionId: $0, cwd: agent.record.cwd) }
        return VStack(alignment: .leading, spacing: 7) {
            SectionHeader("Session")
            row("Session", sid ?? "Not started", truncate: .middle)
            if let file { row("Log", Format.tildify(file.path), truncate: .head) }
            HStack(spacing: 6) {
                if let sid {
                    Button("Copy resume command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("cd \(Self.quote(agent.record.cwd)) && claude --resume \(sid)", forType: .string)
                    }
                }
                if let file { Button("Reveal log") { NSWorkspace.shared.activateFileViewerSelecting([file]) } }
                Button("Export…") { exportOpen = true }
                    .popover(isPresented: $exportOpen, arrowEdge: .bottom) { ChatExportPopover(agent: agent, isPresented: $exportOpen) }
            }
            .buttonStyle(.dashy).controlSize(.small)
        }
    }

    // MARK: Pieces

    private func row(_ k: String, _ v: String, truncate: Text.TruncationMode = .tail) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(k).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
            Text(v).lineLimit(1).truncationMode(truncate).textSelection(.enabled)
        }
        .font(Typo.ui(size: 12))
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(Typo.ui(size: 11)).foregroundStyle(.tertiary).padding(.top, 3)
    }

    static func count(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000) : Format.tokens(n)
    }

    static func label(_ kind: ToolKind) -> String {
        switch kind {
        case .execute: return "run"
        case .switchMode: return "mode"
        default: return kind.rawValue
        }
    }

    static func touchSummary(_ d: TouchedDirectory) -> String {
        var parts: [String] = []
        if d.edits > 0 { parts.append("\(d.edits) edit\(d.edits == 1 ? "" : "s")") }
        if d.commands > 0 { parts.append("\(d.commands) cmd\(d.commands == 1 ? "" : "s")") }
        if d.reads > 0 { parts.append("\(d.reads) read\(d.reads == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    static func envText(_ s: EnvState) -> String {
        switch s {
        case .off: return "not used"
        case .loading: return "loading…"
        case .loaded(let vars): return "loaded · \(vars) vars"
        case .blocked(let root): return "blocked · run direnv allow in \(Format.tildify(root))"
        case .failed(_, let message): return "failed · \(message)"
        case .stale: return "changed since start"
        }
    }

    static func quote(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// The installed adapter's version, from its package.json next to the binary the app uses.
    static let adapterVersion: String? = {
        let pkg = URL(fileURLWithPath: DashyPaths.bundledAdapter).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("@agentclientprotocol/claude-agent-acp/package.json")
        guard let data = try? Data(contentsOf: pkg), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["version"] as? String
    }()
}

/// Bars for a short series, scaled to its largest value.
private struct Sparkline: View {
    let values: [Double]
    let color: Color

    var body: some View {
        let top = max(values.max() ?? 0, 0.0001)
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, v in
                RoundedRectangle(cornerRadius: 1).fill(color).frame(maxWidth: 14, minHeight: 1)
                    .frame(height: max(1, 34 * v / top))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 34, alignment: .bottomLeading)
    }
}

/// One bar per turn, stacked from the bottom: normal, cache write, cache read.
private struct StackedBars: View {
    struct Bar { var read: Double; var write: Double; var normal: Double
        var total: Double { read + write + normal } }
    let bars: [Bar]

    var body: some View {
        let top = max(bars.map(\.total).max() ?? 0, 0.0001)
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(bars.enumerated()), id: \.offset) { _, b in
                VStack(spacing: 0) {
                    Rectangle().fill(Color.green).frame(height: 34 * b.read / top)
                    Rectangle().fill(Color.orange).frame(height: 34 * b.write / top)
                    Rectangle().fill(Color.secondary).frame(height: max(1, 34 * b.normal / top))
                }
                .clipShape(RoundedRectangle(cornerRadius: 1))
                .frame(maxWidth: 14)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 34, alignment: .bottomLeading)
    }
}

/// A line with a faint fill under it for a short series, from zero to its largest value.
private struct LineChart: View {
    let values: [Double]
    let color: Color

    var body: some View {
        GeometryReader { g in
            let top = max(values.max() ?? 0, 0.0001)
            let step = values.count > 1 ? g.size.width / CGFloat(values.count - 1) : 0
            let points = values.enumerated().map {
                CGPoint(x: CGFloat($0.offset) * step, y: g.size.height - g.size.height * CGFloat($0.element / top))
            }
            ZStack {
                Path { p in
                    guard let first = points.first, let last = points.last else { return }
                    p.move(to: CGPoint(x: first.x, y: g.size.height))
                    points.forEach { p.addLine(to: $0) }
                    p.addLine(to: CGPoint(x: last.x, y: g.size.height))
                    p.closeSubpath()
                }
                .fill(color.opacity(0.12))
                Path { p in
                    guard let first = points.first else { return }
                    p.move(to: first)
                    points.dropFirst().forEach { p.addLine(to: $0) }
                }
                .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 34, maxHeight: 34)
    }
}

/// A subagent's own transcript, read-only, in a sheet over the window.
struct SubagentSheet: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                StateDot(state: agent.state, size: 7)
                Text(agent.subagentLabel).font(Typo.ui(size: 14, weight: .semibold)).lineLimit(1)
                Spacer()
                if agent.subagentState != nil {
                    Pill(text: agent.subagentStatus.label, style: agent.subagentStatus == .running ? .accent : .plain)
                }
                Button("Done") { model.viewedSubagent = nil }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            Divider()
            if agent.entries.isEmpty {
                Text("No messages yet").font(Typo.ui(size: 12)).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TranscriptView(agent: agent)
            }
        }
        .frame(minWidth: 640, idealWidth: 760, minHeight: 480, idealHeight: 640)
    }
}

/// The agent's plan steps with their states. Used in the Session tab and the pane header's plan popover.
struct PlanSteps: View {
    let plan: [PlanEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(plan.enumerated()), id: \.offset) { _, e in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Group {
                        switch e.status {
                        case .completed: Text("✓").foregroundStyle(Palette.work)
                        case .inProgress: Text("◐").foregroundStyle(.primary)
                        case .pending: Text("○").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 14)
                    Text(e.content)
                        .font(Typo.ui(size: 12.5, weight: e.status == .inProgress ? .semibold : .regular))
                        .foregroundStyle(e.status == .pending ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(Typo.ui(size: 11))
            }
        }
    }
}
