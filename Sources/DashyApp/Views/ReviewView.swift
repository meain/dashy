import DashyCore
import SwiftUI

private typealias K = ReviewKeymap

struct ReviewView: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model
    @ViewState private var state: ReviewState?

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                ExpandedTopBar { SegmentedPicker(selection: $model.reviewTab, options: ReviewTab.allCases.map { ($0, $0.rawValue) }) }
                Divider()
                Group {
                    if let state {
                        ReviewContent(state: state)
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                NotesLauncher()
            }
            // The same pane as Overview's, so the agent's chat, tabs and controls stay beside the review.
            if model.reviewPaneOpen {
                PaneResizeHandle()
                AgentPane(agent: agent, context: .review).id(agent.id)
                    .frame(width: model.paneWidth)
                    .background(Color(nsColor: .textBackgroundColor))
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .task {
            guard state == nil else { return }
            state = model.reviewState(for: agent)
        }
    }
}

/// The header of every full-window view, like Overview's: our traffic lights, back, an optional centre
/// (Review's tabs), then status on the right.
struct ExpandedTopBar<Center: View>: View {
    @Environment(AppModel.self) private var model
    @ViewBuilder var center: Center

    var body: some View {
        let needs = model.needingYou.count
        ZStack {
            center
            HStack(spacing: 8) {
                HeaderTrafficLights()
                Button { model.collapse() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text("Overview")
                        Kbd("esc")
                    }
                }
                .buttonStyle(.dashyBorderless)
                .help("Back to Overview (esc)")
                .padding(.leading, 5)
                Spacer(minLength: 8)
                if needs > 0 {
                    Button { model.jumpToNextNeedingYou() } label: {
                        HStack(spacing: 5) {
                            Circle().fill(Palette.need).frame(width: 7, height: 7)
                            Text("\(needs) need\(needs == 1 ? "s" : "") you")
                            Kbd("⌘J")
                        }
                        .font(Typo.ui(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.need)
                    }
                    .buttonStyle(.dashyBorderless)
                    .help("Jump to the next agent waiting on you")
                }
                AwakePill()
                Text("\(model.store.totalAgentCount) agents").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                IconButton("plus", help: "New agent (⌘N)") { model.showNewAgent = true }
            }
        }
        .padding(.leading, 19).padding(.trailing, 14)
        .frame(height: 40 * max(1, FontSettings.shared.scale))
        .background(WindowDragRegion())
    }
}

struct ReviewContent: View {
    @Bindable var state: ReviewState
    @Environment(AppModel.self) private var model
    @ObservedObject private var keyStore = ShortcutStore.shared

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if model.reviewTab == .files {
                        HStack(spacing: 0) {
                            if state.filesCollapsed {
                                VStack(spacing: 0) {
                                    IconButton("chevron.right.2", help: "Show files") { state.filesCollapsed = false }
                                        .padding(.top, 10)
                                    Spacer(minLength: 0)
                                }
                                .frame(width: 40)
                                .frame(maxHeight: .infinity)
                                .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))
                            } else {
                                RepoFileList(state: state).frame(width: state.treeWidth)
                            }
                            if state.filesCollapsed { Divider() } else { ColumnResizeHandle(width: $state.treeWidth, range: 180...560, reset: 300) }
                            VStack(spacing: 0) {
                                banners
                                RepoFileViewer(state: state)
                            }
                        }
                    } else if state.stepper {
                        VStack(spacing: 0) {
                            banners
                            StepperView(state: state)
                        }
                    } else {
                        HStack(spacing: 0) {
                            ReviewRail(state: state).frame(width: state.railCollapsed ? 58 : state.railWidth)
                            if state.railCollapsed { Divider() } else { ColumnResizeHandle(width: $state.railWidth, range: 180...480) }
                            VStack(spacing: 0) {
                                banners
                                ReviewFileList(state: state)
                            }
                        }
                    }
                    if model.reviewTab == .review { ReviewBar(state: state) }
                }
            }
            if model.terminalOpen.contains(state.agent.id) && !model.poppedOut.contains(state.agent.id) {
                Divider()
                TerminalDrawer(agent: state.agent)
                    .frame(height: model.terminalHeight)
                    .transition(.move(edge: .bottom))
            }
        }
        .task { await state.reload() }
        // A commit the agent picked (through its review_commit tool), also when the review was already open.
        .task(id: model.reviewPick?.token) {
            guard let p = model.reviewPick, p.agent == state.agent.id else { return }
            model.reviewPick = nil
            state.pick(repo: p.repo, commit: p.commit)
        }
        // A file the agent opened (open_file, show_comment).
        .task(id: model.filePick?.token) {
            guard let p = model.filePick, p.agent == state.agent.id else { return }
            model.filePick = nil
            state.showFullFile(repo: p.repo, path: p.path, line: p.line, endLine: p.endLine)
        }
        .task(id: model.reviewTab) { if model.reviewTab == .files { await state.loadFiles() } }
        // The turn ended: read the commits again, and the Files tab's tree and open file (the agent may have
        // written to it; unsaved edits are kept and flagged).
        .onChange(of: state.agent.inFlightPrompts) { _, n in
            guard n == 0 else { return }
            Task {
                await state.reload(quiet: true)
                if model.reviewTab == .files || state.selectedRepoFile != nil { await state.loadFiles() }
            }
        }
        // During a long turn the diff would be stale until it ends: read it again every few seconds, once the agent
        // has finished a tool call that could have changed files. Only while this review is on screen (the task
        // ends with the view) and on its Review tab.
        .task(id: state.agent.inFlightPrompts > 0 && model.reviewTab == .review) {
            guard state.agent.inFlightPrompts > 0, model.reviewTab == .review else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(ReviewRefresh.turnInterval))
                if Task.isCancelled { return }
                await state.autoReload(minInterval: ReviewRefresh.turnInterval - 1, needsToolCall: true)
            }
        }
        // Back to Dashy: the agent (or an editor) may have changed files meanwhile.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard model.reviewTab == .review, model.isShowing(state.agent) else { return }
            Task { await state.autoReload(minInterval: ReviewRefresh.activateInterval, needsToolCall: false) }
        }
        .onChange(of: state.notice) { _, n in
            guard n != nil else { return }
            Task { try? await Task.sleep(for: .seconds(3)); state.notice = nil }
        }
        .onAppear { registerKeys() }
        .onChange(of: model.reviewTab) { _, _ in registerKeys() }
        // ⌥⌘F, ⌘G and ⇧⌘G from the Agents menu; only the review on screen answers.
        .onChange(of: model.reviewFindToken) { _, _ in
            guard model.reviewTab == .review, model.isShowing(state.agent) else { return }
            state.openFind()
        }
        .onChange(of: model.reviewFindStep.token) { _, _ in
            guard model.reviewTab == .review, model.isShowing(state.agent) else { return }
            state.stepFind(model.reviewFindStep.delta)
        }
        .onReceive(keyStore.$overrides) { _ in registerKeys() }
        .onDisappear { KeyRouter.shared.clearLetters(owner: state.agent.id) }
    }

    private var banners: some View {
        VStack(spacing: 0) {
            if let e = state.error {
                Banner(text: e.text, icon: "exclamationmark.triangle", detail: e.detail,
                       retry: { reloadAll() }, dismiss: { state.error = nil })
            }
            if let n = state.notice {
                Banner(text: n, icon: "info.circle")
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(state.agent.title).font(Typo.ui(size: 14, weight: .semibold)).lineLimit(1)
            Text("›").foregroundStyle(.tertiary)
            Text(model.reviewTab == .files ? "Files" : "Review").foregroundStyle(.secondary)
            if state.loading { ProgressView().controlSize(.small) }
            Spacer()
            if model.reviewTab == .review {
                if let at = state.lastReloadAt { UpdatedAgo(date: at) }
                Button { state.setIgnoreWhitespace(!state.ignoreWhitespace) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: state.ignoreWhitespace ? "checkmark.square.fill" : "square")
                        Text("Ignore whitespace")
                    }
                }
                .buttonStyle(.dashyBorderless).font(Typo.ui(size: 11.5))
                .help(state.ignoreWhitespace
                      ? "Whitespace-only changes are hidden; click to show them. Reviewed ticks are the same either way."
                      : "Hide changes that are only whitespace (re-diffs with --ignore-all-space)")
            }
            IconButton("arrow.clockwise", help: "Reload") { reloadAll() }
            IconButton("terminal", help: "Terminal (⌃`)") { withAnimation(.easeOut(duration: 0.15)) { model.toggleTerminal(state.agent) } }
            IconButton("sidebar.right", help: model.reviewPaneOpen ? "Hide chat (⌥⌘I)" : "Show chat (⌥⌘I)") { model.reviewPaneOpen.toggle() }
        }
        .padding(.horizontal, 18).padding(.vertical, 9)
    }

    /// The header's reload, also the error banner's Retry: every commit and diff again, and the Files tab's tree.
    private func reloadAll() {
        Task { await state.reload(force: true); if model.reviewTab == .files { await state.loadFiles() } }
    }

    // The keys and what they do are in `ReviewKeymap`. ⌥⌘F also opens find (when a field has focus); ⌘G and ⇧⌘G
    // step through the matches.

    private func registerKeys() {
        let s = state
        KeyRouter.shared.clearLetters(owner: s.agent.id)
        guard model.reviewTab == .review else { return }
        let r = KeyRouter.shared, id = s.agent.id
        r.setLetter(K.markAndNext, owner: id) { s.markAndStep() }
        r.setLetter(K.markCommit, owner: id) { s.markScopeAndAdvance() }
        r.setLetter(K.tickFile, owner: id) { s.toggleCurrentFile() }
        r.setLetter(K.nextUnreviewedCommit, owner: id) { s.nextCommit() }
        r.setLetter(K.previousUnreviewedCommit, owner: id) { s.previousCommit(pendingOnly: true) }
        r.setLetter(K.nextCommit, owner: id) { s.nextCommit(pendingOnly: false) }
        r.setLetter(K.previousCommit, owner: id) { s.previousCommit() }
        r.setLetter(K.nextFile, owner: id) { s.moveFile(1) }
        r.setLetter(K.previousFile, owner: id) { s.moveFile(-1) }
        r.setLetter(K.stepper, owner: id) { s.stepper.toggle() }
        r.setLetter(K.amended, owner: id) { s.jumpToChanged() }
        r.setLetter(K.find, owner: id) { s.openFind() }
        r.setLetter(K.nextHunk, owner: id) { s.stepHunk(1) }
        r.setLetter(K.previousHunk, owner: id) { s.stepHunk(-1) }
        r.setLetter(K.lineDown, owner: id) { s.moveCursorLine(1) }
        r.setLetter(K.lineUp, owner: id) { s.moveCursorLine(-1) }
        r.setLetter(K.range, owner: id) { s.toggleRange() }
        r.setLetter(K.comment, owner: id) { s.commentAtCursor() }
        r.setLetter(K.fold, owner: id) { s.toggleCurrentFold() }
        r.setLetter(K.nextThread, owner: id) { s.stepComment(1) }
        r.setLetter(K.previousThread, owner: id) { s.stepComment(-1) }
    }
}

