import AppKit
import DashyCore
import SwiftUI

/// What sits under an agent's title: the thread, and one tab for each kind of thing the agent has going on.
enum AgentTab: String, Hashable {
    case thread, widgets, background, subagents, wakeups, files, links, session
}

struct AgentTabItem: Identifiable {
    var tab: AgentTab
    var title: String
    var badge: String?
    /// Something in the tab is running right now.
    var live = false
    var id: AgentTab { tab }
}

extension AgentSession {
    /// The tabs worth showing now. Thread is always there; the rest appear once they have something in them.
    func tabItems() -> [AgentTabItem] {
        var items = [AgentTabItem(tab: .thread, title: "Thread")]
        let session = AgentTabItem(tab: .session, title: "Session")
        // A resuming session replays its history, and processes and subagents come and go meanwhile.
        guard !isReplaying else { return items + [session] }
        let widgets = record.liveWidgets
        if !widgets.isEmpty {
            items.append(AgentTabItem(tab: .widgets, title: "Widgets", badge: "\(widgets.count)"))
        }
        let processes = backgroundProcesses
        if !processes.isEmpty {
            let live = processes.filter(\.isLive).count
            items.append(AgentTabItem(tab: .background, title: "Background", badge: "\(live > 0 ? live : processes.count)", live: live > 0))
        }
        if !children.isEmpty {
            let running = runningSubagents.count
            items.append(AgentTabItem(tab: .subagents, title: "Subagents", badge: "\(running > 0 ? running : descendants.count)", live: running > 0))
        }
        if !wakeups.isEmpty {
            let pending = pendingWakeups
            // The badge counts what is waiting; yellow when one is due within five minutes.
            let soon = pending.contains { WakeupFormat.isSoon($0, now: Date()) }
            items.append(AgentTabItem(tab: .wakeups, title: "Wakeups", badge: "\(pending.isEmpty ? wakeups.count : pending.count)", live: soon))
        }
        let files = changedFiles.count
        if files > 0 { items.append(AgentTabItem(tab: .files, title: "Files", badge: "\(files)")) }
        if !links.isEmpty { items.append(AgentTabItem(tab: .links, title: "Links", badge: "\(links.count)")) }
        return items + [session]
    }
}

extension AppModel {
    /// The tab to show for an agent, falling back to Thread when its tab has emptied out.
    func currentTab(_ agent: AgentSession, items: [AgentTabItem]? = nil) -> AgentTab {
        let wanted = agentTabs[agent.id] ?? .thread
        // Thread is always there, so the walk over tools, files and processes in `tabItems` is only needed otherwise.
        if wanted == .thread { return .thread }
        return (items ?? agent.tabItems()).contains { $0.tab == wanted } ? wanted : .thread
    }
}

// MARK: Tab bar and content

/// The tabs under the title. Hidden while Thread is all there is.
struct AgentTabBar: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        let items = agent.tabItems()
        if items.count > 1 {
            let current = model.currentTab(agent, items: items)
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 16) {
                        ForEach(items) { item in
                            Button { model.agentTabs[agent.id] = item.tab } label: { label(item, selected: item.tab == current) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                }
                .wheelScrollsHorizontally()
                Divider()
            }
        }
    }

    private func label(_ item: AgentTabItem, selected: Bool) -> some View {
        HStack(spacing: 5) {
            if item.live { ProgressView().controlSize(.mini) }
            Text(item.title).font(Typo.ui(size: 12, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? .primary : .secondary)
            if let badge = item.badge {
                Text(badge).font(Typo.ui(size: 10.5))
                    .foregroundStyle(item.live ? Palette.backgroundText : .secondary)
                    .padding(.horizontal, 5).padding(.vertical, 0.5)
                    .background(item.live ? Palette.background.opacity(0.22) : Palette.subtle, in: Capsule())
            }
        }
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) {
            if selected { Rectangle().fill(Color.accentColor).frame(height: 2) }
        }
        .contentShape(Rectangle())
    }
}

/// The body under the tab bar: the transcript, or the open tab. The composer below always talks to this agent.
struct AgentTabContent: View {
    let agent: AgentSession
    var compact = false
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.currentTab(agent) {
        case .thread:
            VStack(spacing: 0) {
                if let status = agent.visibleStatus {
                    AgentStatusView(status: status)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Divider()
                }
                TranscriptView(agent: agent, compact: compact)
            }
        case .widgets: WidgetsTab(agent: agent)
        case .background: BackgroundTab(agent: agent)
        case .subagents: SubagentsTab(agent: agent)
        case .wakeups: WakeupsTab(agent: agent)
        case .files: FilesTab(agent: agent)
        case .links: LinksTab(agent: agent)
        case .session: InspectorView(agent: agent)
        }
    }
}

