import DashyCore
import SwiftUI

struct TranscriptView: View {
    let agent: AgentSession
    /// Tighter padding for Overview's right pane.
    var compact = false
    @Environment(AppModel.self) private var model
    @ViewState private var finding = false
    @ViewState private var query = ""
    @ViewState private var matchIndex = 0
    /// The entry a jump from outside the chat just scrolled to, washed for a moment so it can be found.
    @ViewState private var jumpFlash: String?
    @FocusState private var findFocused: Bool
    /// Focus mode: the ids of the step rows opened to show their tool calls.
    @ViewState private var expandedRuns: Set<String> = []
    /// Only the newest entries are laid out; the stack isn't lazy, so a long chat would cost every row on every update.
    @ViewState private var windowSize: Int
    private static let initialWindow = 10
    private static let pageSize = 120
    private static let scrollPage = 20
    static let contentSpace = "chatContent"
    private struct ScrollMetrics: Equatable { var offset: CGFloat; var height: CGFloat; var atBottom: Bool }
    /// A bottom anchor keeps the distance to the bottom edge when content grows, which drags a reader who
    /// scrolled up along with every new message. So it only applies while at the bottom; otherwise the
    /// top edge stays put.
    @ViewState private var atBottom: Bool
    @ViewState private var position = ScrollPosition()
    /// You scrolled while a message was being read, so the chat stops following the voice.
    @ViewState private var followPaused = false
    /// Where each row sits in the content, and which row is the scroll anchor (see `rowMoved`).
    @ViewState private var rows = RowFrames()
    /// Earlier entries were just asked for and haven't been laid out yet; stops the next scroll tick asking again.
    @ViewState private var loadPending = false
    @ViewState private var loadToken = 0
    /// The offset to go back to, from `TranscriptMemory`, applied once the restored rows have been laid out.
    @ViewState private var pendingRestore: CGFloat?
    /// False until the first layout has settled; the geometry handler ignores scroll changes before then.
    @ViewState private var settled = false
    /// Entries in the chat when you scrolled up; more than that puts a dot on "↓ Latest".
    @ViewState private var countWhenLeft: Int?
    /// The chat was scrolled a moment ago: the chat rail shows in full colour for a second after.
    @ViewState private var railAwake = false
    @ViewState private var railWakeToken = 0

    init(agent: AgentSession, compact: Bool = false) {
        self.agent = agent
        self.compact = compact
        // The pane is rebuilt for every agent. Always open at the newest entries: restoring an old scroll
        // position loaded a long stretch of history and could land on very old messages.
        _windowSize = ViewState(initialValue: Self.initialWindow)
        _atBottom = ViewState(initialValue: true)
    }

    /// " · 14:32 · 3m 10s" for each turn-end divider: when the turn ended and how long it ran, from the user
    /// message with the same turn number (or the wakeup that started a self-woken turn). Turn-end rows only exist
    /// for turns that ran live, so their dates are real; a replayed history has none, so no stamp is invented.
    /// Only rows from `from` on are drawn, so the scan starts at the first entry of that row's turn (it holds the
    /// turn's start) instead of walking the whole transcript on every streamed update.
    static func turnStamps(_ entries: [TranscriptEntry], from: Int = 0) -> [String: String] {
        var out: [String: String] = [:]
        var userAt: [Int: Date] = [:]
        var wakeupAt: Date?
        var start = min(max(0, from), entries.count)
        if start < entries.count {
            let turn = entries[start].turn
            while start > 0, entries[start - 1].turn == turn { start -= 1 }
        }
        for e in entries[start...] {
            switch e.kind {
            case .user where e.id != "subagent-prompt":
                if userAt[e.turn] == nil { userAt[e.turn] = e.date }
            case .notice(let severity) where severity == "wakeup":
                if wakeupAt == nil { wakeupAt = e.date }
            case .turnEnd:
                var s = " · " + Self.clock(e.date)
                if let start = wakeupAt ?? userAt[e.turn], e.date.timeIntervalSince(start) >= 1 {
                    s += " · " + Format.duration(e.date.timeIntervalSince(start))
                }
                out[e.id] = s
                wakeupAt = nil
            default: break
            }
        }
        return out
    }

    static let focusSteps = "focus-steps"

    /// Focus mode: each run of tool calls and thoughts becomes one `focus-steps` row ("Worked 14s · 4 steps ·
    /// 1 file edited"), and the plain end-of-turn dividers go. A run in `expanded` (by its row's id) keeps its
    /// entries under the row. Messages, notices, errors, summaries and cancelled-turn dividers stay.
    static func focusFold(_ entries: [TranscriptEntry], tools: [String: ToolCallState], expanded: Set<String>) -> [TranscriptEntry] {
        var out: [TranscriptEntry] = []
        var run: [TranscriptEntry] = []
        func flush(next: TranscriptEntry?) {
            defer { run = [] }
            guard let first = run.first else { return }
            let calls = run.compactMap { $0.toolCallId.flatMap { tools[$0] } }
            guard !calls.isEmpty else { return } // thoughts alone aren't worth a row
            var parts: [String] = []
            var end = next?.date
            if let last = run.last, case .turnEnd = last.kind { end = last.date }
            let live = end == nil
            if let end, end.timeIntervalSince(first.date) >= 1 {
                parts.append("Worked " + Format.duration(end.timeIntervalSince(first.date)))
            } else {
                parts.append(live ? "Working" : "Worked")
            }
            parts.append("\(calls.count) step" + (calls.count == 1 ? "" : "s"))
            let edits = calls.filter { $0.kind == .edit }
            if !edits.isEmpty {
                let files = Set(edits.flatMap { $0.locations.map(\.path) }).count
                let n = files > 0 ? files : edits.count
                parts.append("\(n) file" + (n == 1 ? "" : "s") + " edited")
            }
            if calls.contains(where: { $0.status == .failed }) { parts.append("some failed") }
            let id = "focus-" + first.id
            out.append(TranscriptEntry(id: id, kind: .notice(severity: focusSteps), text: parts.joined(separator: " · "),
                                       date: first.date, turn: first.turn))
            if expanded.contains(id) { out += run.filter { if case .turnEnd = $0.kind { return false } else { return true } } }
        }
        for e in entries {
            switch e.kind {
            case .tool where e.toolCallId.flatMap({ tools[$0] })?.inlineWidget != nil:
                flush(next: e) // an inline widget is a result, never folded into a run
                out.append(e)
            case .tool, .thought: run.append(e)
            case .turnEnd(let stop) where stop == .endTurn: run.append(e) // dropped with its run, never shown
            default:
                flush(next: e)
                out.append(e)
            }
        }
        flush(next: nil)
        return out
    }