/// Review's bare keys: defaults live in `ContextKey`, the user's rebinds in `ShortcutStore`. `registerKeys` binds them
/// and the hints (stepper, review bar) and notices read their labels from here. Shifted keys arrive as their shifted
/// character (`J`, `{`, `)`), see `KeyRouter`. A key the user unassigned reads as a space and is never registered.
enum ReviewKeymap {
    private static func c(_ k: ContextKey) -> Character { k.character ?? "\u{0}" }
    // Files and commits
    static var nextFile: Character { c(.nextFile) }
    static var previousFile: Character { c(.previousFile) }
    static var markAndNext: Character { c(.markAndNext) }
    static var tickFile: Character { c(.tickFile) }
    static var markCommit: Character { c(.markCommit) }
    static var nextUnreviewedCommit: Character { c(.nextUnreviewedCommit) }
    static var previousUnreviewedCommit: Character { c(.previousUnreviewedCommit) }
    static var previousCommit: Character { c(.previousCommit) }
    static var nextCommit: Character { c(.nextCommit) }
    static var stepper: Character { c(.stepper) }
    static var amended: Character { c(.amended) }
    static var find: Character { c(.find) }
    // Hunks, lines and comments
    static var nextHunk: Character { c(.nextHunk) }
    static var previousHunk: Character { c(.previousHunk) }
    static var lineDown: Character { c(.lineDown) }
    static var lineUp: Character { c(.lineUp) }
    static var range: Character { c(.range) }
    static var comment: Character { c(.comment) }
    static var fold: Character { c(.fold) }
    static var nextThread: Character { c(.nextThread) }
    static var previousThread: Character { c(.previousThread) }

    /// Every Review key (assigned or not), to clear before registering again.
    static var all: [Character] { ContextKey.allCases.filter { $0.context == "review" }.compactMap { $0.character } }

    static func label(_ c: Character) -> String { c == "\u{0}" ? "–" : (c == " " ? "Space" : String(c)) }
    /// "a/b" for a pair of keys.
    static func pair(_ a: Character, _ b: Character) -> String { "\(label(a))/\(label(b))" }
}

/// How often Review reads the diff again without being asked.
enum ReviewRefresh {
    /// While a turn runs (and only after a tool call that could change files).
    static let turnInterval: Double = 12
    /// At least this long since the last read when Dashy comes to the front.
    static let activateInterval: Double = 5
}

/// "updated 12s ago" in the Review header: quiet, ticking on its own so the rest of the header doesn't re-render.
struct UpdatedAgo: View {
    let date: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { ctx in
            let s = max(0, Int(ctx.date.timeIntervalSince(date)))
            Text(s < 5 ? "updated just now" : s < 60 ? "updated \(s / 5 * 5)s ago" : s < 3600 ? "updated \(s / 60)m ago" : "updated \(s / 3600)h ago")
                .font(Typo.ui(size: 11)).foregroundStyle(.tertiary).monospacedDigit()
                .help("When the diff was last read: on reload, at the end of a turn, every \(Int(ReviewRefresh.turnInterval))s during a turn once files may have changed, and when Dashy comes to the front")
        }
    }
}

/// A 1pt divider with a wider drag target; dragging right grows the column on its left
/// (or, when `inverted`, the column on its right).
struct ColumnResizeHandle: View {
    @Binding var width: CGFloat
    let range: ClosedRange<CGFloat>
    var inverted = false
    /// Double-click puts the column back to this width.
    var reset: CGFloat?
    @ViewState private var start: CGFloat?

    var body: some View {
        Rectangle()
            .fill(Palette.line)
            .frame(width: 1)
            .overlay {
                Color.clear.frame(width: 9).contentShape(Rectangle())
                    .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                    .onTapGesture(count: 2) { if let reset { width = reset } }
                    // Global: the handle moves with the width, so a local translation feeds back and jitters.
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { g in
                        let s = start ?? width
                        start = s
                        width = min(range.upperBound, max(range.lowerBound, s + (inverted ? -g.translation.width : g.translation.width)))
                    }.onEnded { _ in start = nil })
            }
    }
}

private struct Banner: View {
    let text: String
    let icon: String
    /// The full text (a command's whole stderr), shown on hover.
    var detail: String?
    var retry: (() -> Void)?
    var dismiss: (() -> Void)?
    var body: some View {
        HStack(spacing: 8) {
            Label(text, systemImage: icon).font(Typo.ui(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(detail ?? text)
            if let retry { Button("Retry", action: retry).buttonStyle(.dashyBorderless).font(Typo.ui(size: 12)) }
            if let dismiss { IconButton("xmark", help: "Dismiss", size: .small, action: dismiss) }
        }
        .padding(10).background(Palette.subtle.opacity(0.4))
    }
}

// MARK: - Marks and repo colours

struct MarkBox: View {
    let state: ReviewMarkState
    var size: CGFloat = 14

    var body: some View {
        let accent: Color = state == .changed ? Palette.need : Palette.work
        ZStack {
            RoundedRectangle(cornerRadius: 3.5).fill(fill)
            RoundedRectangle(cornerRadius: 3.5).strokeBorder(state == .new ? Color.secondary.opacity(0.55) : accent, lineWidth: 1.3)
            switch state {
            case .reviewed: Image(systemName: "checkmark").font(Typo.ui(size: size * 0.6, weight: .bold)).foregroundStyle(.white)
            case .changed: Text("!").font(Typo.ui(size: size * 0.75, weight: .bold)).foregroundStyle(accent)
            case .partial: Rectangle().fill(accent).frame(width: size * 0.5, height: 2)
            case .new: EmptyView()
            }
        }
        .frame(width: size, height: size)
        .contentShape(Rectangle())
    }

    private var fill: Color {
        switch state {
        case .reviewed: return Palette.work
        case .changed: return Palette.needBackground
        default: return Color(nsColor: .textBackgroundColor)
        }
    }
}

/// The repo's name as plain text; identity comes from the name, not a colour.
/// A file's status letter (A added, D deleted, R renamed) in a small tinted box; plain modifications get none.
struct StatusBadge: View {
    let letter: String
    var size: CGFloat = 10

    private var tint: Color {
        switch letter {
        case "A": Palette.added
        case "D": Palette.removed
        default: Color.accentColor
        }
    }

    var body: some View {
        Text(letter).font(Typo.ui(size: size, weight: .bold, design: .monospaced)).foregroundStyle(tint)
            .frame(width: size + 6, height: size + 5)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 3))
            .fixedSize()
            .help(letter == "A" ? "Added" : letter == "D" ? "Deleted" : "Renamed")
    }
}

struct RepoTag: View {
    @Bindable var state: ReviewState
    let repo: RepoReview
    /// Bold and primary for group headers; secondary beside a file path.
    var prominent = false
    var body: some View {
        Text(repo.name).font(Typo.ui(size: 11, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            .foregroundStyle(prominent ? .primary : .secondary)
            .help(Format.tildify(repo.root))
    }
}

/// A bookmark (jj) or branch (git): grey outline with the branch glyph.
struct BranchPill: View {
    let name: String
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "arrow.triangle.branch").font(Typo.ui(size: 9, weight: .semibold))
            Text(name).font(Typo.ui(size: 10.5)).lineLimit(1).truncationMode(.middle)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6).padding(.vertical, 1.5)
        .overlay(Capsule().strokeBorder(Palette.line))
    }
}

/// One row per repo above the commit rail; picking one lists its commits.
struct RepoChips: View {
    @Bindable var state: ReviewState

    var body: some View {
        // Three rows show at a time; more scroll.
        let rowHeight = 26 * max(1, FontSettings.shared.scale)
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(state.repos) { r in chip(r).frame(height: rowHeight) }
            }
            .padding(.horizontal, 6)
        }
        .frame(height: (rowHeight + 1) * CGFloat(min(3, state.repos.count)))
        .padding(.bottom, 6)
    }

    private func chip(_ r: RepoReview) -> some View {
        let on = r.root == state.chipRepo?.root
        return HStack(spacing: 6) {
            Text(r.name).font(Typo.ui(size: 11.5)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(on ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .onTapGesture { state.selectRepoLatest(r) }
        .help(Format.tildify(r.root))
        .contextMenu { Button("Remove from review") { state.removeDirectory(r) } }
    }
}

/// The top row of the rail: every commit of the repo as one scope.
struct WholeRepoRow: View {
    @Bindable var state: ReviewState
    let repo: RepoReview

    var body: some View {
        let selected = state.scopeIsWholeRepo && state.chipRepo?.root == repo.root
        HStack(spacing: 7) {
            Text("All of this repo").font(Typo.ui(size: 11.5))
            Spacer(minLength: 4)
            Text("\(repo.commits.count) commits").font(Typo.ui(size: 10)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(selected ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .overlay(alignment: .leading) {
            if selected { RoundedRectangle(cornerRadius: 1.5).fill(Color.accentColor).frame(width: 3).padding(.vertical, 3) }
        }
        .contentShape(Rectangle())
        .onTapGesture { state.selectRepo(repo) }
    }
}

private struct MiniBar: View {
    let value: Double
    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Palette.line)
            Capsule().fill(Color.secondary.opacity(0.6)).frame(width: 34 * min(max(value, 0), 1))
        }
        .frame(width: 34, height: 3)
    }
}

/// A small search box for the commit rail and the file tree; Esc clears it.
struct ReviewFilterField: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Icon("magnifyingglass", size: .small, role: .faint, framed: false)
            TextField(placeholder, text: $text).textFieldStyle(.plain)
                .onKeyPress(.escape) {
                    if text.isEmpty { return .ignored }
                    text = ""
                    return .handled
                }
            if !text.isEmpty {
                IconButton("xmark.circle.fill", help: "Clear", size: .small, role: .faint) { text = "" }
            }
        }
        .font(Typo.ui(size: 12))
        .padding(.horizontal, 10).padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.subtle.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal, 10).padding(.bottom, 6)
    }
}