// MARK: Background

/// Processes as a small table, and the selected one's output underneath, like a process monitor.
struct BackgroundTab: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model
    @ViewState private var filter = ""
    @ViewState private var errorsOnly = false
    @ViewState private var follow = true
    @ViewState private var showScript = false

    var body: some View {
        // Newest first, so the one you most likely want is on top without scrolling.
        let processes = Array(agent.backgroundProcesses.reversed())
        let selected = processes.first { $0.id == model.openProcess[agent.id] }
            ?? processes.first { $0.isLive } ?? processes.first
        VStack(spacing: 0) {
            table(processes, selected: selected)
            Divider()
            if let p = selected {
                if showScript, let command = p.command {
                    ScriptView(command: command).id(p.id)
                } else if p.outputFilePath != nil {
                    ProcessLog(process: p, filter: $filter, errorsOnly: $errorsOnly, follow: $follow)
                        .id(p.id)
                } else {
                    Text("No output to show: this adapter doesn't report where the process writes its output.")
                        .font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                footer(p)
            } else {
                Text("Nothing has run in the background.").font(Typo.ui(size: 12)).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func table(_ processes: [BackgroundProcess], selected: BackgroundProcess?) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Color.clear.frame(width: 12, height: 1)
                Text("PROCESS").frame(maxWidth: .infinity, alignment: .leading)
                Text("TIME").frame(width: 56, alignment: .trailing)
                Text("STATE").frame(width: 72, alignment: .leading)
                Color.clear.frame(width: 18, height: 1)
            }
            .font(Typo.ui(size: 9.5, weight: .semibold)).kerning(0.5).foregroundStyle(.tertiary)
            .padding(.horizontal, 14).padding(.vertical, 4)
            .background(Palette.subtle.opacity(0.4))
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(processes) { p in row(p, selected: p.id == selected?.id) }
                }
            }
            .frame(maxHeight: 132 * FontSettings.shared.scale)
            .fixedSize(horizontal: false, vertical: processes.count > 4 ? false : true)
        }
    }

    private func row(_ p: BackgroundProcess, selected: Bool) -> some View {
        HStack(spacing: 8) {
            Group {
                if p.isLive { ProgressView().controlSize(.mini) } else { Circle().fill(Palette.idle).frame(width: 7, height: 7) }
            }
            .frame(width: 12)
            Text(p.title).font(Typo.mono(size: 11)).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Ticking(interval: p.isLive ? 1 : 3600) { now in
                Text(Format.duration(p.duration(at: now))).font(Typo.ui(size: 11)).foregroundStyle(.secondary)
            }
            .frame(width: 56, alignment: .trailing)
            Text(p.stateLabel).font(Typo.ui(size: 11))
                .foregroundStyle(p.isLive ? Palette.backgroundText : Color.secondary)
                .frame(width: 72, alignment: .leading)
            Group {
                if p.isLive && p.canStop && !p.stopping {
                    Button { agent.stopProcess(p) } label: {
                        Image(systemName: "stop.fill").font(Typo.ui(size: 8)).foregroundStyle(Palette.error) // icon-ok: outlined danger chip
                            .padding(3)
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Palette.error.opacity(0.4)))
                    }
                    .buttonStyle(.plain).help("Stop this process")
                }
            }
            .frame(width: 18)
        }
        .padding(.horizontal, 14).padding(.vertical, 5)
        .background(selected ? Palette.accentSoft : .clear)
        .overlay(alignment: .leading) { if selected { Rectangle().fill(Color.accentColor).frame(width: 2) } }
        .contentShape(Rectangle())
        .onTapGesture { model.openProcess[agent.id] = p.id }
    }

    private func footer(_ p: BackgroundProcess) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                Text(p.title).font(Typo.mono(size: 10.5)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                if p.command != nil {
                    Button { showScript.toggle() } label: {
                        Text("Script").font(Typo.ui(size: 10.5)).foregroundStyle(showScript ? Color.accentColor : .secondary)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(showScript ? Palette.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain).help("Show the full script instead of the output")
                }
                Ticking(interval: p.isLive ? 1 : 3600) { now in
                    Text(p.isLive ? "running \(Format.duration(p.duration(at: now)))"
                                  : "\(p.stateLabel) after \(Format.duration(p.duration()))")
                }
            }
            .font(Typo.ui(size: 10.5)).foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.vertical, 4)
        }
    }
}