    private static let clockFormat: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
    private static let dayClockFormat: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEE HH:mm"; return f }()
    private static func clock(_ d: Date) -> String {
        (Calendar.current.isDateInToday(d) ? clockFormat : dayClockFormat).string(from: d)
    }

    /// Messages containing the query, in order.
    private var matches: [String] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard finding, !q.isEmpty else { return [] }
        return agent.shownEntries.filter { e in
            switch e.kind {
            case .user, .agent, .thought, .notice, .summary: return e.text.localizedCaseInsensitiveContains(q)
            default: return false
            }
        }.map(\.id)
    }

    /// Scroll anchoring. The row at the top of the viewport is the anchor; whenever layout moves it (earlier entries
    /// loaded above it, or a row above it grew once its image, file or diagram loaded) the offset follows by the
    /// same amount, so what you are reading stays where it was. Growth below the viewport moves nothing, and at the
    /// bottom the bottom anchor does the job.
    private func rowMoved(_ id: String, _ frame: CGRect) {
        let prev = rows.frames[id]
        rows.frames[id] = frame
        guard let prev, id == rows.anchorId, settled, !atBottom, pendingRestore == nil else { return }
        let shift = frame.minY - prev.minY
        guard abs(shift) > 0.5 else { return }
        rows.offset += shift
        loadPending = false
        position.scrollTo(y: rows.offset)
    }

    /// The first row that ends below the top edge of the viewport, from the frames laid out so far.
    private func anchorRow(at offset: CGFloat, in ids: [String]) -> String? {
        let top = offset - (compact ? 10 : 16)
        return ids.first { (rows.frames[$0]?.maxY ?? .infinity) > top }
    }

    private func noteLoad() {
        loadPending = true
        loadToken += 1
        let token = loadToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { if loadToken == token { loadPending = false } }
    }

    private func step(_ delta: Int, _ ids: [String], _ proxy: ScrollViewProxy) {
        guard !ids.isEmpty else { return }
        matchIndex = (matchIndex + delta + ids.count) % ids.count
        let id = ids[matchIndex]
        let entries = agent.shownEntries
        if let i = entries.firstIndex(where: { $0.id == id }), entries.count - i > windowSize {
            // The match is above the window: show it, then scroll once it has been laid out.
            windowSize = entries.count - i + 10
            DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) }
        } else {
            withAnimation { proxy.scrollTo(id, anchor: .center) }
        }
    }

    private func findBar(_ ids: [String], _ proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 8) {
            Icon("magnifyingglass", size: .small, role: .faint, framed: false)
            TextField("Find in chat", text: $query).textFieldStyle(.plain)
                .focused($findFocused)
                .onChange(of: query) { _, _ in matchIndex = -1; step(1, matches, proxy) }
                .onKeyPress(.return, phases: .down) { press in
                    step(press.modifiers.contains(.shift) ? -1 : 1, ids, proxy)
                    return .handled
                }
                .onKeyPress(.escape) { finding = false; return .handled }
            if !query.isEmpty {
                Text(ids.isEmpty ? "No matches" : "\(matchIndex + 1) of \(ids.count)")
                    .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).monospacedDigit()
            }
            IconButton("chevron.up", help: "Previous match", size: .small) { step(-1, ids, proxy) }
            IconButton("chevron.down", help: "Next match", size: .small) { step(1, ids, proxy) }
            IconButton("xmark", help: "Close", size: .small) { finding = false }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator))
        .padding(.horizontal, 14).padding(.top, 8)
    }

    var body: some View {
        // A resumed session replays its whole history. The replay isn't shown as it streams in; the log
        // preview stays visible (see `shownEntries`) under a loading bar until the finished transcript lands.
        do {
            let ids = matches
            let matchPos = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
            // A subagent's session never contains the prompt it was given, so show it as the first user message.
            // Through the feed, so a streaming agent redraws the chat at most ten times a second.
            let feed = TranscriptFeed.feed(for: agent)
            let tools = feed.tools
            let full = agent.subagentPrompt.map { [TranscriptEntry(id: "subagent-prompt", kind: .user, text: $0)] + feed.entries }
                ?? feed.entries
            let all = agent.inFocusMode ? Self.focusFold(full, tools: tools, expanded: expandedRuns) : full
            let hidden = max(0, all.count - windowSize)
            // Once per render, not per row: each per-row check scanned the whole transcript.
            let canRewind = agent.canRewindNow
            // While a turn runs, only what came before it can be branched from: the replies being written aren't in the log.
            let inFlight: Set<String> = {
                guard agent.isWorking, let u = agent.entries.lastIndex(where: { $0.kind == .user }) else { return [] }
                return Set(agent.entries[(u + 1)...].map(\.id))
            }()
            let summarizable = agent.summarizableEntryIds()
            let stamps = Self.turnStamps(all, from: hidden)
            // Messages still waiting in the adapter's queue, and the crash row that offers Continue.
            let queued = agent.queuedEntryIds
            let canWithdraw = !queued.isEmpty && agent.canWithdrawQueued
            let continueId = agent.continueEntryId(in: feed.entries)
            ScrollViewReader { proxy in
            ScrollView {
                // Not lazy: exact heights let the bottom anchor land on the last message straight away
                // instead of scrolling while estimated rows get measured.
                VStack(alignment: .leading, spacing: 12) {
                    if hidden > 0 {
                        Button("Show \(min(hidden, Self.pageSize)) earlier of \(hidden) hidden entries") {
                            windowSize += Self.pageSize
                        }
                        .buttonStyle(.dashyBorderless)
                        .controlSize(.small)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                    }
                    ForEach(hidden > 0 ? Array(all[hidden...]) : all) { e in
                        if case .notice(let sev) = e.kind, sev == Self.focusSteps {
                            FocusStepsRow(text: e.text, open: expandedRuns.contains(e.id)) {
                                if !expandedRuns.insert(e.id).inserted { expandedRuns.remove(e.id) }
                            }
                            .id(e.id)
                            .trackFrame(e.id, rowMoved)
                        } else {
                        EntryView(agent: agent, entry: e, tool: e.toolCallId.flatMap { tools[$0] },
                                  canRewind: canRewind && !inFlight.contains(e.id), canSummarize: summarizable.contains(e.id), turnStamp: stamps[e.id],
                                  queued: queued.contains(e.id), canWithdraw: canWithdraw, offersContinue: continueId == e.id)
                            .equatable()
                            .id(e.id)
                            .trackFrame(e.id, rowMoved)
                            .background {
                                if let i = matchPos[e.id] {
                                    RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(i == matchIndex ? 0.22 : 0.09))
                                        .padding(.horizontal, -6).padding(.vertical, -3)
                                } else if jumpFlash == e.id {
                                    RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.18))
                                        .padding(.horizontal, -6).padding(.vertical, -3)
                                }
                            }
                        }
                    }
                    if let live = agent.liveShell {
                        LiveShellCard(live: live) { model.store.cancelShell(in: agent) }
                    }
                    if agent.isWorking && agent.pending.isEmpty {
                        WorkingIndicator(agent: agent)
                    }
                    if agent.isRewinding {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("Rewinding the conversation…").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, compact ? 14 : 20)
                .padding(.vertical, compact ? 10 : 16)
                .coordinateSpace(.named(Self.contentSpace))
                .frame(maxWidth: 980, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(atBottom ? .bottom : .top)
            .scrollPosition($position)
            // Scrolling near the top pulls in the next page. Once its rows are laid out the offset is
            // shifted by the height they added, in the same pass, so what was on screen stays put.
            .onScrollGeometryChange(for: ScrollMetrics.self) {
                ScrollMetrics(offset: $0.contentOffset.y, height: $0.contentSize.height,
                              atBottom: $0.contentSize.height - $0.contentOffset.y - $0.containerSize.height < 40)
            } action: { _, m in
                // Back to where this chat was left, once its rows have been measured.
                if let y = pendingRestore {
                    guard m.height > 0 else { return }
                    pendingRestore = nil
                    position.scrollTo(y: y)
                    return
                }
                // First layout: the bottom anchor may not be applied yet, so offset 0 isn't "scrolled up".
                if !settled {
                    if atBottom, !m.atBottom { position.scrollTo(edge: .bottom) }
                    return
                }
                if atBottom != m.atBottom, !loadPending {
                    atBottom = m.atBottom
                    countWhenLeft = m.atBottom ? nil : all.count
                    // Back at the bottom: drop the pages loaded while scrolled up, so a long read doesn't leave
                    // hundreds of rows to lay out on every streamed update. The bottom anchor keeps the view still.
                    if m.atBottom, windowSize > Self.initialWindow { windowSize = Self.initialWindow }
                }
                // Only a real scroll picks a new anchor: a layout shift leaves the offset alone until `rowMoved` corrects it.
                let ids = hidden > 0 ? Array(all[hidden...].map(\.id)) : all.map(\.id)
                if abs(m.offset - rows.offset) > 0.5 {
                    rows.offset = m.offset
                    // While earlier entries are being laid out the anchor stays, so the shift is measured on it.
                    if !loadPending { rows.anchorId = anchorRow(at: m.offset, in: ids) }
                } else if rows.anchorId == nil {
                    rows.anchorId = anchorRow(at: m.offset, in: ids)
                }
                if m.offset < 600, hidden > 0, !loadPending {
                    noteLoad()
                    windowSize += Self.scrollPage
                }
            }
            .onAppear {
                DispatchQueue.main.async { position.scrollTo(edge: .bottom) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { settled = true }
            }
            .safeAreaInset(edge: .trailing, spacing: 0) {
                if model.store.settings.showsChatRail, ChatRail.shows(all) { ChatRail(agent: agent, entries: all, awake: railAwake) }
            }
            .overlay(alignment: .bottomTrailing) {
                if !atBottom, pendingRestore == nil {
                    LatestPill(hasNew: all.count > (countWhenLeft ?? all.count)) {
                        withAnimation(.easeOut(duration: 0.2)) { position.scrollTo(edge: .bottom) }
                    }
                    .padding(.trailing, compact ? 14 : 20).padding(.bottom, 10)
                }
            }
            // Sending a message jumps to the very bottom, even from far up the chat.
            .onChange(of: agent.turn) { old, new in
                guard new > old, !agent.isReplaying else { return }
                atBottom = true
                countWhenLeft = nil
                DispatchQueue.main.async { position.scrollTo(edge: .bottom) }
            }
            .overlay(alignment: .top) { if finding { findBar(ids, proxy) } }
            .overlay(alignment: .top) {
                if agent.isReplaying {
                    ProgressView().progressViewStyle(.linear).controlSize(.small)
                        .help("Loading session…")
                }
            }
            // Follow the voice: scroll to the block being read, until you scroll by hand.
            .onChange(of: model.narrator.followTarget) { _, target in
                guard let target, model.store.settings.speechFollows, !followPaused,
                      model.narrator.ownerId == agent.id, model.isShowing(agent) else { return }
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(target, anchor: .center) }
            }
            .onChange(of: model.narrator.messageId) { _, _ in followPaused = false }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting, model.narrator.ownerId == agent.id { followPaused = true }
                railWakeToken += 1
                if phase != .idle {
                    railAwake = true
                } else {
                    let token = railWakeToken
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if railWakeToken == token { railAwake = false } }
                }
            }
            .onChange(of: model.chatJump?.token) { _, _ in
                guard let jump = model.chatJump, jump.agent == agent.id else { return }
                let entries = agent.shownEntries
                guard let i = entries.firstIndex(where: { $0.id == jump.entry }) else { return }
                if entries.count - i > windowSize {
                    // Above the window: show it, then scroll once it has been laid out.
                    windowSize = entries.count - i + 10
                    DispatchQueue.main.async { proxy.scrollTo(jump.entry, anchor: .center) }
                } else {
                    withAnimation { proxy.scrollTo(jump.entry, anchor: .center) }
                }
                jumpFlash = jump.entry
                let token = jump.token
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                    if model.chatJump?.token == token { withAnimation(.easeOut(duration: 0.3)) { jumpFlash = nil } }
                }
            }
            .onChange(of: model.findToken) { _, _ in
                // Only the chat on screen answers; a sheet's transcript would otherwise open one too.
                guard model.isShowing(agent) else { return }
                finding = true
                findFocused = true
            }
            }
        }
    }
}