// MARK: - Rail: every repo's commits

struct ReviewRail: View {
    @Bindable var state: ReviewState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if !state.railCollapsed { SectionHeader("Repos") }
                Spacer(minLength: 0)
                if !state.railCollapsed { AddDirectoryButton(state: state) }
                IconButton(state.railCollapsed ? "chevron.right.2" : "chevron.left.2", help: state.railCollapsed ? "Expand" : "Collapse") { state.railCollapsed.toggle() }
            }
            .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 4)
            // One repo at a time: chips pick it, the rail lists its commits.
            if !state.railCollapsed && state.repos.count > 1 { RepoChips(state: state) }
            if !state.railCollapsed { ReviewFilterField(placeholder: "Filter commits", text: $state.commitFilter) }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let r = state.chipRepo {
                        let shown = r.commits.reversed().filter { state.commitFilter.isEmpty || state.matchesCommit($0) }
                        if let e = r.error, !state.railCollapsed {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(e.text).font(Typo.ui(size: 11)).foregroundStyle(.secondary).lineLimit(3)
                                    .help(e.detail)
                                HStack(spacing: 10) {
                                    Button("Retry") { r.error = nil; Task { await state.reload(force: true) } }
                                    Button("Dismiss") { r.error = nil }
                                }
                                .buttonStyle(.dashyBorderless).font(Typo.ui(size: 11))
                            }
                            .padding(.horizontal, 12).padding(.vertical, 4)
                        }
                        if !state.railCollapsed && r.commits.count > 1 && state.commitFilter.isEmpty { WholeRepoRow(state: state, repo: r) }
                        ForEach(shown) { c in RailCommitRow(state: state, repo: r, commit: c) }
                        let earlier = r.history.reversed().filter { state.commitFilter.isEmpty || state.matchesCommit($0) }
                        if !state.railCollapsed, !earlier.isEmpty {
                            Text(r.commits.isEmpty ? "No commits from this session" : "Earlier")
                                .font(Typo.ui(size: 10, weight: .semibold)).foregroundStyle(.tertiary).textCase(.uppercase)
                                .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 2)
                        }
                        ForEach(earlier) { c in RailCommitRow(state: state, repo: r, commit: c, dimmed: true) }
                        if !state.railCollapsed, state.commitFilter.isEmpty, r.history.count >= r.historyLimit {
                            Button("Show more…") { state.showMoreHistory(r) }
                                .buttonStyle(.dashyBorderless).font(Typo.ui(size: 11)).padding(.horizontal, 8).padding(.vertical, 4)
                        }
                        if r.commits.isEmpty, r.history.isEmpty, r.error == nil, !state.loading, !state.railCollapsed {
                            Text("No commits yet").font(Typo.ui(size: 11.5)).foregroundStyle(.tertiary).padding(.horizontal, 14)
                        }
                        if !state.commitFilter.isEmpty, !state.railCollapsed, shown.isEmpty, earlier.isEmpty {
                            Text("No matching commits").font(Typo.ui(size: 11.5)).foregroundStyle(.tertiary).padding(.horizontal, 14).padding(.top, 8)
                        }
                    }
                }
                .padding(.horizontal, 6)
            }
            if !state.railCollapsed {
                RowResizeHandle(height: $state.filesHeight, range: 80...520)
                RailFileList(state: state).frame(height: state.filesHeight)
                RailCommentList(state: state)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }
}

struct AddDirectoryButton: View {
    @Bindable var state: ReviewState
    @ViewState private var open = false

    var body: some View {
        IconButton("plus", help: "Add directory") { open = true }
        .popover(isPresented: $open, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(state.readOnlyDirectories) { d in
                    row("\(Format.tildify(d.root)) (read only)") { state.addDirectory(d.root) }
                }
                row("Choose folder…") {
                    let p = NSOpenPanel()
                    p.canChooseDirectories = true
                    p.canChooseFiles = false
                    p.directoryURL = URL(fileURLWithPath: state.primaryRoot).deletingLastPathComponent()
                    if p.runModal() == .OK, let url = p.url { state.addDirectory(url.path) }
                }
            }
            .padding(6)
            .frame(width: 300)
            .dashyControls()
        }
    }

    private func row(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button { open = false; action() } label: {
            Text(title).font(Typo.ui(size: 12)).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 4)
        }
        .buttonStyle(.dashyBorderless)
    }
}

/// The files of the selected commits under the rail's commit list: tick one, or click to scroll the diff to it.
struct RailFileList: View {
    @Bindable var state: ReviewState

    var body: some View {
        let groups = state.tree
        let files = groups.flatMap(\.files)
        let done = files.filter { state.status(of: $0.entries) == .reviewed }.count
        VStack(alignment: .leading, spacing: 0) {
            ReviewFilterField(placeholder: "Filter files (\(done)/\(files.count) reviewed)", text: $state.treeFilter)
                .padding(.top, 6)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(groups, id: \.repo.root) { g in
                        if groups.count > 1 { RepoTag(state: state, repo: g.repo, prominent: true).padding(.horizontal, 8).padding(.top, 4) }
                        ForEach(g.files) { f in RailFileRow(state: state, file: f) }
                    }
                    if files.isEmpty {
                        Text(state.loading ? "Loading…" : state.treeFilter.isEmpty ? "No files in this scope" : "No matching files")
                            .font(Typo.ui(size: 11.5)).foregroundStyle(.tertiary).padding(.horizontal, 14).padding(.top, 4)
                    }
                }
                .padding(.horizontal, 6)
            }
        }
    }
}

private struct RailFileRow: View {
    @Bindable var state: ReviewState
    let file: TreeFile

    var body: some View {
        let selected = state.currentFile == file.ref
        let path = file.ref.path as NSString
        let dir = path.deletingLastPathComponent
        let added = file.entries.reduce(0) { $0 + $1.file.added }, removed = file.entries.reduce(0) { $0 + $1.file.removed }
        HStack(spacing: 6) {
            Button { state.toggleFile(file) } label: { MarkBox(state: state.status(of: file.entries), size: 12) }.buttonStyle(.plain)
            // The newest commit's status when several touch the file.
            if let b = file.entries.last?.file.badge { StatusBadge(letter: b, size: 9) }
            HStack(spacing: 0) {
                if !dir.isEmpty { Text(dir + "/").foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head).layoutPriority(-1) }
                Text(path.lastPathComponent).lineLimit(1).fixedSize()
            }
            .font(Typo.ui(size: 11.5)).frame(maxWidth: .infinity, alignment: .leading).clipped()
            if added > 0 { Text("+\(added)").foregroundStyle(Palette.added) }
            if removed > 0 { Text("−\(removed)").foregroundStyle(Palette.removed) }
        }
        .font(Typo.ui(size: 10, design: .monospaced))
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(selected ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture { state.show(file) }
        .help(file.entries.last?.file.renamedFrom.map { "\($0) → \(file.ref.path)" } ?? file.ref.path)
    }
}

/// The horizontal twin of `ColumnResizeHandle`: drag up to give the file list more room.
struct RowResizeHandle: View {
    @Binding var height: CGFloat
    let range: ClosedRange<CGFloat>
    @ViewState private var start: CGFloat?

    var body: some View {
        Rectangle().fill(Palette.line).frame(height: 1)
            .overlay {
                Color.clear.frame(height: 9).contentShape(Rectangle())
                    .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { g in
                        let s = start ?? height
                        start = s
                        height = min(range.upperBound, max(range.lowerBound, s - g.translation.height))
                    }.onEnded { _ in start = nil })
            }
    }
}

struct RailCommitRow: View {
    @Bindable var state: ReviewState
    let repo: RepoReview
    let commit: Commit
    /// An earlier commit of the repo, not from this session.
    var dimmed = false