/// The whole command or script a background process runs, highlighted as shell.
struct ScriptView: View {
    let command: String
    @ViewState private var lines: [[CodeSpan]] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { i, spans in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(i + 1)").font(Typo.mono(size: 10)).foregroundStyle(.quaternary)
                            .frame(width: 38, alignment: .trailing)
                        codeText(spans).font(Typo.mono(size: 11)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.vertical, 6).padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Palette.card)
        .task(id: command) {
            lines = CodeHighlighter.plain(command)
            let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            lines = await CodeHighlighter.shared.lines(command, path: "script.sh", dark: dark)
        }
    }
}

/// One process's output: tails the file while it is on screen, with a filter and follow.
struct ProcessLog: View {
    let process: BackgroundProcess
    @Binding var filter: String
    @Binding var errorsOnly: Bool
    @Binding var follow: Bool
    @ViewState private var tail: LogTail

    init(process: BackgroundProcess, filter: Binding<String>, errorsOnly: Binding<Bool>, follow: Binding<Bool>) {
        self.process = process
        _filter = filter
        _errorsOnly = errorsOnly
        _follow = follow
        _tail = ViewState(initialValue: LogTail(path: process.outputFilePath ?? ""))
    }

    private var shown: [LogLine] {
        tail.buffer.lines.filter {
            (!errorsOnly || $0.level == .error) && (filter.isEmpty || $0.text.localizedCaseInsensitiveContains(filter))
        }
    }