/// "↓ Latest", floating over a chat scrolled up from the bottom. The dot means entries arrived since.
struct LatestPill: View {
    let hasNew: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if hasNew { Circle().fill(Color.accentColor).frame(width: 6, height: 6) }
                Image(systemName: "arrow.down").font(Typo.ui(size: 10, weight: .semibold))
                Text("Latest").font(Typo.ui(size: 11.5, weight: .medium))
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(.separator))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(hasNew ? "New messages below. Scroll to the latest" : "Scroll to the latest")
    }
}

struct WorkingIndicator: View {
    let agent: AgentSession
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(agent.activityLine).foregroundStyle(.secondary).lineLimit(1)
            if let start = agent.turnStartedAt {
                ElapsedText(since: start).foregroundStyle(.tertiary).monospacedDigit()
            }
            QuietPill(agent: agent)
        }
        .font(Typo.ui(size: 12))
    }
}

/// Content that depends on the clock, redrawn every `interval` seconds by a sleeping task. Use it instead of
/// `TimelineView(.periodic)`: a timeline re-ran its content on every update anywhere in the window, which
/// showed up as a large share of main-thread time while agents streamed.
struct Ticking<Content: View>: View {
    var interval: TimeInterval
    @ViewBuilder var content: (Date) -> Content
    @ViewState private var now = Date()