    var body: some View {
        let mark = state.commitState(repo, commit)
        let selected = state.isSelected(repo, commit)
        // In "All", the commits that change the file being viewed are tinted, so you can see where it came from.
        let touchesFile = state.scope == .all && (state.currentTreeFile?.entries.contains { $0.repo.root == repo.root && $0.commit.id == commit.id } ?? false)
        let names = branchNames
        // Bookmarks sit on a small line above their commit (outside the highlight); the commit itself is one dense line.
        VStack(alignment: .leading, spacing: 0) {
            if !state.railCollapsed && !names.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.branch").font(Typo.ui(size: 9, weight: .semibold))
                    Text(names.joined(separator: " · ")).font(Typo.ui(size: 10)).lineLimit(1).truncationMode(.middle)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6).padding(.top, 3).padding(.bottom, 1)
            }
            VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                Button { state.toggleCommit(repo, commit) } label: { MarkBox(state: mark) }.buttonStyle(.plain)
                    .help(mark == .changed ? "Amended since you reviewed it" : commit.isWorkingCopy ? "Mark the working copy's files reviewed" : "Mark this commit reviewed")
                if !state.railCollapsed {
                    if commit.isWorkingCopy {
                        Image(systemName: "pencil.line").font(Typo.ui(size: 11)).foregroundStyle(.secondary)
                    }
                    Text(title).font(Typo.ui(size: 11.5)).lineLimit(1)
                        .foregroundStyle((mark == .reviewed && !selected) || dimmed ? .secondary : .primary)
                    Spacer(minLength: 4)
                    let open = state.openComments(repo, commit)
                    if open > 0 { Pill(text: "\(open)", style: .accent).fixedSize() }
                    if let n = state.fileCounts(repo, commit) {
                        Text("\(n.done)/\(n.total)").font(Typo.ui(size: 10)).foregroundStyle(.tertiary).fixedSize()
                            .help("\(n.done) of \(n.total) files reviewed")
                    }
                }
            }
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
            .background(selected ? Color.accentColor.opacity(0.16) : touchesFile ? Color.accentColor.opacity(0.07) : .clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay(alignment: .leading) {
                if selected { RoundedRectangle(cornerRadius: 1.5).fill(Color.accentColor).frame(width: 3).padding(.vertical, 3) }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { state.selectCommit(repo, commit, extend: NSEvent.modifierFlags.contains(.shift)) }
        .help({ let t = commit.isWorkingCopy && !commit.subject.isEmpty ? "Working copy: \(title)" : title
                return state.turn(for: commit, in: repo).map { "\(t) · turn \($0)" } ?? t }())
        .contextMenu {
            Button(mark == .reviewed ? "Mark Unreviewed" : "Mark Reviewed") { state.toggleCommit(repo, commit) }
            // jj copies the change id (the working copy has one too); git's working copy has no sha to copy.
            if repo.vcs?.kind == .jj {
                Button("Copy Change ID") { copy(commit.id) }
            } else if repo.vcs?.kind == .git, !commit.isWorkingCopy {
                Button("Copy Commit SHA") { copy(commit.commitId) }
            }
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    private var title: String {
        // The working copy is marked by an icon in the row, so its text is just the subject.
        if commit.isWorkingCopy && commit.subject.isEmpty { return "Working copy" }
        return commit.subject.isEmpty ? "(no description)" : commit.subject
    }

    /// Bookmarks (jj) or branches (git) on the commit, once each.
    private var branchNames: [String] {
        var seen = Set<String>()
        return commit.bookmarks.filter { seen.insert($0).inserted }
    }
}

// MARK: - File tree for the scope

/// Every changed file of the scope in one scrolling list: the commit's details first, then a toolbar, then
/// each file (once per commit that touches it). Generated and reviewed files are folded.
struct ReviewFileList: View {
    @Bindable var state: ReviewState
    @ViewState private var pos = ScrollPosition()
    @ViewState private var restored = false

    var body: some View {
        let entries = state.scopeEntries
        VStack(spacing: 0) {
            toolbar(entries)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                        ScopeHeader(state: state).id("scope-header")
                        if entries.contains(where: { $0.repo.isPartial }) {
                            Text("No jj or git repository here, so this diff is rebuilt from the agent's tool calls. Edits made through Bash are missing.")
                                .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).padding(.horizontal, 18).padding(.bottom, 8)
                        }
                        // Each file's header stays at the top while its diff scrolls, so it can be ticked off at the end.
                        ForEach(entries) { e in
                            Section {
                                EntryDiff(state: state, entry: e, part: .body)
                                Divider()
                            } header: {
                                EntryDiff(state: state, entry: e, part: .header).id(e.id)
                            }
                        }
                        if entries.isEmpty {
                            Text(state.loading ? "Loading…" : state.treeFilter.isEmpty ? "No files in this scope" : "No matching files")
                                .font(Typo.ui(size: 12)).foregroundStyle(.tertiary).padding(18)
                        }
                    }
                    .padding(.bottom, 24)
                }
                // Back from the Files tab or Overview: return to where the list was. Offsets are recorded only after that.
                .scrollPosition($pos)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
                    if restored { state.reviewScrollY = y }
                }
                .task {
                    try? await Task.sleep(for: .milliseconds(80))
                    if state.reviewScrollY > 0 { pos.scrollTo(y: state.reviewScrollY) }
                    restored = true
                }
                // j/k and auto-advance change the current file; bring it into view.
                .onChange(of: state.currentFile) { _, f in
                    // The cursor moved into the file: it scrolls to its own line.
                    if state.skipFileScroll { state.skipFileScroll = false; return }
                    guard let f, let e = entries.first(where: { $0.repo.root == f.repo && $0.file.path == f.path }) else { return }
                    // The first file sits under the commit's details, so go to the top rather than hide them.
                    withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(e.id == entries.first?.id ? "scope-header" : e.id, anchor: .top) }
                }
                // Entries coming and going (reload, scope change) change what matches.
                .onChange(of: entries.map(\.id)) { _, _ in state.refreshFind() }
                // In a view of its own, so a cursor step re-renders only it, not this list.
                .background(CursorScroller(state: state, proxy: proxy))
                // A find hit: the file comes into view first (the lazy stack has to build it), then the line, retried.
                .onChange(of: state.findScroll?.token) { _, _ in
                    guard let hit = state.findScroll?.hit else { return }
                    Task { @MainActor in
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(hit.entry, anchor: .top) }
                        for delay in [150, 300, 500] as [UInt64] {
                            try? await Task.sleep(nanoseconds: delay * 1_000_000)
                            guard state.findScroll?.hit == hit else { return }
                            withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("find|\(hit.entry)|\(hit.line)", anchor: .center) }
                        }
                    }
                }
                // A comment picked in the rail: the file comes into view first, then the thread (retried, since the
                // lazy stack may not have laid the thread out yet).
                .onChange(of: state.commentScroll?.token) { _, _ in
                    guard let id = state.commentScroll?.id else { return }
                    Task { @MainActor in
                        for delay in [300, 500, 700] as [UInt64] {
                            try? await Task.sleep(nanoseconds: delay * 1_000_000)
                            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
                        }
                    }
                }
            }
        }
    }

    private func toolbar(_ entries: [ReviewEntry]) -> some View {
        let done = entries.filter { state.status(of: [$0]) == .reviewed }.count
        let generated = entries.filter { $0.repo.generated.contains($0.file.path) && state.isFolded($0) }.count
        let allFolded = !entries.isEmpty && entries.allSatisfy { state.isFolded($0) }
        return HStack(spacing: 10) {
            MiniBar(value: entries.isEmpty ? 0 : Double(done) / Double(entries.count))
            Text("\(done) of \(entries.count) reviewed").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
            if generated > 0 { Text("\(generated) generated folded").font(Typo.ui(size: 11.5)).foregroundStyle(.tertiary) }
            DiffFindField(state: state)
            Spacer(minLength: 8)
            Button { state.wrapCode.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: state.wrapCode ? "text.alignleft" : "arrow.left.and.right")
                    Text(state.wrapCode ? "Wrap" : "No wrap")
                }
            }
            .buttonStyle(.dashyBorderless).font(Typo.ui(size: 11.5))
            .help(state.wrapCode ? "Long lines wrap; click to scroll them sideways instead" : "Long lines scroll sideways; click to wrap them")
            Button(allFolded ? "Unfold all" : "Fold all") { state.foldAll(!allFolded) }
                .buttonStyle(.dashyBorderless).font(Typo.ui(size: 11.5))
                .disabled(entries.isEmpty)
        }
        .padding(.horizontal, 18).padding(.vertical, 6)
    }
}

/// Brings the keyboard cursor's line into view. A step into another file brings the file in first (the lazy list
/// may not have built its lines yet), then the line, retried; a step within a file scrolls only as far as needed.
private struct CursorScroller: View {
    @Bindable var state: ReviewState
    let proxy: ScrollViewProxy
    /// The stepper's list is rebuilt for each file, after the step that moved into it: scroll once it is there.
    /// (Not the full list, which comes back to its remembered offset instead.)
    var scrollOnAppear = false

    var body: some View {
        Color.clear
            .onChange(of: state.cursorScroll?.token) { _, _ in scroll(hop: false) }
            .onAppear {
                guard scrollOnAppear else { return }
                state.skipFileScroll = false   // only the full list reads it
                if state.cursorScroll != nil { scroll(hop: true) }
            }
    }

    private func scroll(hop forced: Bool) {
                guard let s = state.cursorScroll else { return }
                let anchor: UnitPoint? = s.center ? .center : nil
                Task { @MainActor in
                    if s.hop || forced || s.target == s.entry {
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(s.entry, anchor: .top) }
                        if s.target == s.entry { return }
                        for delay in [120, 300] as [UInt64] {
                            try? await Task.sleep(nanoseconds: delay * 1_000_000)
                            guard state.cursorScroll?.token == s.token else { return }
                            withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(s.target, anchor: anchor ?? .center) }
                        }
                    } else {
                        withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(s.target, anchor: anchor) }
                    }
                }
    }
}

/// The toolbar's search over the diff text: matches light up in place, ↩ and ⇧↩ (or ⌘G and ⇧⌘G) step through them.
struct DiffFindField: View {
    @Bindable var state: ReviewState
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Icon("magnifyingglass", size: .small, role: .faint, framed: false)
            TextField("Find in diff (/)", text: Binding(get: { state.findQuery }, set: { state.setFind($0) }))
                .textFieldStyle(.plain)
                .focused($focused)
                .onKeyPress(.return, phases: .down) { press in
                    state.stepFind(press.modifiers.contains(.shift) ? -1 : 1)
                    return .handled
                }
                .onKeyPress(.escape) {
                    guard !state.findQuery.isEmpty else { focused = false; return .handled }
                    state.setFind("")
                    return .handled
                }
            if !state.findQuery.isEmpty {
                // The count of the last search; the search runs once typing pauses.
                Text(state.findApplied.isEmpty ? " " : state.findHits.isEmpty ? "No matches" : "\(state.findCurrent + 1) / \(state.findHits.count)")
                    .font(Typo.ui(size: 11)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                IconButton("chevron.up", help: "Previous match (⇧⌘G)", size: .small) { state.stepFind(-1) }
                    .disabled(state.findHits.isEmpty)
                IconButton("chevron.down", help: "Next match (⌘G)", size: .small) { state.stepFind(1) }
                    .disabled(state.findHits.isEmpty)
                IconButton("xmark.circle.fill", help: "Clear", size: .small, role: .faint) { state.setFind("") }
            }
        }
        .font(Typo.ui(size: 12))
        .padding(.horizontal, 8).padding(.vertical, 3)
        .frame(minWidth: 140, maxWidth: 280)
        .background(Palette.subtle.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
        .task(id: state.findFocusToken) {
            guard state.findWantsFocus else { return }
            state.findWantsFocus = false
            focused = true
        }
    }
}