    var body: some View {
        let lines = shown
        VStack(spacing: 0) {
            toolbar(lines.count)
            Divider()
            if tail.missing && tail.buffer.total == 0 {
                Text("Waiting for output…").font(Typo.ui(size: 12)).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if lines.isEmpty {
                Text(tail.buffer.total == 0 ? "No output yet." : "No lines match.")
                    .font(Typo.ui(size: 12)).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(lines) { line in row(line).id(line.id) }
                        }
                        .padding(.vertical, 4)
                    }
                    .background(Palette.card)
                    .onChange(of: tail.buffer.total) { _, _ in
                        if follow, let last = shown.last { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                    .onAppear { if let last = lines.last { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
        }
        .onAppear { tail.start() }
        .onDisappear { tail.stop() }
    }

    private func toolbar(_ count: Int) -> some View {
        HStack(spacing: 6) {
            TextField("Filter output", text: $filter)
                .textFieldStyle(.plain).font(Typo.mono(size: 11))
                .padding(.horizontal, 7).padding(.vertical, 2)
                .frame(width: 150 * FontSettings.shared.scale)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Palette.line))
            toggle("Errors only", on: $errorsOnly)
            toggle("Follow", on: $follow)
            Button { copy() } label: { Text("Copy").font(Typo.ui(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 5) }
                .buttonStyle(.plain).help("Copy the lines shown")
            Spacer(minLength: 4)
            let total = tail.buffer.total
            Text(count == min(total, tail.buffer.lines.count) ? "\(total) lines" : "\(count) of \(total) lines")
                .font(Typo.ui(size: 11)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 5)
    }

    private func toggle(_ title: String, on: Binding<Bool>) -> some View {
        Button { on.wrappedValue.toggle() } label: {
            Text(title).font(Typo.ui(size: 11)).foregroundStyle(on.wrappedValue ? Color.accentColor : .secondary)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(on.wrappedValue ? Palette.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
    }

    private func row(_ line: LogLine) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(line.id)").font(Typo.mono(size: 10)).foregroundStyle(.quaternary)
                .frame(width: 38, alignment: .trailing)
            Text(line.text).font(Typo.mono(size: 10.5))
                .foregroundStyle(line.level == .error ? Palette.error : (line.level == .warning ? Palette.need : Color.primary))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .background(line.level == .error ? Palette.removedBackground : .clear)
    }

    private func copy() {
        let text = shown.map(\.text).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

// MARK: Subagents

/// Subagents as a list; open one to read its thread in place. Subagents can't be messaged (the adapter
/// has no way to prompt one), so the composer below keeps talking to the main agent.
struct SubagentsTab: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model
    @ViewState private var collapsed: Set<UUID> = []

    var body: some View {
        if let id = model.openSubagent[agent.id], let c = agent.descendant(id: id) {
            detail(c)
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(visibleRows(), id: \.session.id) { r in
                        row(r.session, depth: r.depth)
                        Divider()
                    }
                }
                .padding(.horizontal, 14)
            }
        }
    }

    /// Newest first at every level, children right under their parent, skipping collapsed branches.
    private func visibleRows() -> [(session: AgentSession, depth: Int)] {
        func walk(_ s: AgentSession, _ depth: Int) -> [(session: AgentSession, depth: Int)] {
            s.children.reversed().flatMap { c -> [(session: AgentSession, depth: Int)] in
                [(c, depth)] + (collapsed.contains(c.id) ? [] : walk(c, depth + 1))
            }
        }
        return walk(agent, 0)
    }

    private func row(_ c: AgentSession, depth: Int) -> some View {
        HStack(spacing: 0) {
            // Chevron to fold a subagent's own helpers; an empty slot keeps leaf rows aligned.
            if c.children.isEmpty {
                Color.clear.frame(width: 16, height: 1)
            } else {
                Button {
                    if collapsed.contains(c.id) { collapsed.remove(c.id) } else { collapsed.insert(c.id) }
                } label: {
                    Image(systemName: collapsed.contains(c.id) ? "chevron.right" : "chevron.down") // icon-ok: disclosure chevron
                        .font(Typo.ui(size: 9)).foregroundStyle(.secondary).frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .help(collapsed.contains(c.id) ? "Show helpers" : "Hide helpers")
            }
            rowButton(c)
        }
        .padding(.leading, CGFloat(depth) * 18)
    }

    private func rowButton(_ c: AgentSession) -> some View {
        Button { model.openSubagent[agent.id] = c.id } label: {
            HStack(spacing: 10) {
                Group {
                    switch c.subagentStatus {
                    case .running: ProgressView().controlSize(.mini)
                    case .done: Image(systemName: "checkmark.circle").foregroundStyle(.tertiary)
                    case .failed: Image(systemName: "xmark.circle").foregroundStyle(Palette.error)
                    }
                }
                .frame(width: 14)
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.subagentLabel).font(Typo.ui(size: 12.5, weight: .semibold)).lineLimit(1)
                    if let line = c.lastAgentSnippet {
                        Text(line).font(Typo.mono(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let m = c.subagentModel { Pill(text: SessionLog.shortModel(m), style: .mono).help(m) }
                Pill(text: c.subagentStatus.label, style: c.subagentStatus == .running ? .accent : .plain)
                Image(systemName: "chevron.right").font(Typo.ui(size: 10)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 9)
            .contentShape(Rectangle())
            .task(id: c.entries.count) { c.refreshSubagentModel() }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if c.subagentStatus == .running { Button("Stop subagent") { _ = c.cancel() } }
        }
    }

    private func detail(_ c: AgentSession) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { model.openSubagent[agent.id] = nil } label: {
                    Text("← Subagents").font(Typo.ui(size: 11.5)).foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                Text("/").foregroundStyle(.tertiary)
                Text(c.subagentLabel).font(Typo.ui(size: 12, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 4)
                if c.subagentStatus == .running {
                    Button { _ = c.cancel() } label: { Text("Stop").font(Typo.ui(size: 11)).foregroundStyle(Palette.error) }
                        .buttonStyle(.dashyBorderless).help("Cancel this subagent")
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(Palette.subtle.opacity(0.4))
            Divider()
            if let m = c.subagentModel {
                HStack(spacing: 6) {
                    Text(SessionLog.shortModel(m)).font(Typo.mono(size: 10.5)).help(m)
                    Text("·")
                    Text(c.subagentStatus.label)
                    Spacer()
                }
                .font(Typo.ui(size: 10.5)).foregroundStyle(.secondary)
                .padding(.horizontal, 14).padding(.vertical, 3)
                Divider()
            }
            if c.entries.isEmpty && c.subagentPrompt == nil {
                Text("No messages yet").font(Typo.ui(size: 12)).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TranscriptView(agent: c, compact: true)
            }
            Text("Read-only: subagents can't be messaged. What you type below goes to the main agent.")
                .font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary)
                .padding(.horizontal, 14).padding(.vertical, 4)
        }
    }
}

// MARK: Files

struct FilesTab: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model
    @ViewState private var selected: String?

    var body: some View {
        let files = agent.changedFiles
        let current = files.first { $0.path == selected } ?? files.first
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(files) { f in row(f, isSelected: f.id == current?.id) }
                }
            }
            // An explicit height (not fixedSize): hug a short list, scroll a long one.
            .frame(height: min(190, CGFloat(files.count) * 31))
            Divider()
            if let current { preview(current) } else { Spacer() }
            Divider()
            HStack {
                Spacer()
                Button { model.openReview(agent) } label: {
                    HStack(spacing: 6) { Text("Review"); Kbd("⌘D") }
                }
                .buttonStyle(.dashyBorderless)
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.downArrow) { move(files, from: current?.id, by: 1); return .handled }
        .onKeyPress(.upArrow) { move(files, from: current?.id, by: -1); return .handled }
        .onKeyPress(.return) {
            if let current { model.openFilePopup(agent: agent, absolutePath: current.path) }
            return .handled
        }
    }

    private func move(_ files: [ChangedFile], from id: String?, by d: Int) {
        guard let i = files.firstIndex(where: { $0.id == id }) else { return }
        selected = files[max(0, min(files.count - 1, i + d))].id
    }

    private func row(_ f: ChangedFile, isSelected: Bool) -> some View {
        HStack(spacing: 8) {
            Text(Format.relative(f.path, to: agent.record.cwd))
                .font(Typo.mono(size: 11)).lineLimit(1).truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("+\(f.added)").foregroundStyle(Palette.added)
            if !f.isNew { Text("−\(f.removed)").foregroundStyle(Palette.removed) }
        }
        .font(Typo.mono(size: 11))
        .padding(.vertical, 6).padding(.horizontal, 14)
        .background(isSelected ? Palette.accentSoft : .clear)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.openFilePopup(agent: agent, absolutePath: f.path) }
        .onTapGesture { selected = f.id }
    }

    private func preview(_ f: ChangedFile) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(Format.relative(f.path, to: agent.record.cwd))
                    .font(Typo.mono(size: 11)).lineLimit(1).truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Open") { model.openInEditor(f.path) }.buttonStyle(.dashyBorderless)
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
            Divider()
            ScrollView {
                if let diff = agent.changedFileDiff(path: f.path), !diff.hunks.isEmpty {
                    DiffHunksView(hunks: diff.hunks, path: f.path, maxLines: 400)
                        .padding(10)
                        .id(f.id)
                } else {
                    Text("No textual changes").font(Typo.ui(size: 12)).foregroundStyle(.secondary).padding(14)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }
}

// MARK: Wheel to horizontal

extension View {
    /// A mouse wheel only sends vertical deltas, which a horizontal ScrollView ignores. While the pointer is over
    /// this view, turn them into horizontal scrolling (when there is something to scroll to).
    func wheelScrollsHorizontally() -> some View { background(WheelToHorizontal()) }
}

private struct WheelToHorizontal: NSViewRepresentable {
    func makeNSView(context: Context) -> WheelView { WheelView() }
    func updateNSView(_ view: WheelView, context: Context) {}

    final class WheelView: NSView {
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.handle(event) ?? event
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window === window, abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX),
                  bounds.contains(convert(event.locationInWindow, from: nil)),
                  let scroll = Self.scrollView(in: window.contentView, at: event.locationInWindow,
                                               enclosing: convert(bounds, to: nil)),
                  let doc = scroll.documentView else { return event }
            let clip = scroll.contentView
            let maxX = doc.frame.width - clip.bounds.width
            guard maxX > 0 else { return event }
            var origin = clip.bounds.origin
            // Wheel up (positive delta) goes back to the left.
            origin.x = min(max(0, origin.x - event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 8)), maxX)
            clip.scroll(to: origin)
            scroll.reflectScrolledClipView(clip)
            return nil
        }

        /// The smallest NSScrollView under `point` (window coordinates) that covers `rect`, so only the scroll view
        /// this modifier was attached to is driven, never one nested inside it (a code block, say).
        private static func scrollView(in root: NSView?, at point: NSPoint, enclosing rect: NSRect) -> NSScrollView? {
            var found: NSScrollView?
            var best = CGFloat.greatestFiniteMagnitude
            func walk(_ v: NSView) {
                if let s = v as? NSScrollView, s.convert(s.bounds, to: nil).insetBy(dx: -2, dy: -2).contains(point),
                   s.convert(s.bounds, to: nil).insetBy(dx: -2, dy: -2).contains(rect) {
                    let area = s.bounds.width * s.bounds.height
                    if area < best { best = area; found = s }
                }
                v.subviews.forEach(walk)
            }
            if let root { walk(root) }
            return found
        }
    }
}