    var body: some View {
        content(now)
            .task(id: interval) {
                now = Date()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(interval))
                    now = Date()
                }
            }
    }
}

/// "3m 10s" since `since`, ticking once a second. A sleeping task instead of `TimelineView`: a periodic
/// timeline inside the chat re-ran on every streamed update and roughly doubled the main-thread cost of the
/// transcript (measured with `dashy --bench --bench-only stream`).
struct ElapsedText: View {
    let since: Date
    var interval: TimeInterval = 1
    @ViewState private var now = Date()

    var body: some View {
        Text(Format.duration(max(0, now.timeIntervalSince(since))))
            .task(id: since) {
                now = Date()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(interval))
                    now = Date()
                }
            }
    }
}

/// One transcript row. Equatable on its inputs, so a streamed chunk or a tool update re-renders only the
/// row it touched; the tool is passed in because reading `agent.tools` here made every tool row observe
/// every tool.
/// A user message: plain text, except that a line of only `![alt](src)` shows the image.
struct UserText: View {
    let text: String

    private enum Piece: Hashable { case text(String), image(alt: String, src: String) }

    private var pieces: [Piece] {
        var out: [Piece] = []
        var run: [String] = []
        func flush() { if !run.isEmpty { out.append(.text(run.joined(separator: "\n"))); run = [] } }
        for line in text.components(separatedBy: "\n") {
            if let (alt, src) = MarkdownParser.imageLine(line.trimmingCharacters(in: .whitespaces)) {
                flush()
                out.append(.image(alt: alt, src: src))
            } else {
                run.append(line)
            }
        }
        flush()
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(pieces.enumerated()), id: \.offset) { _, p in
                switch p {
                case .text(let t): Text(t)
                case .image(let alt, let src): MarkdownImage(alt: alt, src: src)
                }
            }
        }
        .textSelection(.enabled)
    }
}

struct EntryView: View, Equatable {
    let agent: AgentSession
    let entry: TranscriptEntry
    var tool: ToolCallState?
    /// From the transcript, computed once per render (see `summarizableEntryIds`).
    var canRewind = false
    var canSummarize = false
    /// On a turn-end divider: " · 14:32 · 3m 10s" (see `TranscriptView.turnStamps`).
    var turnStamp: String?
    /// A user message still waiting in the adapter's queue (`AgentSession.queuedEntryIds`).
    var queued = false
    /// Edit and Remove are offered on queued messages (`AgentSession.canWithdrawQueued`).
    var canWithdraw = false
    /// The "Adapter exited… interrupted" row that shows the Continue chip (`AgentSession.continueEntryId`).
    var offersContinue = false

    nonisolated static func == (a: EntryView, b: EntryView) -> Bool {
        a.agent === b.agent && a.entry == b.entry && a.tool == b.tool
            && a.canRewind == b.canRewind && a.canSummarize == b.canSummarize && a.turnStamp == b.turnStamp
            && a.queued == b.queued && a.canWithdraw == b.canWithdraw && a.offersContinue == b.offersContinue
    }
    @Environment(AppModel.self) private var model
    @ViewState private var thoughtOpen = false
    @ViewState private var hovering = false
    @ViewState private var confirmSummarize = false
    /// Later messages, counted when the pointer enters (it is O(n), so never per render) for the From-here menu's header.
    @ViewState private var laterCount = 0
    /// The From-here menu was clicked: its button stays visible while the menu is open, since the pointer leaves the row
    /// for the menu and the row stops being hovered.
    @ViewState private var menuTouched = false
    /// Edit or Remove on a queued message, waiting for the second click (both stop the running turn).
    @ViewState private var withdrawArmed: WithdrawAction?

    enum WithdrawAction { case edit, remove }