/// Top of the file browser: what is being reviewed. For one commit that's its message, its bookmarks and
/// buttons to copy its ids.
struct ScopeHeader: View {
    @Bindable var state: ReviewState
    @ViewState private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if state.scopeIsSingleCommit, let (_, c) = state.selectedCommits.first {
                Text(c.isWorkingCopy && c.subject.isEmpty ? "Working copy" : (c.subject.isEmpty ? "(no description)" : c.subject))
                    .font(Typo.ui(size: 14, weight: .medium)).lineLimit(3).textSelection(.enabled)
                if !c.body.isEmpty {
                    Text(c.body).font(Typo.ui(size: 12)).foregroundStyle(.secondary).lineLimit(10).textSelection(.enabled)
                }
            } else if state.scopeIsRange {
                Text(state.scopeIsWholeRepo ? "All of \(state.chipRepo?.name ?? "this repo")" : "\(state.selectedCommits.count) commits")
                    .font(Typo.ui(size: 14, weight: .medium))
                Text(state.selectedCommits.reversed().map { $0.1.subject }.filter { !$0.isEmpty }.joined(separator: "\n"))
                    .font(Typo.ui(size: 12)).foregroundStyle(.secondary).lineLimit(6)
            } else {
                Text("All changes").font(Typo.ui(size: 14, weight: .medium))
            }
            actions
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(Palette.subtle.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
        .padding(10)
    }

    /// Bookmarks, the id copy buttons and the review button, all on one line.
    @ViewBuilder private var actions: some View {
        if case .commits = state.scope, !state.selectedCommits.isEmpty {
            let reviewed = state.selectedCommits.allSatisfy { state.commitState($0.0, $0.1) == .reviewed }
            HStack(spacing: 8) {
                if state.scopeIsSingleCommit, let (repo, c) = state.selectedCommits.first {
                    ForEach(unique(c.bookmarks), id: \.self) { BranchPill(name: $0) }
                    if repo.vcs != nil, c.id != "WORKTREE" {
                        // A git commit has one id; a jj commit has a change id (stable across amends) and a commit id.
                        if repo.vcs?.kind == .jj { idChip("jj", value: c.id) }
                        idChip("git", value: c.commitId)
                    }
                    let es = state.entries(repo, c)
                    let added = es.reduce(0) { $0 + $1.file.added }, removed = es.reduce(0) { $0 + $1.file.removed }
                    if added > 0 || removed > 0 {
                        HStack(spacing: 4) {
                            Text("+\(added)").foregroundStyle(Palette.added)
                            Text("−\(removed)").foregroundStyle(Palette.removed)
                        }
                        .font(Typo.mono(size: 11))
                        .help("\(added + removed) lines changed in \(es.count) files")
                    }
                }
                Spacer(minLength: 8)
                Button { reviewed ? state.toggleCommit(state.selectedCommits[0].0, state.selectedCommits[0].1) : state.markScopeAndAdvance() } label: {
                    HStack(spacing: 6) {
                        Text(reviewed ? "✓ Reviewed" : "Mark \(markNoun) reviewed")
                        Kbd(K.label(K.markCommit))
                    }
                }
                .buttonStyle(reviewed ? .dashy : .dashyProminent)
                .controlSize(.small)
            }
        }
    }

    /// What the review button marks: a range, the working copy (its files, as it isn't a commit yet) or a commit.
    private var markNoun: String {
        if state.scopeIsRange { return "range" }
        return state.selectedCommits.first?.1.isWorkingCopy == true ? "all files" : "commit"
    }

    private func unique(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }

    /// "jj: kttrwo" with a copy button; the label is only shown, the full id is what gets copied.
    private func idChip(_ label: String, value: String) -> some View {
        HStack(spacing: 4) {
            Text("\(label): \(value.prefix(8))").font(Typo.mono(size: 11)).foregroundStyle(.secondary).textSelection(.enabled)
            IconButton(copied == label ? "checkmark" : "doc.on.doc", help: "Copy \(value)", size: .small) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
                copied = label
                Task { try? await Task.sleep(for: .seconds(1.2)); if copied == label { copied = nil } }
            }
        }
    }
}

// MARK: - Diff

/// The selected file (the stepper), once per commit in scope that touches it.
struct EntryList: View {
    @Bindable var state: ReviewState

    var body: some View {
        if let file = state.currentTreeFile {
            ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16, pinnedViews: .sectionHeaders) {
                    if file.entries.contains(where: { $0.repo.isPartial }) {
                        Banner(text: "No jj or git repository here, so this diff is rebuilt from the agent's tool calls. Edits made through Bash are missing.",
                               icon: "info.circle")
                    }
                    if file.entries.count > 1 {
                        Text("\(file.entries.count) commits change this file. Each is shown and reviewed on its own.")
                            .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).padding(.horizontal, 18)
                    }
                    ForEach(file.entries) { e in
                        Section { EntryDiff(state: state, entry: e, part: .body) } header: { EntryDiff(state: state, entry: e, part: .header).id(e.id) }
                    }
                }
                .padding(.bottom, 24)
            }
            .background(CursorScroller(state: state, proxy: proxy, scrollOnAppear: true))
            }
            // A different file starts at the top, not wherever the last one was scrolled to.
            .id(file.ref)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "checkmark.circle").font(Typo.ui(size: 30)).foregroundStyle(.tertiary)
                Text(state.loading ? "Loading…" : "No changes").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct StepperView: View {
    @Bindable var state: ReviewState

    var body: some View {
        let files = state.flatFiles
        let i = files.firstIndex { $0.ref == state.currentFile } ?? 0
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Pill(text: "file \(files.isEmpty ? 0 : i + 1) of \(files.count)").fixedSize()
                if let f = state.currentTreeFile, let r = state.repos.first(where: { $0.root == f.ref.repo }) { RepoTag(state: state, repo: r) }
                Spacer()
                ViewThatFits(in: .horizontal) {
                    Text("\(K.label(K.markAndNext)) reviewed, next · \(K.label(K.tickFile)) tick file · \(K.pair(K.nextFile, K.previousFile)) file · \(K.pair(K.nextHunk, K.previousHunk)) hunk · \(K.label(K.comment)) comment · \(K.label(K.markCommit)) mark commit · \(K.label(K.stepper)) back to tree")
                    Text("\(K.label(K.markAndNext)) next · \(K.label(K.tickFile)) tick · \(K.pair(K.nextFile, K.previousFile)) file · \(K.pair(K.nextHunk, K.previousHunk)) hunk · \(K.label(K.comment)) comment · \(K.label(K.stepper)) tree")
                    Text("\(K.label(K.markAndNext)) next · \(K.pair(K.nextFile, K.previousFile)) file · \(K.pair(K.nextHunk, K.previousHunk)) hunk · \(K.label(K.stepper)) tree")
                }
                .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 18).padding(.vertical, 8)
            Divider()
            EntryList(state: state)
        }
    }
}

struct LineFrame: Equatable {
    let line: DiffLine
    let frame: CGRect
}

struct LineFramesKey: PreferenceKey {
    static let defaultValue: [LineFrame] = []
    static func reduce(value: inout [LineFrame], nextValue: () -> [LineFrame]) { value += nextValue() }
}

/// The diff lines' frames, kept out of view state so layout passes don't re-render the diff.
final class LineFrames { var items: [LineFrame] = [] }

struct EntryDiff: View {
    /// `header` and `body` are the two halves of a pinned-header section; `all` is both in one view.
    enum Part { case all, header, body }
    @Bindable var state: ReviewState
    let entry: ReviewEntry
    var part: Part = .all
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    /// The pane's width, for the horizontal scroll when lines don't wrap.
    @ViewState private var viewport: CGFloat = 600

    private var dark: Bool { scheme == .dark }
    /// The colours depend on the diff's content, the colour scheme and whether the "since review" diff is shown.
    /// A "since review" diff starts as the full one and is swapped for the interdiff once that loads, so whether it has arrived is part of the key.
    private var highlightKey: String { "\(entry.id)|\(entry.fingerprint)|\(dark)|\(showingSince)|\(state.interdiffs[entry.id] != nil)|\(entry.ignoresWhitespace)" }
    /// The word marks don't depend on the scheme.
    private var wordKey: String { "\(entry.id)|\(entry.fingerprint)|\(showingSince)|\(state.interdiffs[entry.id] != nil)|\(entry.ignoresWhitespace)" }
    private var showingSince: Bool { state.sinceReview.contains(entry.id) }
    private var file: FileDiff { showingSince ? (state.interdiffs[entry.id] ?? entry.file) : entry.file }
    private var folded: Bool { state.isFolded(entry) }
    private var generated: Bool { entry.repo.generated.contains(entry.file.path) }