    var body: some View {
        switch entry.kind {
        case .user where entry.shell != nil:
            ShellCard(run: entry.shell!)
        case .notice where entry.shell != nil:
            ShellCard(run: entry.shell!, contextOnly: !entry.shell!.cancelled,
                      onSend: entry.shell!.cancelled ? { model.store.sendShellOutput(entry.shell!, to: agent) } : nil)
        case .user:
            HStack {
                Spacer(minLength: 80)
                VStack(alignment: .trailing, spacing: 4) {
                    if let cs = ChatCards.reviewComments(in: entry.text) {
                        SentReviewCard(agent: agent, comments: cs)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(Palette.subtle, in: RoundedRectangle(cornerRadius: 12))
                            .opacity(queued ? 0.55 : 1)
                    } else if let m = ChatCards.agentMessage(in: entry.text) {
                        AgentMessageCard(message: m)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(Palette.subtle, in: RoundedRectangle(cornerRadius: 12))
                            .opacity(queued ? 0.55 : 1)
                    } else if !entry.text.isEmpty {
                        UserText(text: entry.text)
                            .environment(\.viewerAgent, agent)
                            .accessibilityElement(children: .combine)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Palette.subtle, in: RoundedRectangle(cornerRadius: 12))
                            .opacity(queued ? 0.55 : 1)
                    }
                    if !entry.images.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(entry.images) { img in EntryImageView(image: img, agent: agent) }
                        }
                        .opacity(queued ? 0.55 : 1)
                    }
                    if queued {
                        Text("queued").font(Typo.ui(size: 10.5)).foregroundStyle(.secondary)
                            .help("Sent while the agent works. The agent takes it in at its next step or when the turn ends.")
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    hoverActions {
                        if queued { queuedActions }
                        copyButton
                        fromHereMenu
                    }
                    .padding(.trailing, 6).padding(.bottom, 4)
                }
            }
            .onHover { hovering = $0; if $0 { laterCount = laterMessages; menuTouched = false } else { withdrawArmed = nil } }
        case .agent:
            // The actions float over the message's bottom corner instead of taking a row of their own, which
            // left an empty band under every message.
            NarratedMarkdown(entryId: entry.id, text: entry.text)
                .environment(\.viewerAgent, agent)
                // One accessibility element per message, not one per paragraph, span and code line: with an accessibility
                // client attached SwiftUI walks the whole tree on every layout pass (see hangs.log, 2026-12-08).
                .accessibilityElement(children: .combine)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .bottomTrailing) {
                    if entry.messageId != nil {
                        hoverActions {
                            copyButton
                            ListenButton(agent: agent, entry: entry, hovering: hovering)
                            fromHereMenu
                        }
                    }
                }
                .onHover { hovering = $0; if $0 { laterCount = laterMessages; menuTouched = false } }
                .confirmationDialog("Summarize everything after this reply?", isPresented: $confirmSummarize) {
                    Button("Summarize") { model.summarize(agent, from: entry.id) }
                } message: {
                    Text("The agent writes a summary, and the later messages are replaced by it. The full conversation stays in Versions.")
                }
        case .thought:
            DisclosureGroup(isExpanded: $thoughtOpen) {
                Text(entry.text).font(Typo.ui(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Label(thoughtOpen ? "Thinking" : (entry.text.split(separator: "\n").first.map(String.init) ?? "Thinking"),
                      systemImage: "brain")
                    .font(Typo.ui(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
        case .tool:
            if let t = tool { ToolCallView(agent: agent, tool: t) }
        case .notice(let severity) where severity == "wakeup":
            WakeupDivider(text: entry.text)
        case .notice(let severity) where severity == "subagent-done" || severity == "subagent-failed":
            SubagentDoneDivider(text: entry.text, failed: severity == "subagent-failed") {
                guard let id = UUID(uuidString: String(entry.id.dropFirst("subagent-done-".count))) else { return }
                model.openSubagent[agent.id] = id
                model.agentTabs[agent.id] = .subagents
            }
        case .notice(let severity):
            Label(entry.text, systemImage: severity == "error" ? "xmark.octagon" : severity == "warning" ? "exclamationmark.triangle" : "info.circle")
                .font(Typo.ui(size: 12))
                .foregroundStyle(severity == "error" ? Palette.error : .secondary)
        case .compaction:
            CompactionRow(agent: agent, entry: entry)
        case .summary:
            SummaryBlock(agent: agent, entry: entry)
        case .error:
            VStack(alignment: .leading, spacing: 6) {
                Label(entry.text, systemImage: "exclamationmark.triangle.fill")
                    .font(Typo.ui(size: 12.5)).foregroundStyle(Palette.error).textSelection(.enabled)
                if offersContinue {
                    // Only on the latest crash row, while the agent is idle and nothing was sent since. Nothing
                    // is sent until you click.
                    Button { model.store.continueInterrupted(agent) } label: {
                        Label("Continue", systemImage: "play.fill")
                    }
                    .buttonStyle(.dashy).controlSize(.small)
                    .help("Send “\(AgentSession.continuePrompt)”")
                }
            }
        case .turnEnd(let stop):
            HStack(spacing: 8) {
                Rectangle().fill(Palette.line).frame(height: 1)
                Text(turnEndLabel(stop) + (turnStamp ?? "")).font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary)
                    .monospacedDigit().fixedSize()
                Rectangle().fill(Palette.line).frame(height: 1)
            }
        }
    }

    /// The hover buttons of a message, floated over its corner on a card so they stay readable over text.
    /// They take no layout space; each button is invisible and inert until the row is hovered.
    private func hoverActions<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        let active = hovering || menuTouched || withdrawArmed != nil
        return HStack(spacing: 10) { content() }
            .padding(.horizontal, 8)
            .background(Palette.card.opacity(active ? 0.95 : 0), in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.line.opacity(active ? 1 : 0)))
    }

    /// Hover action that copies the message as markdown (plain text) and as rich text (HTML and RTF).
    /// Always laid out, like the others, so hovering never moves the message.
    private var copyButton: some View {
        CopyButton(help: "Copy as markdown and rich text") { NSPasteboard.general.setMarkdown(entry.text) }
            .opacity(hovering ? 1 : 0)
            .allowsHitTesting(hovering)
    }

    /// On hover, Edit and Remove for a queued message. The adapter can only drop a queued
    /// message by cancelling, which stops the running turn too, so both ask for a second click.
    @ViewBuilder private var queuedActions: some View {
        if canWithdraw {
            let shown = hovering || withdrawArmed != nil
            Group {
                if let a = withdrawArmed {
                    Button(a == .edit ? "Stop the turn and edit? Click again" : "Stop the turn and remove? Click again") {
                        withdraw(a)
                    }
                    .foregroundStyle(Palette.error)
                } else {
                    Button("Edit") { withdrawArmed = .edit }
                    Button("Remove") { withdrawArmed = .remove }
                }
            }
            .buttonStyle(.dashyBorderless).controlSize(.small)
            .help("Taking a queued message back cancels the running turn; your other queued messages are sent again, in order.")
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(shown)
        }
    }

    private func withdraw(_ a: WithdrawAction) {
        withdrawArmed = nil
        guard let taken = agent.withdrawQueued(entry.id), a == .edit else { return }
        let back = Attachment.decompose(taken.blocks)
        let existing = model.drafts[agent.id] ?? ""
        model.drafts[agent.id] = existing.isEmpty ? back.text : back.text + "\n\n" + existing
        if !back.attachments.isEmpty { model.attachments[agent.id, default: []] += back.attachments }
        model.composerFocusToken += 1
    }

    /// Messages after this one. O(n), so only read it when a button is armed or clicked, never per row per render.
    private var laterMessages: Int {
        agent.entries.drop { $0.id != entry.id }.dropFirst().filter { $0.kind == .user || $0.kind == .agent }.count
    }

    /// The one hover action besides Copy and Listen: a menu of what you can do from this message. Everything you leave
    /// stays in the card's Versions, so nothing here asks for a second click except Summarize, which costs a turn.
    /// The button is always laid out (just invisible) so hovering never moves the message.
    @ViewBuilder private var fromHereMenu: some View {
        if canRewind {
            let isUser = entry.kind == .user
            let shown = hovering || menuTouched
            Menu {
                Section(isUser ? "Before this message · \(laterCount + 1) message\(laterCount == 0 ? "" : "s") from here"
                               : "From this reply · \(laterCount == 0 ? "no later messages" : "\(laterCount) later message\(laterCount == 1 ? "" : "s")")") {
                    Button(isUser ? "Rewind to before this" : "Rewind here") { model.rewind(agent, at: entry.id) }
                    if !isUser {
                        Button("Summarize from here") { confirmSummarize = true }
                            .disabled(!canSummarize)
                    }
                }
                Section {
                    Button("Fork here") { model.forkHere(agent, at: entry.id) }
                    Button("Fork to card") { model.forkToCard(agent, at: entry.id) }
                }
            } label: {
                HStack(spacing: 4) {
                    Label("From here", systemImage: "arrow.triangle.branch")
                    Image(systemName: "chevron.down").font(Typo.ui(size: 8, weight: .semibold))
                }
            }
            // Built like Copy and Listen next to it, so it doesn't read as disabled.
            .menuStyle(.button)
            .buttonStyle(.dashyBorderless)
            .controlSize(.small)
            .foregroundStyle(.secondary)
            .menuIndicator(.hidden)
            .fixedSize()
            .simultaneousGesture(TapGesture().onEnded { menuTouched = true })
            .task(id: menuTouched) {
                guard menuTouched else { return }
                try? await Task.sleep(for: .seconds(15))
                menuTouched = false
            }
            .help("Rewind, summarize or fork from this message. What you leave stays in Versions, and your files stay as they are.")
            .opacity(shown ? 1 : 0)
        }
    }

    private func turnEndLabel(_ s: StopReason) -> String {
        switch s {
        case .endTurn: return "turn \(entry.turn) done"
        case .cancelled: return "cancelled"
        case .maxTokens: return "stopped: max tokens"
        case .maxTurnRequests: return "stopped: too many requests"
        case .refusal: return "refused"
        }
    }
}

// MARK: - Summary

/// The summary that replaced a part of the conversation (see `ConversationSummary`). It stays on screen after it
/// has been sent; until then it says it will go with the next message.
struct SummaryBlock: View {
    let agent: AgentSession
    let entry: TranscriptEntry
    @ViewState private var expanded = false

    private var waiting: Bool {
        agent.record.pendingSummary != nil && agent.entries.last { $0.kind == .summary }?.id == entry.id
    }

    /// Collapsed, only the first lines show. Cutting the text is safer than clipping the view, which squeezes
    /// wrapping text into ellipses instead of cutting it off.
    private static let previewLines = 8
    private var lines: [Substring] { entry.text.split(separator: "\n", omittingEmptySubsequences: false) }
    private var isLong: Bool { lines.count > Self.previewLines }
    private var shown: String {
        isLong && !expanded ? lines.prefix(Self.previewLines).joined(separator: "\n") + "\n…" : entry.text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label("Summary of earlier work", systemImage: "text.alignleft")
                    .font(Typo.ui(size: 12, weight: .semibold))
                Spacer(minLength: 8)
                Text(waiting ? "Goes to the agent with your next message" : "Sent to the agent")
                    .font(Typo.ui(size: 11))
                    .foregroundStyle(waiting ? Palette.need : Color.secondary)
            }
            MarkdownText(text: shown)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isLong {
                Button(expanded ? "Show less" : "Show all") { expanded = !expanded }
                    .buttonStyle(.dashyBorderless)
                    .controlSize(.small)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(Palette.accentSoft, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
    }
}

// MARK: - Tool calls

struct ToolCallView: View {
    let agent: AgentSession
    let tool: ToolCallState
    @Environment(AppModel.self) private var model

    /// Opened or closed by hand; kept per agent in `TranscriptMemory`, so it survives switching agents.
    private var expanded: Bool? { TranscriptMemory.shared.expanded(agent.id, tool.id) }
    private var isOpen: Bool { expanded ?? defaultOpen }

    /// The subagent this row announces (the synthetic `subagent-<sid>` row `AgentSession` adds).
    private var linkedSubagent: AgentSession? {
        guard tool.id.hasPrefix("subagent-") else { return nil }
        return agent.descendants.map(\.session).first { "subagent-\($0.sessionId ?? "")" == tool.id }
    }

    private var defaultOpen: Bool {
        if tool.status == .failed { return true }
        if !tool.diffs.isEmpty { return tool.diffStats.added + tool.diffStats.removed <= 40 }
        if tool.toolName == "Bash" || tool.kind == .execute { return tool.isRunning }
        return false
    }

    var body: some View {
        if let w = tool.inlineWidget {
            InlineWidgetView(agent: agent, widget: w)
        } else if tool.toolName?.hasSuffix("send_agent_message") == true, tool.rawInput?["text"]?.stringValue != nil {
            AgentSentCard(agent: agent, tool: tool).padding(.vertical, 2)
        } else if tool.toolName?.hasSuffix("reply_to_comment") == true, tool.rawInput?["text"]?.stringValue != nil {
            CommentReplyCard(agent: agent, tool: tool).padding(.vertical, 2)
        } else {
            toolCard
        }
    }