    var body: some View {
        let mark = state.status(of: [entry])
        let byLine = commentsByLine
        let folded = self.folded
        // Built once per render, for the rows and for the orphaned comments.
        let rows = folded || part == .header ? [] : self.rows
        VStack(alignment: .leading, spacing: 0) {
            if part != .body {
            HStack(spacing: 8) {
                Image(systemName: "chevron.down").font(Typo.ui(size: 9, weight: .medium)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(folded ? -90 : 0)).frame(width: 10)
                Button { state.toggleEntry(entry) } label: { MarkBox(state: mark) }.buttonStyle(.plain)
                    .help(mark == .changed ? "Amended since you reviewed it" : mark == .reviewed ? "Mark unreviewed" : "Mark reviewed and fold")
                if let b = entry.file.badge { StatusBadge(letter: b) }
                Group {
                    if let old = entry.file.renamedFrom {
                        Text("\(old) → \(entry.file.path)")
                    } else {
                        Text(entry.file.path)
                    }
                }
                .font(Typo.ui(size: 12.5, design: .monospaced)).lineLimit(1).truncationMode(.head)
                .help(entry.file.renamedFrom.map { "Renamed from \($0)" } ?? entry.file.path)
                IconButton("doc.on.doc", help: "Copy file path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(entry.file.path, forType: .string)
                    state.notice = "Copied \(entry.file.path)"
                }
                if generated { Pill(text: "generated").fixedSize() }
                if let m = entry.file.modeChange { Pill(text: "mode \(m)").fixedSize() }
                if file.added > 0 { Text("+\(file.added)").foregroundStyle(Palette.added).font(Typo.ui(size: 12, design: .monospaced)) }
                if file.removed > 0 { Text("−\(file.removed)").foregroundStyle(Palette.removed).font(Typo.ui(size: 12, design: .monospaced)) }
                Spacer()
                if state.canShowSinceReview(entry) {
                    Button(showingSince ? "Full diff" : "Only what changed") { state.toggleSinceReview(entry) }
                        .buttonStyle(.dashyBorderless).font(Typo.ui(size: 12))
                }
                IconButton("doc.text", help: "View the full file (working copy)") {
                    model.openFilePopup(state, repo: entry.repo.root, path: entry.file.path)
                }
                .disabled(file.status == .deleted)
                IconButton("folder", help: "Show in the Files tab") {
                    state.showFullFile(repo: entry.repo.root, path: entry.file.path)
                    model.reviewTab = .files
                }
                .disabled(file.status == .deleted)
            }
            .padding(.horizontal, 18).padding(.vertical, 8)
            // Opaque, so the code scrolling underneath doesn't show through while the header is pinned.
            .background(Palette.subtle.opacity(0.5))
            .background(Color(nsColor: .windowBackgroundColor))
            .contentShape(Rectangle())
            .onTapGesture { state.setFolded(entry, !folded) }
            if !folded { Divider() }
            }
            if part != .header {
            if folded && state.isFoldedForSize(entry) {
                largeDiffRow
            }
            if !folded && file.isBinary {
                Text("Binary file").font(Typo.ui(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 18).padding(.vertical, 8)
            }
            if !folded, !showingSince, let note = entry.whitespaceOnly ? "Only whitespace changed (hidden by Ignore whitespace)" : file.emptyNote {
                Text(note).font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                    .padding(.horizontal, 18).padding(.vertical, 8)
            }
            if !folded {
                let wrap = state.wrapCode
                let lines = EntryDiffRowsGate(state: state, entry: entry, rows: rows, rowsToken: rowsToken(rows), byLine: byLine,
                                              viewport: viewport, wrap: wrap)
                if wrap {
                    lines
                } else {
                    // One scroll for the whole file, so its lines move together; the width keeps tints and threads full.
                    ScrollView(.horizontal) {
                        lines.frame(minWidth: viewport, alignment: .leading)
                    }
                }
            }
            let orphans = folded ? [] : orphanComments(byLine, rows: rows)
            if !orphans.isEmpty {
                Text("Comments on lines not in this diff").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                    .padding(.horizontal, 18).padding(.top, 14)
                ForEach(orphans) { c in CommentThread(state: state, comment: c) }
            }
            }
        }
        .background(GeometryReader { g in
            Color.clear
                .onAppear { viewport = g.size.width }
                .onChange(of: g.size.width) { _, w in viewport = w }
        })
        // Colour the code once it's on screen (not while folded).
        // Folded is part of the id: a file that started folded (generated, reviewed) is coloured when it is opened.
        .task(id: "\(highlightKey)|\(folded)") {
            guard !folded, part != .header else { return }
            // Word marks first: they are quick and off the main thread; the highlighter queues behind other files.
            await state.computeWordMarks(key: wordKey, hunks: file.hunks)
            await state.highlightHunks(key: highlightKey, path: entry.file.path, hunks: file.hunks, dark: dark)
        }
    }

    /// In place of a large file's lines until asked for: building thousands of line views makes the review slow.
    private var largeDiffRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "text.badge.xmark").font(Typo.ui(size: 11)).foregroundStyle(.secondary)
            Text("Large diff — \(entry.file.changedLines.formatted()) changed lines, folded").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
            Button("Show") { state.setFolded(entry, false) }
                .buttonStyle(.dashyBorderless).font(Typo.ui(size: 12))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.subtle.opacity(0.4))
        .contentShape(Rectangle())
        .onTapGesture { state.setFolded(entry, false) }
    }

    /// Changes whenever the rows would draw differently (lines expanded, colours arrived, another scheme), so the
    /// line views can skip re-rendering when it is the same.
    private func rowsToken(_ rows: [Row]) -> String {
        "\(highlightKey)|\(state.hunkSpans[highlightKey] != nil)|\(state.wordMarks[wordKey] != nil)|\(state.fileSpans["\(entry.id)|\(dark)"] != nil)|\(rows.count)|\(rows.first?.id ?? "")|\(rows.last?.id ?? "")"
    }

    static func lineNo(_ l: DiffLine) -> Int? { l.newLine ?? l.oldLine }

    struct Row {
        /// A line carries its syntax colours and its word-level changes (`IntralineDiff`), when worked out.
        enum Kind { case hunk(String), line(DiffLine, [CodeSpan]?, [Range<Int>]?), gap(DiffGap, hidden: Int?) }
        /// Stable across re-renders: expanding a gap adds rows without renaming the ones below, so their views
        /// (and the state of the threads under them) are kept.
        var id: String
        var kind: Kind

        static func hunk(_ index: Int, _ title: String) -> Row { Row(id: "h\(index)", kind: .hunk(title)) }
        /// A line is its number and side: new-side numbers for added and context lines, old-side for removed ones.
        static func line(_ l: DiffLine, _ spans: [CodeSpan]?, _ changes: [Range<Int>]? = nil) -> Row {
            Row(id: l.newLine.map { "n\($0)" } ?? "o\(l.oldLine ?? -1)", kind: .line(l, spans, changes))
        }
        static func gap(_ g: DiffGap, hidden: Int?) -> Row { Row(id: "g\(g.index)", kind: .gap(g, hidden: hidden)) }
    }

    /// The hunks, with the unchanged lines between them (and before and after) shown as far as they were expanded.
    private var rows: [Row] {
        var out: [Row] = []
        out.reserveCapacity(file.hunks.reduce(0) { $0 + $1.lines.count + 1 })
        // Not for a "since review" view, a binary file, or one whose hunks already cover everything (added, deleted).
        let expandable = !showingSince && !file.isBinary && file.status != .deleted && file.status != .added
        let gaps = DiffExpansion.gaps(file.hunks)
        let lines = state.fileLines[entry.id]
        let fileColors = state.fileSpans["\(entry.id)|\(dark)"]
        let colors = state.hunkSpans[highlightKey]
        let words = state.wordMarks[wordKey]
        func addGap(_ g: DiffGap) {
            guard expandable else { return }
            let v = DiffExpansion.visible(g, file: lines, reveal: state.gapReveal["\(entry.id)#\(g.index)"] ?? GapReveal())
            func spans(_ l: DiffLine) -> [CodeSpan]? {
                guard let n = l.newLine, let fileColors, n >= 1, n <= fileColors.count else { return nil }
                return fileColors[n - 1]
            }
            for l in v.top { out.append(.line(l, spans(l))) }
            if v.hidden != 0 { out.append(.gap(g, hidden: v.hidden)) }
            for l in v.bottom { out.append(.line(l, spans(l))) }
        }
        for (i, h) in file.hunks.enumerated() {
            addGap(gaps[i])
            out.append(.hunk(i, h.title))
            // Removed lines take the old side's colours, the others the new side's.
            let spans = DiffColoring.lineSpans(h, colors.flatMap { i < $0.count ? $0[i] : nil })
            let marks = words.flatMap { i < $0.count ? $0[i] : nil }
            for (k, l) in h.lines.enumerated() { out.append(.line(l, spans[k], marks?[k])) }
        }
        if let last = gaps.last { addGap(last) }
        return out
    }

    static func key(_ l: DiffLine) -> String { "\(lineNo(l) ?? -1)-\(l.newLine == nil)" }

    private var commentsByLine: [String: [ReviewComment]] {
        Dictionary(grouping: state.comments(on: entry)) {
            "\($0.anchor.endLine)-\($0.anchor.onOldSide)"
        }
    }

    private func orphanComments(_ byLine: [String: [ReviewComment]], rows: [Row]) -> [ReviewComment] {
        // Only the commit's own diff lists them, so a "since review" view doesn't repeat them.
        guard !showingSince, !byLine.isEmpty else { return [] }
        var present = Set<String>()
        for h in entry.file.hunks { for l in h.lines { present.insert(Self.key(l)) } }
        // Context lines expanded into view show their own threads.
        for r in rows { if case .line(let l, _, _) = r.kind { present.insert(Self.key(l)) } }
        return byLine.filter { !present.contains($0.key) }.flatMap(\.value).sorted { $0.createdAt < $1.createdAt }
    }
}

/// Reads what changes on every click, drag step and find keystroke (the selection and the find state) and passes
/// on only the part that concerns this file, so the rows of the other files aren't rebuilt.
private struct EntryDiffRowsGate: View {
    @Bindable var state: ReviewState
    let entry: ReviewEntry
    let rows: [EntryDiff.Row]
    let rowsToken: String
    let byLine: [String: [ReviewComment]]
    let viewport: CGFloat
    let wrap: Bool

    var body: some View {
        let sel = state.selection.flatMap { s in
            s.repoRoot == entry.repo.root && s.path == entry.file.path && s.change == entry.commentChange ? s : nil
        }
        let q = state.findApplied
        let i = state.findCurrent
        let hit = i >= 0 && i < state.findHits.count ? state.findHits[i] : nil
        let cursor = state.cursor.flatMap { $0.entry == entry.id ? EntryDiff.key($0.line) : nil }
        EntryDiffRows(state: state, entry: entry, rows: rows, rowsToken: rowsToken, byLine: byLine, viewport: viewport, wrap: wrap,
                      selection: sel, selecting: sel != nil && state.selecting, find: q,
                      currentHit: hit?.entry == entry.id ? hit?.line : nil, cursor: cursor)
            .equatable()
    }
}