    private var toolCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                if let c = linkedSubagent {
                    model.openSubagent[agent.id] = c.id
                    model.agentTabs[agent.id] = .subagents
                } else {
                    TranscriptMemory.shared.setExpanded(agent.id, tool.id, !isOpen)
                }
            } label: { header }
                .buttonStyle(.plain)
            if isOpen, linkedSubagent == nil { details }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .card()
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).frame(width: 16).foregroundStyle(.secondary)
            let titleOnly = tool.command == nil && tool.paths.isEmpty
            Text(titleOnly ? tool.title : verb).foregroundStyle(.primary).lineLimit(1)
            Text(titleOnly ? "" : subject).font(Typo.ui(size: 12, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                .truncationMode(.middle)
            let s = tool.diffStats
            if s.added > 0 {
                Text("+\(s.added)").font(Typo.ui(size: 11.5, design: .monospaced)).foregroundStyle(Palette.added)
            }
            if s.removed > 0 {
                Text("−\(s.removed)").font(Typo.ui(size: 11.5, design: .monospaced)).foregroundStyle(Palette.removed)
            }
            Spacer(minLength: 8)
            status
            Image(systemName: linkedSubagent != nil ? "chevron.right" : isOpen ? "chevron.up" : "chevron.down")
                .font(Typo.ui(size: 9)).foregroundStyle(.tertiary)
        }
        .font(Typo.ui(size: 12.5))
        .contentShape(Rectangle())
    }

    @ViewBuilder private var status: some View {
        switch tool.status {
        case .pending, .inProgress:
            HStack(spacing: 6) {
                ElapsedText(since: tool.startedAt)
                    .font(Typo.ui(size: 11, design: .monospaced)).foregroundStyle(.tertiary)
                ProgressView().controlSize(.mini)
            }
        case .failed:
            Text(tool.exitCode.map { "exit \($0)" } ?? "failed").font(Typo.ui(size: 11)).foregroundStyle(Palette.error)
        case .completed:
            if let end = tool.finishedAt, end.timeIntervalSince(tool.startedAt) >= 1 {
                Text(Format.duration(end.timeIntervalSince(tool.startedAt)))
                    .font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
            } else if tool.toolName == "Bash", let code = tool.exitCode, code != 0 {
                Text("exit \(code)").font(Typo.ui(size: 11)).foregroundStyle(Palette.error)
            }
        }
    }

    @ViewBuilder private var details: some View {
        if let c = tool.command {
            CommandBlock(command: c)
        }
        if tool.kind == .read, let p = tool.paths.first, tool.command == nil, tool.fileDiffs.isEmpty {
            ReadPreview(path: p, fallback: tool.textContent.isEmpty ? (tool.rawInput?.prettyString ?? "") : tool.textContent, agent: agent, toolId: tool.id)
        } else if !tool.fileDiffs.isEmpty {
            ForEach(Array(tool.fileDiffs.enumerated()), id: \.offset) { _, fd in
                DiffHunksView(hunks: fd.hunks, path: fd.path, maxLines: 60)
                    .accessibilityElement(children: .combine)
            }
        } else if let out = tool.terminalOutput, !out.isEmpty {
            OutputBlock(text: out)
                .accessibilityElement(children: .combine)
        } else if !tool.textContent.isEmpty {
            OutputBlock(text: tool.textContent)
                .accessibilityElement(children: .combine)
        } else if let raw = tool.rawInput, tool.command == nil {
            OutputBlock(text: raw.prettyString)
        }
        if let raw = tool.rawInput, tool.command != nil || !tool.fileDiffs.isEmpty {
            RawInputRow(text: raw.prettyString)
        }
    }

    private var icon: String {
        switch tool.kind {
        case .read: return "doc.text.magnifyingglass"
        case .edit: return "pencil"
        case .delete: return "trash"
        case .move: return "arrow.right.doc.on.clipboard"
        case .search: return "magnifyingglass"
        case .execute: return "terminal"
        case .think: return "person.2"
        case .fetch: return "globe"
        case .switchMode: return "arrow.triangle.swap"
        case .other: return tool.toolName == "AskUserQuestion" ? "questionmark.bubble" : "wrench.and.screwdriver"
        }
    }

    private var verb: String {
        if let n = tool.toolName, n == "Write", tool.diffs.first?.oldText == nil { return "Write" }
        switch tool.kind {
        case .read: return "Read"
        case .edit: return tool.toolName ?? "Edit"
        case .execute: return "Run"
        case .search: return "Search"
        case .fetch: return "Fetch"
        case .think: return tool.toolName == "Agent" || tool.toolName == "Task" ? "Subagent" : "Think"
        default: return tool.toolName ?? "Tool"
        }
    }

    private var subject: String {
        if let c = tool.commandLabel { return c }
        if let p = tool.paths.first { return Format.relative(p, to: agent.record.cwd) }
        return tool.title
    }
}

/// A Bash command, highlighted. Three lines by default; "Show full command" unfolds it one statement per line.
struct CommandBlock: View {
    let command: String
    /// Lines shown until "Show full command". A permission card shows more, so most commands read in full.
    var clampLines = 3
    var background: Color = Palette.subtle.opacity(0.5)
    @ViewState private var full = false
    /// Highlighted spans for `colored`'s text; until they arrive the plain text shows, so the block is never empty.
    @ViewState private var highlighted: [CodeSpan] = []
    @ViewState private var colored = ""

    private var statements: [String] { ShellCommand.statements(command) }
    private var isLong: Bool { command.count > 160 || statements.count > 1 }

    /// What is shown: the command as written, or one statement per line.
    private var shown: String { full ? statements.joined(separator: "\n") : command }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            (Text("$ ").foregroundColor(.secondary) + codeText(highlighted.isEmpty || colored != shown ? [CodeSpan(text: shown, rgb: nil)] : highlighted))
                .lineLimit(full ? nil : clampLines)
                .font(Typo.ui(size: 11.5, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isLong {
                Button(full ? "Show less" : "Show full command") { full = !full }
                    .buttonStyle(.dashyBorderless)
                    .controlSize(.small)
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(8)
        .background(background, in: RoundedRectangle(cornerRadius: 6))
        .task(id: shown) {
            let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let lines = await CodeHighlighter.shared.lines(shown, path: "command.sh", dark: dark)
            highlighted = lines.enumerated().flatMap { i, l in (i > 0 ? [CodeSpan(text: "\n", rgb: nil)] : []) + l }
            colored = shown
        }
    }
}

/// The tool's raw JSON input, folded away until asked for.
struct RawInputRow: View {
    let text: String
    @ViewState private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { open = !open } label: {
                HStack(spacing: 4) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(Typo.ui(size: 9))
                    Text("Raw input").font(Typo.ui(size: 11))
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            if open { OutputBlock(text: text) }
        }
    }
}

struct OutputBlock: View {
    let text: String
    /// Long output shows its end. A running command's output grows on every update, so this works in
    /// bytes (`utf8.count` is O(1); `count` walks every character) and lays out at most this much.
    static let maxBytes = 16_000
    /// Lines that fill the 240pt viewport; counting stops there.
    private static let maxLines = 15

    var body: some View {
        let shown = Self.tail(text)
        let lines = Self.lineCount(shown)
        ScrollView {
            Text(shown)
                .font(Typo.ui(size: 11.5, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
        }
        // Start at the end and stay there as a running command's output grows: the tail is what was kept.
        // Only once it overflows, so short output that doesn't fill the box still sits at its top.
        .defaultScrollAnchor(lines > Self.maxLines ? .bottom : .top)
        // An explicit height (not fixedSize) — fixedSize on wrapping content loops AppKit's constraint pass.
        .frame(height: min(240, CGFloat(lines) * 15 + 18))
        .background(Palette.subtle.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }

    /// The last `maxBytes` of `text`, starting at a line.
    static func tail(_ text: String) -> String {
        let u = text.utf8
        guard u.count > maxBytes else { return text }
        var start = u.index(u.endIndex, offsetBy: -maxBytes)
        if let nl = u[start...].firstIndex(of: UInt8(ascii: "\n")) { start = u.index(after: nl) }
        return "…\n" + String(decoding: u[start...], as: UTF8.self)
    }

    private static func lineCount(_ s: String) -> Int {
        var n = 1
        for b in s.utf8 where b == UInt8(ascii: "\n") {
            n += 1
            if n > maxLines { break }
        }
        return n
    }
}

// DiffHunksView and DiffLineRow live in DiffViews.swift.

/// An image sent with a user message, decoded once and shown at a capped size.
struct EntryImageView: View {
    let image: EntryImage
    private static let cache = NSCache<NSUUID, NSImage>()

    private var nsImage: NSImage? {
        let key = image.id as NSUUID
        if let hit = Self.cache.object(forKey: key) { return hit }
        guard let data = Data(base64Encoded: image.base64), let img = NSImage(data: data) else { return nil }
        Self.cache.setObject(img, forKey: key)
        return img
    }

    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        if let img = nsImage {
            Image(nsImage: img)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 360, maxHeight: 280)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .openableImage { model.openImage(ViewerItem.sentId(image), in: agent) }
        }
    }
}

extension View {
    /// Click opens the image viewer; a small badge appears on hover so it's clear the image opens.
    /// `copy` is what the copy icon puts on the clipboard (a diagram's source, an image's path); nil hides the icon.
    func openableImage(copy: String? = nil, _ open: @escaping () -> Void) -> some View {
        modifier(OpenableImage(copy: copy, open: open))
    }
}

/// An icon-only chip in the dark style of the expand badge; turns into a check for a moment once clicked.
struct ImageCopyChip: View {
    let text: String
    let help: String
    @ViewState private var done = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            done = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                done = false
            }
        } label: {
            Image(systemName: done ? "checkmark" : "doc.on.doc") // icon-ok: dark badge over a picture, like the expand badge
                .font(Typo.ui(size: 11, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background((done ? Color.green.opacity(0.85) : Color.black.opacity(0.55)), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct OpenableImage: ViewModifier {
    let copy: String?
    let open: () -> Void
    @ViewState private var hovering = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topTrailing) {
                if hovering {
                    HStack(spacing: 4) {
                        if let copy { ImageCopyChip(text: copy, help: "Copy") }
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(Typo.ui(size: 11, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
                            .allowsHitTesting(false)
                    }
                    .padding(6)
                }
            }
            .onHover { hovering = $0 }
            .onTapGesture(perform: open)
    }
}

/// What a Read tool call read, loaded from disk when the card is open: an image as an image, text highlighted in a
/// scrolling block. Falls back to `fallback` when the file is gone, binary or unreadable.
struct ReadPreview: View {
    let path: String
    let fallback: String
    private enum Loaded { case loading, image(NSImage), text([CodeSpan], truncated: Bool), none }
    @ViewState private var loaded = Loaded.loading
    /// The thread this read is in and the tool call, so the viewer can step through the thread's images.
    let agent: AgentSession
    let toolId: String
    @Environment(AppModel.self) private var model

    /// Lines shown at most; a long file would make one huge `Text`.
    nonisolated private static let maxLines = 400
    nonisolated private static let maxBytes = 200_000

    var body: some View {
        Group {
            switch loaded {
            case .loading:
                Color.clear.frame(height: 20)
            case .image(let img):
                Image(nsImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 420, maxHeight: 320, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .openableImage(copy: ReadPreview.resolved(path)) { model.openImage(ViewerItem.readId(toolId), in: agent) }
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .text(let spans, _) where spans.isEmpty:
                Text("Empty file").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).padding(8)
            case .text(let spans, let truncated):
                VStack(alignment: .leading, spacing: 0) {
                    ScrollView {
                        codeText(spans)
                            .font(Typo.ui(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .frame(height: 240)
                    if truncated {
                        Text("Showing the first \(Self.maxLines) lines")
                            .font(Typo.ui(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.bottom, 6)
                    }
                }
                .background(Palette.subtle.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            case .none:
                if !fallback.isEmpty { OutputBlock(text: fallback) }
            }
        }
        .task(id: path) { await load() }
    }

    /// The path as it exists on disk. The adapter turns the narrow no-break space macOS puts before AM/PM in screenshot
    /// names into a plain space, so a missing file is matched in its folder with those spaces normalised.
    nonisolated static func resolved(_ path: String) -> String {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: path) else { return path }
        let dir = (path as NSString).deletingLastPathComponent
        func plain(_ s: String) -> String { s.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ") }
        let want = plain((path as NSString).lastPathComponent)
        guard let hit = (try? fm.contentsOfDirectory(atPath: dir))?.first(where: { plain($0) == want }) else { return path }
        return (dir as NSString).appendingPathComponent(hit)
    }

    private func load() async {
        let path = Self.resolved(path)
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp"].contains(ext) {
            let img = await Task.detached { NSImage(contentsOf: url) }.value
            loaded = img.map { .image($0) } ?? .none
            return
        }
        let read: (text: String, truncated: Bool)? = await Task.detached {
            guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? h.close() }
            // read(upToCount:) returns nil at end of file, so an empty file is no data rather than an error.
            let data = (try? h.read(upToCount: Self.maxBytes + 1)) ?? Data()
            guard !data.contains(0) else { return nil }
            var text = String(decoding: data.prefix(Self.maxBytes), as: UTF8.self)
            var cut = data.count > Self.maxBytes
            let lines = text.components(separatedBy: "\n")
            if lines.count > Self.maxLines { text = lines.prefix(Self.maxLines).joined(separator: "\n"); cut = true }
            return (text, cut)
        }.value
        guard let read else { loaded = .none; return }
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let lines = await CodeHighlighter.shared.lines(read.text, path: path, dark: dark)
        let spans = lines.enumerated().flatMap { i, l in (i > 0 ? [CodeSpan(text: "\n", rgb: nil)] : []) + l }
        loaded = .text(spans, truncated: read.truncated)
    }
}


/// Focus mode's quiet line for a run of tool calls: "Worked 14s · 4 steps · 1 file edited ▸". Click to show or hide them.
struct FocusStepsRow: View {
    let text: String
    let open: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 5) {
                Text(text).font(Typo.ui(size: 11.5))
                Image(systemName: open ? "chevron.down" : "chevron.right").font(Typo.ui(size: 8, weight: .semibold))
            }
            .foregroundStyle(.tertiary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(open ? "Hide the steps" : "Show the steps")
    }
}

/// Row positions in the transcript's content space, kept outside SwiftUI's state so reading them costs nothing.
final class RowFrames {
    var frames: [String: CGRect] = [:]
    var anchorId: String?
    var offset: CGFloat = 0
}

private extension View {
    /// Reports the view's frame in the transcript content whenever layout changes it (scrolling doesn't).
    func trackFrame(_ id: String, _ moved: @escaping (String, CGRect) -> Void) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TranscriptView.contentSpace)) } action: { moved(id, $0) }
    }
}