/// One file's diff lines, hunk headers, expandable gaps and threads, with press-and-drag line selection.
/// Re-renders only when its inputs change (see `==`).
private struct EntryDiffRows: View, Equatable {
    let state: ReviewState
    let entry: ReviewEntry
    let rows: [EntryDiff.Row]
    let rowsToken: String
    let byLine: [String: [ReviewComment]]
    let viewport: CGFloat
    let wrap: Bool
    /// The selection, when it is in this file.
    let selection: ReviewState.LineSelection?
    let selecting: Bool
    let find: String
    /// `EntryDiff.key` of the current find hit, when it is in this file.
    let currentHit: String?
    /// `EntryDiff.key` of the keyboard cursor's line, when it is in this file.
    let cursor: String?
    @Environment(\.colorScheme) private var scheme
    @ViewState private var lineFrames = LineFrames()
    @ViewState private var dragAnchor: DiffLine?
    @ViewState private var dragHead: DiffLine?

    nonisolated static func == (a: Self, b: Self) -> Bool {
        MainActor.assumeIsolated {
            a.entry.id == b.entry.id && a.rowsToken == b.rowsToken && a.rows.count == b.rows.count && a.byLine == b.byLine
                && a.viewport == b.viewport && a.wrap == b.wrap && a.selection == b.selection && a.selecting == b.selecting
                && a.find == b.find && a.currentHit == b.currentHit && a.cursor == b.cursor && a.state === b.state
        }
    }

    private var dark: Bool { scheme == .dark }

    var body: some View {
        let opts: String.CompareOptions = find.contains(where: \.isUppercase) ? [] : [.caseInsensitive]
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows, id: \.id) { row in
                switch row.kind {
                case .hunk(let title):
                    Text(title).font(Typo.ui(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.vertical, 4)
                        .background(Palette.hunkBackground)
                case .line(let l, let spans, let changes):
                    let key = EntryDiff.key(l)
                    VStack(alignment: .leading, spacing: 0) {
                        // Only lines with a match get the query, so the others stay as they were while you type.
                        let matches = !find.isEmpty && l.text.range(of: find, options: opts) != nil
                        lineRow(l, spans, changes, find: matches ? find : "", current: currentHit == key, cursor: cursor == key)
                            .id("find|\(entry.id)|\(key)")
                        // Without wrapping the rows are as wide as the longest line; threads stay the width of the pane.
                        threads(after: l, comments: byLine[key] ?? []).frame(width: wrap ? nil : viewport)
                    }
                case .gap(let g, let hidden):
                    gapRow(g, hidden: hidden)
                }
            }
        }
        .coordinateSpace(name: Self.rowSpace)
        .onPreferenceChange(LineFramesKey.self) { lineFrames.items = $0 }
        .gesture(dragSelect)
    }

    private func isSelected(_ l: DiffLine) -> Bool {
        guard let s = selection, let n = EntryDiff.lineNo(l) else { return false }
        return (l.newLine == nil) == s.oldSide && n >= s.start && n <= s.end
    }

    private func lineRow(_ l: DiffLine, _ spans: [CodeSpan]?, _ changes: [Range<Int>]?, find: String, current: Bool, cursor: Bool) -> some View {
        let selected = isSelected(l)
        let quoted = selected ? (selection?.quoted ?? []) : []
        return DiffLineRow(line: l, spans: spans, wrap: wrap, find: find, findCurrent: current, changes: changes)
            .overlay(alignment: .leading) { if selected { Rectangle().fill(Color.accentColor).frame(width: 3) } }
            .background(selected ? Color.accentColor.opacity(0.08) : .clear)
            // The keyboard cursor: an outline, so it reads apart from the selection's bar and tint.
            .overlay { if cursor { RoundedRectangle(cornerRadius: 2).strokeBorder(Color.accentColor.opacity(0.85), lineWidth: 1.5).allowsHitTesting(false) } }
            .contentShape(Rectangle())
            .contextMenu {
                if quoted.count > 1 {
                    Button("Copy \(quoted.count) Selected Lines") { Self.copy(quoted.joined(separator: "\n")) }
                }
                Button("Copy Line") { Self.copy(l.text) }
            }
            .background(GeometryReader { g in
                Color.clear.preference(key: LineFramesKey.self, value: [LineFrame(line: l, frame: g.frame(in: .named(Self.rowSpace)))])
            })
    }

    private static let rowSpace = "diff-rows"

    private static func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    @ViewBuilder private func threads(after l: DiffLine, comments: [ReviewComment]) -> some View {
        ForEach(comments) { c in CommentThread(state: state, comment: c) }
        if !selecting, let s = selection, s.end == (EntryDiff.lineNo(l) ?? -1), s.oldSide == (l.newLine == nil) {
            CommentComposer(state: state)
        }
    }

    /// Press on a line to comment on it, drag across lines to take a range.
    private var dragSelect: some Gesture {
        let frames = lineFrames
        return DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.rowSpace))
            .onChanged { g in
                func hit(_ p: CGPoint) -> DiffLine? {
                    frames.items.first { $0.frame.minY <= p.y && p.y < $0.frame.maxY }?.line
                }
                guard let a = hit(g.startLocation), let b = hit(g.location) else { return }
                state.selecting = true
                if dragAnchor != a { dragAnchor = a; dragHead = nil; state.select(line: a, entry: entry) }
                guard b != a, b != dragHead, (b.newLine == nil) == (a.newLine == nil) else { return }
                dragHead = b
                state.select(line: a, entry: entry)
                state.select(line: b, entry: entry, extend: true)
            }
            .onEnded { _ in dragAnchor = nil; dragHead = nil; state.selecting = false }
    }

    /// "N lines hidden" with buttons to reveal more from either side of the gap, or all of it.
    private func gapRow(_ g: DiffGap, hidden: Int?) -> some View {
        let step = 10
        let hasMore = hidden.map { $0 > step } ?? true
        let dark = self.dark
        return HStack(spacing: 10) {
            Text(hidden.map { "\($0) lines hidden" } ?? "more lines below").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
            if !g.isFirst {
                IconButton("arrow.down", help: "Show \(step) more lines below the change above", size: .small) { Task { await state.reveal(entry, gap: g, top: step, dark: dark) } }
            }
            if !g.isLast {
                IconButton("arrow.up", help: "Show \(step) more lines above the change below", size: .small) { Task { await state.reveal(entry, gap: g, bottom: step, dark: dark) } }
            }
            if hasMore {
                Button { Task { await state.reveal(entry, gap: g, top: 1_000_000, dark: dark) } } label: { Text(hidden == nil ? "Show rest of file" : "Show all") }
            }
        }
        .buttonStyle(.dashyBorderless).font(Typo.ui(size: 11.5))
        .padding(.horizontal, 12).padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.subtle.opacity(0.4))
    }
}

// MARK: - Comments

extension View {
    /// Comment boxes: ↩ sends, ⇧↩ (and any other chord) falls through to the editor for a newline. ⌘↩ stays with the
    /// button's own shortcut. Not while an input method is composing, so ↩ can still confirm the candidate.
    func enterSends(_ send: @escaping () -> Void) -> some View {
        onKeyPress(.return, phases: .down) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            if let tv = NSApp.keyWindow?.firstResponder as? NSTextView, tv.hasMarkedText() { return .ignored }
            send()
            return .handled
        }
    }
}

struct CommentComposer: View {
    @Bindable var state: ReviewState
    var inset: CGFloat = 96
    @FocusState private var focused: Bool
    @Environment(AppModel.self) private var model
    @ViewState private var copied = false

    private func copyLines(_ lines: [String]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        copied = true
        Task { try? await Task.sleep(for: .seconds(1.2)); copied = false }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("You").font(Typo.ui(size: 12, weight: .semibold))
                if let s = state.selection {
                    Pill(text: s.doc != nil ? "selection" : s.start == s.end ? "line \(s.start)" : "lines \(s.start)–\(s.end)")
                }
                Text("draft").font(Typo.ui(size: 11.5)).foregroundStyle(.tertiary)
                Spacer(minLength: 4)
                if let s = state.selection, !s.quoted.isEmpty {
                    // A drag over the diff selects lines to comment on, so this is how to copy several of them.
                    Button { copyLines(s.quoted) } label: {
                        HStack(spacing: 4) {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            Text(s.quoted.count == 1 ? "Copy line" : "Copy \(s.quoted.count) lines")
                        }
                    }
                    .buttonStyle(.dashyBorderless).font(Typo.ui(size: 11.5))
                    .help("Copy the selected lines")
                }
            }
            TextEditor(text: $state.draftText)
                .font(Typo.ui(size: 12.5))
                .frame(height: 54)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor.opacity(0.35)))
                .focused($focused)
                .enterSends { state.addComment(sendNow: true) }
            HStack(spacing: 6) {
                Button { state.addComment(sendNow: true) } label: {
                    HStack(spacing: 4) { Text("Send now"); Kbd("↩") }
                }
                .buttonStyle(.dashyProminent)
                Button { state.addComment(sendNow: false) } label: {
                    HStack(spacing: 4) { Text("Add to review"); Kbd("⌘↩") }
                }
                .keyboardShortcut(.return, modifiers: .command)
                Button("Cancel") { state.selection = nil }
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(0.3)))
        .padding(.leading, inset).padding(.trailing, inset == 96 ? 18 : inset).padding(.vertical, 6)
        // The view appears while the diff still holds the first responder from the drag, and a TextEditor that isn't
        // in the window yet ignores focus: ask again once the layout has settled.
        .onAppear {
            DispatchQueue.main.async { focused = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { focused = true }
        }
    }
}

struct CommentThread: View {
    @Bindable var state: ReviewState
    let comment: ReviewComment
    var inset: CGFloat = 96
    @ViewState private var expanded = false
    @ViewState private var replying = false
    @ViewState private var replyText = ""
    @FocusState private var replyFocused: Bool
    @ViewState private var editing = false
    @ViewState private var editText = ""

    private func sendReply(now: Bool) {
        state.reply(comment, text: replyText, sendNow: now)
        replyText = ""
        replying = false
    }

    private func saveEdit() {
        let t = editText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { state.store.updateComment(comment.id) { $0.body = t } }
        editing = false
    }

    var body: some View {
        Group {
            if comment.state == .resolved && !expanded {
                Button { expanded = true } label: {
                    HStack(spacing: 6) {
                        Text("✓").foregroundStyle(Palette.work).fixedSize()
                        Text(comment.anchor.lineLabel).lineLimit(1).fixedSize()
                        Text("“\(comment.body)”").lineLimit(1).truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right").font(Typo.ui(size: 9)).foregroundStyle(.tertiary)
                    }
                    .help("Resolved: show the thread")
                    .font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Palette.subtle.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            } else {
                full
            }
        }
        .overlay {
            if state.flashComment == comment.id {
                RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.3), value: state.flashComment)
        .padding(.leading, inset).padding(.trailing, inset == 96 ? 18 : inset).padding(.vertical, 4)
        .id(comment.id)
        .onChange(of: state.flashComment) { _, f in if f == comment.id { expanded = true } }
        // A refresh waits while a reply or an edit is being written.
        .onChange(of: editing || replying) { _, open in
            if open { state.openEditors.insert(comment.id) } else { state.openEditors.remove(comment.id) }
        }
        .onDisappear { state.openEditors.remove(comment.id) }
    }

    private var full: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(comment.author ?? "You").font(Typo.ui(size: 12, weight: .medium))
                    .foregroundStyle(comment.author == nil ? Color.primary : Palette.done)
                Pill(text: (comment.anchor.change.map { "\($0.prefix(4)) · " } ?? "") + comment.anchor.lineLabel)
                statusPill
                Spacer()
                if comment.state == .draft && !editing {
                    IconButton("square.and.pencil", help: "Edit comment") { editText = comment.body; editing = true }
                }
                if comment.state == .draft && comment.sentAt == nil && comment.replies.isEmpty {
                    IconButton("trash", help: "Delete comment") { state.store.deleteComment(comment.id) }
                }
                // A thread that was sent keeps its history: only the reply you haven't sent goes.
                if comment.state == .draft && comment.sentAt != nil {
                    IconButton("arrow.uturn.backward", help: "Discard your unsent reply") { state.discardDraft(comment) }
                }
            }
            if editing {
                TextEditor(text: $editText)
                    .font(Typo.ui(size: 12.5))
                    .frame(height: 54)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor.opacity(0.35)))
                    .enterSends { saveEdit() }
                HStack(spacing: 6) {
                    Button { saveEdit() } label: { HStack(spacing: 4) { Text("Save"); Kbd("↩") } }
                        .buttonStyle(.dashyProminent)
                        .keyboardShortcut(.return, modifiers: .command)
                    Button("Cancel") { editing = false }
                }
                .controlSize(.small)
            } else {
                MarkdownText(text: comment.body)
            }
            ForEach(comment.replies) { r in
                // The agent's own answers (from the reply tool) stand out from your follow-ups.
                let theirs = r.author != "You"
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.author).font(Typo.ui(size: 11, weight: .medium)).foregroundStyle(theirs ? Palette.done : .secondary)
                    MarkdownText(text: r.text).foregroundStyle(theirs ? .primary : .secondary)
                }
            }
            if comment.repliesByTool != true, let reply = agentReply {
                Text("Claude: \(reply)").font(Typo.ui(size: 12)).foregroundStyle(.secondary).lineLimit(3)
            }
            if replying {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $replyText)
                        .font(Typo.ui(size: 12.5))
                        .scrollContentBackground(.hidden)
                        .padding(4)
                        .focused($replyFocused)
                        .enterSends { sendReply(now: true) }
                    if replyText.isEmpty {
                        Text("Reply…").font(Typo.ui(size: 12.5)).foregroundStyle(.tertiary).padding(.horizontal, 9).padding(.vertical, 4)
                            .allowsHitTesting(false)
                    }
                }
                .frame(height: 54)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor.opacity(0.35)))
                .onAppear { DispatchQueue.main.async { replyFocused = true } }
                HStack(spacing: 6) {
                    Button { sendReply(now: true) } label: { HStack(spacing: 4) { Text("Send now"); Kbd("↩") } }
                        .buttonStyle(.dashyProminent)
                    Button { sendReply(now: false) } label: { HStack(spacing: 4) { Text("Add to review"); Kbd("⌘↩") } }
                        .keyboardShortcut(.return, modifiers: .command)
                    Button("Cancel") { replyText = ""; replying = false }
                        .keyboardShortcut(.cancelAction)
                }
                .controlSize(.small)
            }
            if comment.state != .draft {
                HStack(spacing: 6) {
                    if comment.state == .resolved {
                        Button("Reopen") { state.resolve(comment, false) }
                        Button("Collapse") { expanded = false }
                    } else {
                        Button { state.resolve(comment, true) } label: { Text("✓ Resolve") }
                    }
                    Button("Reply") { replying.toggle() }
                }
                .controlSize(.small)
            }
        }
        .padding(10)
        .background(background, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(border))
    }

    @ViewBuilder private var statusPill: some View {
        switch comment.state {
        case .draft: Text("draft · pending").font(Typo.ui(size: 11.5)).foregroundStyle(.tertiary)
        case .resolved: Pill(text: "resolved").foregroundStyle(Palette.work)
        case .sent:
            switch comment.hint {
            case .linesChanged: Pill(text: "sent · lines changed\(comment.sentTurn.map { " in turn \($0)" } ?? "")", style: .done)
            case .outdated: Pill(text: "sent · outdated", style: .need)
            case .none:
                if let cid = comment.anchor.commitId, let change = comment.anchor.change,
                   let current = state.commit(change: change, repoRoot: comment.anchor.repoRoot), current.commitId != cid
                {
                    Pill(text: "sent · commit rewritten", style: .done)
                } else {
                    Pill(text: "sent", style: .done)
                }
            }
        }
    }

    /// The agent's last message of the turn the comment was sent in.
    private var agentReply: String? {
        guard comment.state != .draft, let turn = comment.sentTurn else { return nil }
        let msgs = state.agent.entries.filter { $0.turn == turn && $0.kind == .agent }
        guard let last = msgs.last?.text.trimmingCharacters(in: .whitespacesAndNewlines), !last.isEmpty else { return nil }
        return last.split(separator: "\n").prefix(2).joined(separator: " ")
    }

    private var background: Color {
        switch comment.state {
        case .draft: return Color.accentColor.opacity(0.05)
        case .sent: return Palette.done.opacity(0.04)
        case .resolved: return Palette.subtle.opacity(0.4)
        }
    }

    private var border: Color {
        switch comment.state {
        case .draft: return Color.accentColor.opacity(0.3)
        case .sent: return Palette.done.opacity(0.25)
        case .resolved: return Palette.line
        }
    }
}

// MARK: - Send

struct ReviewBar: View {
    @Bindable var state: ReviewState
    @Environment(AppModel.self) private var model
    @ViewState private var confirmDiscard = false

    /// What Discard is about to drop: new comments are deleted, threads that were sent only lose the unsent reply.
    private var discardTitle: String {
        let drafts = state.drafts
        let replies = drafts.filter { $0.sentAt != nil }.count, new = drafts.count - replies
        func n(_ count: Int, _ word: String, _ plural: String) -> String { "\(count) \(count == 1 ? word : plural)" }
        var parts: [String] = []
        if new > 0 { parts.append(n(new, "unsent comment", "unsent comments")) }
        if replies > 0 { parts.append(n(replies, "unsent reply", "unsent replies") + " (the threads stay)") }
        return "Discard " + parts.joined(separator: " and ") + "?"
    }

    var body: some View {
        HStack(spacing: 10) {
            if !state.drafts.isEmpty {
                Pill(text: "\(state.drafts.count) pending", style: .accent).fixedSize()
            }
            Spacer(minLength: 8)
            // The hint gives way first, so the buttons never truncate.
            ViewThatFits(in: .horizontal) {
                Text("click or drag over lines to comment · \(K.pair(K.nextHunk, K.previousHunk)) hunk, \(K.pair(K.lineDown, K.lineUp)) line, \(K.label(K.range)) range, \(K.label(K.comment)) comment, \(K.pair(K.nextThread, K.previousThread)) thread, \(K.label(K.fold)) fold")
                Text("drag lines or \(K.label(K.comment)) to comment · \(K.pair(K.nextHunk, K.previousHunk)) hunk · \(K.pair(K.nextThread, K.previousThread)) thread")
                Text("drag lines to comment")
                Color.clear.frame(width: 0, height: 0)
            }
            .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            Button { state.stepper.toggle() } label: { HStack(spacing: 5) { Text(state.stepper ? "Exit stepper" : "Stepper"); Kbd("f") } }
                .help("Review one file at a time")
            Button { state.previousCommit() } label: { HStack(spacing: 5) { Text("Previous"); Kbd("[") } }
            Button { state.nextCommit() } label: { HStack(spacing: 5) { Text("Next unreviewed"); Kbd(K.label(K.nextUnreviewedCommit)) } }
            Button("Discard") { confirmDiscard = true }
                .disabled(state.drafts.isEmpty)
                .help("Drop everything that hasn't been sent")
                .confirmationDialog(discardTitle, isPresented: $confirmDiscard, titleVisibility: .visible) {
                    Button("Discard", role: .destructive) { state.discardDrafts() }
                }
            Button { state.sendDrafts() } label: {
                HStack(spacing: 5) { Text("Send review"); Kbd("⇧⌘↩") }
            }
            .help("Send the pending comments to the agent")
            .buttonStyle(.dashyProminent)
            .keyboardShortcut(.return, modifiers: [.command, .shift])
            .disabled(state.drafts.isEmpty)
        }
        .padding(.horizontal, 18).padding(.vertical, 9)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
        .overlay(alignment: .top) { Divider() }
    }
}

