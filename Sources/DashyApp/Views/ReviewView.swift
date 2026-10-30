import DashyCore
import SwiftUI

struct ReviewView: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model
    @ViewState private var state: ReviewState?

    var body: some View {
        @Bindable var model = model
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
        }
        .ignoresSafeArea(.container, edges: .top)
        .task {
            guard state == nil else { return }
            let cwd = agent.record.cwd
            state = ReviewState(agent: agent, store: model.store, primaryRoot: VCSDetector.root(of: cwd)?.root ?? cwd)
        }
    }
}

/// The header of every full-window view, like Overview's: our traffic lights, back, an optional centre
/// (Review's tabs), then status on the right.
struct ExpandedTopBar<Center: View>: View {
    @Environment(AppModel.self) private var model
    @ViewBuilder var center: Center

    var body: some View {
        let needs = model.store.needsYouCount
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
                Button { model.showNewAgent = true } label: { Image(systemName: "plus").font(Typo.ui(size: 12, weight: .semibold)) }
                    .buttonStyle(.dashyBorderless)
                    .help("New agent (⌘N)")
            }
        }
        .padding(.leading, 19).padding(.trailing, 14)
        .frame(height: 40 * max(1, FontSettings.shared.scale))
        .background(WindowDragRegion())
    }
}

private enum ScopeMode: Hashable { case commit, range, all }

struct ReviewContent: View {
    @Bindable var state: ReviewState
    @Environment(AppModel.self) private var model
    @ViewState private var sending = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.reviewTab == .files {
                HStack(spacing: 0) {
                    RepoFileList(state: state).frame(width: 300)
                    Divider()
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
                    FileTree(state: state).frame(width: state.treeWidth)
                    ColumnResizeHandle(width: $state.treeWidth, range: 180...520)
                    VStack(spacing: 0) {
                        banners
                        EntryList(state: state)
                    }
                }
            }
            if model.reviewTab == .review { ReviewBar(state: state, sending: $sending) }
        }
        .task { await state.reload() }
        .task(id: model.reviewTab) { if model.reviewTab == .files { await state.loadFiles() } }
        .onChange(of: state.agent.inFlightPrompts) { _, n in if n == 0 { Task { await state.reload() } } }
        .onChange(of: state.notice) { _, n in
            guard n != nil else { return }
            Task { try? await Task.sleep(for: .seconds(3)); state.notice = nil }
        }
        .onAppear { registerKeys() }
        .onChange(of: model.reviewTab) { _, _ in registerKeys() }
        .onDisappear { for c in Self.keys { KeyRouter.shared.clearLetter(c, owner: state.agent.id) } }
        .sheet(isPresented: $sending) { SendReviewSheet(state: state, close: { sending = false }, done: { model.reviewOpen = false }) }
    }

    private var banners: some View {
        VStack(spacing: 0) {
            if let e = state.error {
                Banner(text: e, icon: "exclamationmark.triangle")
            }
            if let n = state.notice {
                Banner(text: n, icon: "info.circle")
            }
        }
    }

    private var mode: Binding<ScopeMode> {
        Binding(get: { state.scope == .all ? .all : (state.scopeIsRange ? .range : .commit) },
                set: { m in
                    switch m {
                    case .all: state.selectAll()
                    case .commit: state.setMode(range: false)
                    case .range: state.setMode(range: true)
                    }
                })
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(state.agent.title).font(Typo.ui(size: 14, weight: .semibold)).lineLimit(1)
            Text("›").foregroundStyle(.tertiary)
            Text(model.reviewTab == .files ? "Files" : "Review").foregroundStyle(.secondary)
            if state.loading { ProgressView().controlSize(.small) }
            Spacer()
            if model.reviewTab == .review {
                SegmentedPicker(selection: mode, options: [(.commit, "Commit"), (.range, "Range"), (.all, "All")])
                Spacer()
                let p = state.progress
                Pill(text: "\(p.commitsDone) of \(p.commits) commits").fixedSize()
                if p.files > 0 { Pill(text: "\(p.filesDone) of \(p.files) files").fixedSize() }
                Button { state.stepper.toggle() } label: { HStack(spacing: 5) { Text(state.stepper ? "Exit stepper" : "Stepper"); Kbd("f") } }
                    .buttonStyle(.dashyBorderless)
                    .help("Review one file at a time")
            }
            Button { Task { await state.reload(); if model.reviewTab == .files { await state.loadFiles() } } } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.dashyBorderless).help("Reload")
            Button { model.openInTerminalApp(state.agent) } label: { Image(systemName: "terminal") }.buttonStyle(.dashyBorderless)
            Button { model.showShortcuts = true } label: { Image(systemName: "keyboard") }
                .buttonStyle(.dashyBorderless).help("Keyboard shortcuts (⌘/)")
            Button { model.reviewOpen = false } label: { HStack(spacing: 5) { Text("Back to chat"); Kbd("⌘D") } }
        }
        .padding(.horizontal, 18).padding(.vertical, 9)
    }

    // m marks the file reviewed and moves on; c marks the commit; r toggles the file's tick; n/[ move between commits; j/k between files.
    private static let keys: [Character] = ["m", "c", "r", "n", "[", "]", "j", "k", "f", "a"]

    private func registerKeys() {
        let s = state
        for c in Self.keys { KeyRouter.shared.clearLetter(c, owner: s.agent.id) }
        guard model.reviewTab == .review else { return }
        let r = KeyRouter.shared, id = s.agent.id
        r.setLetter("m", owner: id) { s.markAndStep() }
        r.setLetter("c", owner: id) { s.markScopeAndAdvance() }
        r.setLetter("r", owner: id) { s.toggleCurrentFile() }
        r.setLetter("n", owner: id) { s.nextCommit() }
        r.setLetter("]", owner: id) { s.nextCommit(pendingOnly: false) }
        r.setLetter("[", owner: id) { s.previousCommit() }
        r.setLetter("j", owner: id) { s.moveFile(1) }
        r.setLetter("k", owner: id) { s.moveFile(-1) }
        r.setLetter("f", owner: id) { s.stepper.toggle() }
        r.setLetter("a", owner: id) { s.jumpToChanged() }
    }
}

/// A 1pt divider with a wider drag target; dragging right grows the column on its left.
struct ColumnResizeHandle: View {
    @Binding var width: CGFloat
    let range: ClosedRange<CGFloat>
    @ViewState private var start: CGFloat?

    var body: some View {
        Rectangle()
            .fill(Palette.line)
            .frame(width: 1)
            .overlay {
                Color.clear.frame(width: 9).contentShape(Rectangle())
                    .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                    // Global: the handle moves with the width, so a local translation feeds back and jitters.
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { g in
                        let s = start ?? width
                        start = s
                        width = min(range.upperBound, max(range.lowerBound, s + g.translation.width))
                    }.onEnded { _ in start = nil })
            }
    }
}

private struct Banner: View {
    let text: String
    let icon: String
    var body: some View {
        Label(text, systemImage: icon).font(Typo.ui(size: 12)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(10).background(Palette.subtle.opacity(0.4))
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

/// A repo's header in the rail or the tree: a chevron to fold it, its name, and how far along it is.
struct RepoGroupHeader: View {
    @Bindable var state: ReviewState
    let repo: RepoReview
    let folded: Bool
    let done: Int
    let total: Int
    /// Something in the group was amended since it was reviewed; shown while folded so it can't hide.
    let amended: Bool
    var compact = false
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.down").font(Typo.ui(size: 8, weight: .bold)).foregroundStyle(.tertiary)
                .rotationEffect(.degrees(folded ? -90 : 0)).frame(width: 10)
            RepoTag(state: state, repo: repo, prominent: true)
            Spacer(minLength: 0)
            if !compact {
                if folded && amended { Pill(text: "amended", style: .need).fixedSize() }
                if repo.isPartial && total == 0 {
                    Text("no VCS").font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary)
                } else if total > 0 && done == total {
                    Text("✓ done").font(Typo.ui(size: 10.5)).foregroundStyle(.secondary)
                } else {
                    Text("\(done)/\(total)").font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary)
                }
                MiniBar(value: total == 0 ? 0 : Double(done) / Double(total))
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .contentShape(Rectangle())
        .onTapGesture { toggle() }
        .help(folded ? "Unfold \(repo.name)" : "Fold \(repo.name)")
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
            Image(systemName: "magnifyingglass").foregroundStyle(.tertiary)
            TextField(placeholder, text: $text).textFieldStyle(.plain)
                .onKeyPress(.escape) {
                    if text.isEmpty { return .ignored }
                    text = ""
                    return .handled
                }
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.dashyBorderless).foregroundStyle(.tertiary)
            }
        }
        .font(Typo.ui(size: 12))
        .padding(.horizontal, 10).padding(.vertical, 5)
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
                if !state.railCollapsed { SectionHeader("Commits").help("Newest first") }
                Spacer(minLength: 0)
                if !state.railCollapsed && state.repos.count > 1 {
                    let ids = state.repos.map(\.root)
                    Button(state.railFolds.allFolded(ids) ? "Expand all" : "Fold all") { state.railFolds.toggleAll(ids) }
                        .buttonStyle(.dashyBorderless).font(Typo.ui(size: 11))
                }
                Button { state.railCollapsed.toggle() } label: { Image(systemName: state.railCollapsed ? "chevron.right.2" : "chevron.left.2") }
                    .buttonStyle(.dashyBorderless).help(state.railCollapsed ? "Expand" : "Collapse")
            }
            .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 4)
            if !state.railCollapsed { ReviewFilterField(placeholder: "Filter commits", text: $state.commitFilter) }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(state.repos) { r in
                        let shown = r.commits.reversed().filter { state.commitFilter.isEmpty || state.matchesCommit($0) }
                        // While filtering, repos with no matching commit drop out.
                        if state.commitFilter.isEmpty || !shown.isEmpty {
                        let folded = state.railFolds.contains(r.root)
                        let done = r.commits.filter { state.commitState(r, $0) == .reviewed }.count
                        RepoGroupHeader(state: state, repo: r, folded: folded, done: done, total: r.commits.count,
                                        amended: r.commits.contains { state.commitState(r, $0) == .changed },
                                        compact: state.railCollapsed) { state.railFolds.toggle(r.root) }
                            .padding(.top, 6)
                            .contextMenu {
                                Button("Remove from review") { state.removeDirectory(r) }
                            }
                        if !folded {
                            if let e = r.error, !state.railCollapsed {
                                Text(e).font(Typo.ui(size: 11)).foregroundStyle(.secondary).lineLimit(3).padding(.horizontal, 12)
                            }
                            ForEach(shown) { c in RailCommitRow(state: state, repo: r, commit: c) }
                            if r.commits.isEmpty, r.error == nil, !state.loading, !state.railCollapsed {
                                Text("No commits yet").font(Typo.ui(size: 11.5)).foregroundStyle(.tertiary).padding(.horizontal, 14)
                            }
                        }
                        }
                    }
                    if !state.commitFilter.isEmpty, !state.railCollapsed,
                       !state.repos.contains(where: { $0.commits.contains { state.matchesCommit($0) } }) {
                        Text("No matching commits").font(Typo.ui(size: 11.5)).foregroundStyle(.tertiary).padding(.horizontal, 14).padding(.top, 8)
                    }
                }
                .padding(.horizontal, 6)
            }
            if !state.railCollapsed { AddDirectoryButton(state: state).padding(10) }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }
}

struct AddDirectoryButton: View {
    @Bindable var state: ReviewState
    @ViewState private var open = false

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 5) {
                Image(systemName: "plus")
                Text("Add directory")
            }
            .font(Typo.ui(size: 12))
        }
        .buttonStyle(.dashyBorderless)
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

struct RailCommitRow: View {
    @Bindable var state: ReviewState
    let repo: RepoReview
    let commit: Commit

    var body: some View {
        let mark = state.commitState(repo, commit)
        let selected = state.isSelected(repo, commit)
        // In "All", the commits that change the file being viewed are tinted, so you can see where it came from.
        let touchesFile = state.scope == .all && (state.currentTreeFile?.entries.contains { $0.repo.root == repo.root && $0.commit.id == commit.id } ?? false)
        let names = branchNames
        HStack(spacing: 7) {
            Button { state.toggleCommit(repo, commit) } label: { MarkBox(state: mark) }.buttonStyle(.plain)
                .help(commit.isWorkingCopy ? "Mark the working copy's files reviewed" : "Mark this commit reviewed")
            if !state.railCollapsed {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Typo.ui(size: 12.5, weight: selected ? .semibold : .regular)).lineLimit(1)
                        .foregroundStyle(mark == .reviewed && !selected ? .secondary : .primary)
                    if !names.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(names.prefix(2), id: \.self) { BranchPill(name: $0) }
                            if names.count > 2 { Text("+\(names.count - 2)").font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary) }
                        }
                    }
                    HStack(spacing: 6) {
                        if let n = state.fileCounts(repo, commit) { Text("\(n.done)/\(n.total) files") }
                        if let t = state.turn(for: commit) { Text("turn \(t)") }
                    }
                    .font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary)
                }
                Spacer(minLength: 4)
                if mark == .changed { Pill(text: "amended", style: .need).fixedSize() }
                let open = state.comments.filter { $0.anchor.change == commit.id && ($0.anchor.repoRoot ?? state.primaryRoot) == repo.root && $0.isOpen }.count
                if open > 0 { Pill(text: "\(open)", style: .accent).fixedSize() }
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(selected ? Color.accentColor.opacity(0.16) : touchesFile ? Color.accentColor.opacity(0.07) : .clear,
                    in: RoundedRectangle(cornerRadius: 7))
        .overlay(alignment: .leading) {
            if selected { RoundedRectangle(cornerRadius: 1.5).fill(Color.accentColor).frame(width: 3).padding(.vertical, 3) }
        }
        .contentShape(Rectangle())
        .onTapGesture { state.selectCommit(repo, commit, extend: NSEvent.modifierFlags.contains(.shift)) }
        .help(title)
        .contextMenu {
            Button(mark == .reviewed ? "Mark Unreviewed" : "Mark Reviewed") { state.toggleCommit(repo, commit) }
            Button("Copy Change ID") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(commit.id, forType: .string)
            }
        }
    }

    private var title: String {
        if commit.isWorkingCopy { return commit.subject.isEmpty ? "Working copy" : "Working copy: \(commit.subject)" }
        return commit.subject.isEmpty ? "(no description)" : commit.subject
    }

    /// Bookmarks (jj) or branches (git) on the commit, once each.
    private var branchNames: [String] {
        var seen = Set<String>()
        return commit.bookmarks.filter { seen.insert($0).inserted }
    }
}

// MARK: - File tree for the scope

struct FileTree: View {
    @Bindable var state: ReviewState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScopeHeader(state: state)
            Divider()
            ReviewFilterField(placeholder: "Filter files", text: $state.treeFilter).padding(.top, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    if state.tree.count > 1 {
                        let ids = state.tree.map(\.repo.root)
                        HStack {
                            Spacer()
                            Button(state.treeFolds.allFolded(ids) ? "Expand all" : "Fold all") { state.treeFolds.toggleAll(ids) }
                                .buttonStyle(.dashyBorderless).font(Typo.ui(size: 11))
                        }
                        .padding(.horizontal, 6).padding(.top, 4)
                    }
                    ForEach(state.tree, id: \.repo.root) { group in
                        let done = group.files.filter { state.status(of: $0.entries) == .reviewed }.count
                        let folded = state.treeFolds.contains(group.repo.root)
                        RepoGroupHeader(state: state, repo: group.repo, folded: folded, done: done, total: group.files.count,
                                        amended: group.files.contains { state.status(of: $0.entries) == .changed }) {
                            state.treeFolds.toggle(group.repo.root)
                        }
                        .padding(.top, 4)
                        if !folded { ForEach(group.files) { f in TreeFileRow(state: state, file: f) } }
                    }
                    if state.tree.isEmpty {
                        Text(state.loading ? "Loading…" : state.treeFilter.isEmpty ? "No files in this scope" : "No matching files").font(Typo.ui(size: 12)).foregroundStyle(.tertiary).padding(12)
                    }
                }
                .padding(.horizontal, 6)
            }
            if case .commits = state.scope, !state.selectedCommits.isEmpty {
                let reviewed = state.selectedCommits.allSatisfy { state.commitState($0.0, $0.1) == .reviewed }
                Button { reviewed ? state.toggleCommit(state.selectedCommits[0].0, state.selectedCommits[0].1) : state.markScopeAndAdvance() } label: {
                    HStack(spacing: 6) {
                        Text(reviewed ? "✓ Reviewed" : "Mark \(state.scopeIsRange ? "range" : "commit") reviewed")
                        Kbd("c")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(reviewed ? .dashy : .dashyProminent)
                .padding(10)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))
    }
}

/// Top of the file browser: what is being reviewed. For one commit that's its message, its bookmarks and
/// buttons to copy its ids.
struct ScopeHeader: View {
    @Bindable var state: ReviewState
    @ViewState private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if state.scopeIsSingleCommit, let (repo, c) = state.selectedCommits.first {
                Text(c.isWorkingCopy && c.subject.isEmpty ? "Working copy" : (c.subject.isEmpty ? "(no description)" : c.subject))
                    .font(Typo.ui(size: 14, weight: .semibold)).lineLimit(3).textSelection(.enabled)
                let names = unique(c.bookmarks)
                if !names.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(names, id: \.self) { BranchPill(name: $0) }
                    }
                }
                if !c.body.isEmpty {
                    Text(c.body).font(Typo.ui(size: 12)).foregroundStyle(.secondary).lineLimit(10).textSelection(.enabled)
                }
                if repo.vcs != nil, c.id != "WORKTREE" {
                    HStack(spacing: 4) {
                        // A git commit has one id; a jj commit has a change id (stable across amends) and a commit id.
                        if repo.vcs?.kind == .jj { copyButton("Copy change ID", value: c.id) }
                        copyButton("Copy commit ID", value: c.commitId)
                    }
                }
            } else if state.scopeIsRange {
                Text("\(state.selectedCommits.count) commits").font(Typo.ui(size: 14, weight: .semibold))
                Text(state.selectedCommits.reversed().map { $0.1.subject }.filter { !$0.isEmpty }.joined(separator: "\n"))
                    .font(Typo.ui(size: 12)).foregroundStyle(.secondary).lineLimit(6)
            } else {
                Text("All changes").font(Typo.ui(size: 14, weight: .semibold))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 10)
    }

    private func unique(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }

    private func copyButton(_ title: String, value: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            copied = title
            Task { try? await Task.sleep(for: .seconds(1.2)); if copied == title { copied = nil } }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: copied == title ? "checkmark" : "doc.on.doc")
                Text(copied == title ? "Copied" : title)
            }
            .font(Typo.ui(size: 11.5))
        }
        .buttonStyle(.dashyBorderless)
        .help("\(value)")
    }
}

struct TreeFileRow: View {
    @Bindable var state: ReviewState
    let file: TreeFile

    var body: some View {
        let mark = state.status(of: file.entries)
        let selected = state.currentFile == file.ref
        let generated = file.entries.first?.repo.generated.contains(file.ref.path) ?? false
        let open = state.openComments(file.ref.repo, path: file.ref.path)
        let name = (file.ref.path as NSString).lastPathComponent, dir = (file.ref.path as NSString).deletingLastPathComponent
        HStack(spacing: 7) {
            Button { state.toggleFile(file) } label: { MarkBox(state: mark) }.buttonStyle(.plain)
            HStack(spacing: 5) {
                Text(name).font(Typo.ui(size: 12, weight: selected ? .semibold : .regular, design: .monospaced)).lineLimit(1)
                    .foregroundStyle(mark == .reviewed && !selected ? .secondary : .primary)
                    .layoutPriority(1)
                if !dir.isEmpty {
                    Text(dir).font(Typo.ui(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head)
                }
            }
            .help(file.ref.path)
            Spacer(minLength: 4)
            if generated { Pill(text: "gen").fixedSize().help("Generated file") }
            if open > 0 { Text("\(open)").font(Typo.ui(size: 11, weight: .semibold)).foregroundStyle(Color.accentColor) }
            if mark == .changed { Pill(text: "changed", style: .need).fixedSize() }
            else if file.entries.count > 1 { Text("\(file.entries.count)×").font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary) }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .opacity(generated && !selected ? 0.6 : 1)
        .background(selected ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .overlay(alignment: .leading) {
            if selected { RoundedRectangle(cornerRadius: 1.5).fill(Color.accentColor).frame(width: 3).padding(.vertical, 3) }
        }
        .contentShape(Rectangle())
        .onTapGesture { state.currentFile = file.ref; state.selection = nil }
    }
}

// MARK: - Diff

/// The selected file, once per commit in scope that touches it.
struct EntryList: View {
    @Bindable var state: ReviewState

    var body: some View {
        if let file = state.currentTreeFile {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if file.entries.contains(where: { $0.repo.isPartial }) {
                        Banner(text: "No jj or git repository here, so this diff is rebuilt from the agent's tool calls. Edits made through Bash are missing.",
                               icon: "info.circle")
                    }
                    if file.entries.count > 1 {
                        Text("\(file.entries.count) commits change this file. Each is shown and reviewed on its own.")
                            .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).padding(.horizontal, 18)
                    }
                    ForEach(file.entries) { e in EntryDiff(state: state, entry: e) }
                }
                .padding(.bottom, 24)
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
                Text("r reviewed, next unreviewed · j/k file · m mark commit · f back to tree")
                    .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 18).padding(.vertical, 8)
            Divider()
            EntryList(state: state)
        }
    }
}

struct EntryDiff: View {
    @Bindable var state: ReviewState
    let entry: ReviewEntry
    @Environment(AppModel.self) private var model

    private var showingSince: Bool { state.sinceReview.contains(entry.id) }
    private var file: FileDiff { showingSince ? (state.interdiffs[entry.id] ?? entry.file) : entry.file }
    private var folded: Bool { entry.repo.generated.contains(entry.file.path) && !state.shownGenerated.contains(entry.id) }

    var body: some View {
        let mark = state.status(of: [entry])
        let byLine = commentsByLine
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button { state.toggleEntry(entry) } label: { MarkBox(state: mark) }.buttonStyle(.plain)
                Text(entry.file.path).font(Typo.ui(size: 13, weight: .semibold, design: .monospaced)).lineLimit(1).truncationMode(.head)
                if file.added > 0 { Text("+\(file.added)").foregroundStyle(Palette.added).font(Typo.ui(size: 12, design: .monospaced)) }
                if file.removed > 0 { Text("−\(file.removed)").foregroundStyle(Palette.removed).font(Typo.ui(size: 12, design: .monospaced)) }
                RepoTag(state: state, repo: entry.repo)
                Pill(text: entry.commit.isWorkingCopy ? "working copy" : (entry.commit.subject.isEmpty ? "(no description)" : entry.commit.subject), style: .mono)
                    .lineLimit(1)
                if mark == .changed { Pill(text: "amended since reviewed", style: .need).fixedSize() }
                Spacer()
                if state.canShowSinceReview(entry) {
                    Button(showingSince ? "Full diff" : "Only what changed") { state.toggleSinceReview(entry) }
                        .buttonStyle(.dashyBorderless).font(Typo.ui(size: 12))
                }
                Button("Open in editor") { model.openInEditor((entry.repo.root as NSString).appendingPathComponent(entry.file.path)) }
                    .buttonStyle(.dashyBorderless).font(Typo.ui(size: 12))
            }
            .padding(.horizontal, 18).padding(.vertical, 8)
            .background(Palette.subtle.opacity(0.5))
            Divider()
            if file.isBinary { Text("Binary file").foregroundStyle(.secondary).padding() }
            if folded {
                HStack(spacing: 8) {
                    Text("Generated file, \(file.added + file.removed) lines changed").foregroundStyle(.secondary)
                    Button("Show diff") { state.shownGenerated.insert(entry.id) }.buttonStyle(.dashyBorderless)
                }
                .font(Typo.ui(size: 12)).padding(.horizontal, 18).padding(.vertical, 10)
            }
            ForEach(folded ? [] : rows, id: \.id) { row in
                switch row.kind {
                case .hunk(let title):
                    Text(title).font(Typo.ui(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.vertical, 4)
                        .background(Palette.hunkBackground)
                case .line(let l):
                    VStack(alignment: .leading, spacing: 0) {
                        lineRow(l)
                        threads(after: l, comments: byLine[key(l)] ?? [])
                    }
                }
            }
            let orphans = orphanComments(byLine)
            if !orphans.isEmpty {
                Text("Comments on lines not in this diff").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                    .padding(.horizontal, 18).padding(.top, 14)
                ForEach(orphans) { c in CommentThread(state: state, comment: c) }
            }
        }
    }

    private func lineNo(_ l: DiffLine) -> Int? { l.newLine ?? l.oldLine }

    private func isSelected(_ l: DiffLine) -> Bool {
        guard let s = state.selection, s.repoRoot == entry.repo.root, s.path == entry.file.path, s.change == entry.commentChange,
              let n = lineNo(l) else { return false }
        return (l.newLine == nil) == s.oldSide && n >= s.start && n <= s.end
    }

    private func lineRow(_ l: DiffLine) -> some View {
        let selected = isSelected(l)
        return DiffLineRow(line: l)
            .overlay(alignment: .leading) { if selected { Rectangle().fill(Color.accentColor).frame(width: 3) } }
            .background(selected ? Color.accentColor.opacity(0.08) : .clear)
            .contentShape(Rectangle())
            .onTapGesture { state.select(line: l, entry: entry, extend: NSEvent.modifierFlags.contains(.shift)) }
    }

    struct Row {
        enum Kind { case hunk(String), line(DiffLine) }
        var id: Int
        var kind: Kind
    }

    private var rows: [Row] {
        var out: [Row] = []
        out.reserveCapacity(file.hunks.reduce(0) { $0 + $1.lines.count + 1 })
        for h in file.hunks {
            out.append(Row(id: out.count, kind: .hunk(h.title)))
            for l in h.lines { out.append(Row(id: out.count, kind: .line(l))) }
        }
        return out
    }

    private func key(_ l: DiffLine) -> String { "\(lineNo(l) ?? -1)-\(l.newLine == nil)" }

    private var commentsByLine: [String: [ReviewComment]] {
        Dictionary(grouping: state.comments(repo: entry.repo.root, path: entry.file.path, change: entry.commentChange)) {
            "\($0.anchor.endLine)-\($0.anchor.onOldSide)"
        }
    }

    @ViewBuilder private func threads(after l: DiffLine, comments: [ReviewComment]) -> some View {
        ForEach(comments) { c in CommentThread(state: state, comment: c) }
        if let s = state.selection, s.repoRoot == entry.repo.root, s.path == entry.file.path, s.change == entry.commentChange,
           s.end == (lineNo(l) ?? -1), s.oldSide == (l.newLine == nil)
        {
            CommentComposer(state: state)
        }
    }

    private func orphanComments(_ byLine: [String: [ReviewComment]]) -> [ReviewComment] {
        var present = Set<String>()
        for h in entry.file.hunks { for l in h.lines { present.insert(key(l)) } }
        // Only the commit's own diff lists them, so a "since review" view doesn't repeat them.
        guard !showingSince else { return [] }
        return byLine.filter { !present.contains($0.key) }.flatMap(\.value).sorted { $0.createdAt < $1.createdAt }
    }
}

// MARK: - Comments

struct CommentComposer: View {
    @Bindable var state: ReviewState
    var inset: CGFloat = 96
    @FocusState private var focused: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("You").font(Typo.ui(size: 12, weight: .semibold))
                if let s = state.selection {
                    Pill(text: s.start == s.end ? "line \(s.start)" : "lines \(s.start)–\(s.end)")
                }
                Text("draft").font(Typo.ui(size: 11.5)).foregroundStyle(.tertiary)
            }
            TextEditor(text: $state.draftText)
                .font(Typo.ui(size: 12.5))
                .frame(height: 54)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor.opacity(0.35)))
                .focused($focused)
            HStack(spacing: 6) {
                Button { state.addComment(sendNow: false) } label: {
                    HStack(spacing: 4) { Text("Add to review"); Kbd("⌘↩") }
                }
                .buttonStyle(.dashyProminent)
                .keyboardShortcut(.return, modifiers: .command)
                Button("Send now") { state.addComment(sendNow: true) }
                Button("Cancel") { state.selection = nil }
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(0.3)))
        .padding(.leading, inset).padding(.trailing, inset == 96 ? 18 : inset).padding(.vertical, 6)
        .onAppear { focused = true }
    }
}

struct CommentThread: View {
    @Bindable var state: ReviewState
    let comment: ReviewComment
    var inset: CGFloat = 96
    @ViewState private var expanded = false
    @ViewState private var replying = false
    @ViewState private var replyText = ""

    var body: some View {
        Group {
            if comment.state == .resolved && !expanded {
                Button { expanded = true } label: {
                    HStack(spacing: 6) {
                        Text("✓ Resolved").foregroundStyle(Palette.work)
                        Text("· \(comment.anchor.lineLabel) ·")
                        Text("“\(comment.body)”").lineLimit(1)
                        Text("— show").foregroundStyle(.tertiary)
                        Spacer()
                    }
                    .font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Palette.subtle.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            } else {
                full
            }
        }
        .padding(.leading, inset).padding(.trailing, inset == 96 ? 18 : inset).padding(.vertical, 4)
    }

    private var full: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(comment.author ?? "You").font(Typo.ui(size: 12, weight: .semibold))
                    .foregroundStyle(comment.author == nil ? Color.primary : Palette.done)
                Pill(text: (comment.anchor.change.map { "\($0.prefix(4)) · " } ?? "") + comment.anchor.lineLabel)
                statusPill
                Spacer()
                if comment.state == .draft && comment.replies.isEmpty {
                    Button { state.store.deleteComment(comment.id) } label: { Image(systemName: "trash") }.buttonStyle(.dashyBorderless)
                }
            }
            Text(comment.body).font(Typo.ui(size: 12.5)).textSelection(.enabled)
            ForEach(comment.replies) { r in
                // The agent's own answers (from the reply tool) stand out from your follow-ups.
                let theirs = r.author != "You"
                VStack(alignment: .leading, spacing: 2) {
                    if theirs { Text(r.author).font(Typo.ui(size: 11, weight: .semibold)).foregroundStyle(Palette.done) }
                    Text(theirs ? r.text : "\(r.author): \(r.text)").font(Typo.ui(size: 12))
                        .foregroundStyle(theirs ? .primary : .secondary).textSelection(.enabled)
                }
            }
            if comment.repliesByTool != true, let reply = agentReply {
                Text("Claude: \(reply)").font(Typo.ui(size: 12)).foregroundStyle(.secondary).lineLimit(3)
            }
            if replying {
                TextField("Reply…", text: $replyText).textFieldStyle(.roundedBorder)
                    .onSubmit { state.reply(comment, text: replyText); replyText = ""; replying = false }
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
    @Binding var sending: Bool

    var body: some View {
        HStack(spacing: 10) {
            if !state.drafts.isEmpty {
                Pill(text: "\(state.drafts.count) pending", style: .accent).fixedSize()
            }
            let open = state.comments.filter { $0.state == .sent }.count
            if open > 0 { Pill(text: "\(open) open").fixedSize() }
            Spacer(minLength: 8)
            Text("click a line to comment · ⇧-click extends").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            Button { state.previousCommit() } label: { HStack(spacing: 5) { Text("Previous"); Kbd("[") } }
            Button { state.nextCommit() } label: { HStack(spacing: 5) { Text("Next unreviewed"); Kbd("n") } }
            Button("Discard") { for d in state.drafts { state.store.deleteComment(d.id) } }
                .disabled(state.drafts.isEmpty)
            Button { sending = true } label: {
                HStack(spacing: 5) { Text("Send review to agent"); Kbd("⇧⌘↩") }
            }
            .buttonStyle(.dashyProminent)
            .keyboardShortcut(.return, modifiers: [.command, .shift])
            .disabled(state.drafts.isEmpty || state.agent.status != .ready)
        }
        .padding(.horizontal, 18).padding(.vertical, 9)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
        .overlay(alignment: .top) { Divider() }
    }
}

/// Every draft grouped by repo and commit, and the exact prompt the agent will get.
struct SendReviewSheet: View {
    @Bindable var state: ReviewState
    let close: () -> Void
    let done: () -> Void

    var body: some View {
        let drafts = state.drafts
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Send review to \(state.agent.title)").font(Typo.ui(size: 14, weight: .semibold)).lineLimit(1)
                Spacer()
                Pill(text: "\(drafts.count) comment\(drafts.count == 1 ? "" : "s") · \(Set(drafts.map { $0.anchor.repoRoot ?? state.primaryRoot }).count) repos").fixedSize()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(groups(drafts), id: \.key) { g in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(Format.tildify(g.repo)).font(Typo.ui(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(.secondary)
                                if let s = g.subject { Text(s).font(Typo.ui(size: 12, weight: .medium)) }
                            }
                            ForEach(g.comments) { c in
                                Text("\(c.anchor.path):\(c.anchor.startLine) — \(c.body)").font(Typo.ui(size: 11.5, design: .monospaced))
                                    .foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                    }
                    Text("What the agent receives").font(Typo.ui(size: 11.5, weight: .semibold)).padding(.top, 4)
                    Text(ReviewPrompt.build(drafts, replyTool: state.store.canReplyByTool(state.agent))).font(Typo.ui(size: 11, design: .monospaced)).textSelection(.enabled)
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.subtle.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .frame(height: 360)
            HStack {
                Spacer()
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                Button { state.sendDrafts(); close(); done() } label: { HStack(spacing: 5) { Text("Send"); Kbd("⌘↩") } }
                    .buttonStyle(.dashyProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(drafts.isEmpty)
            }
        }
        .padding(18)
        .frame(width: 640)
        .dashyControls()
    }

    private struct Group {
        var key: String
        var repo: String
        var subject: String?
        var comments: [ReviewComment]
    }

    private func groups(_ drafts: [ReviewComment]) -> [Group] {
        var out: [Group] = []
        for c in drafts {
            let repo = c.anchor.repoRoot ?? state.primaryRoot
            let key = repo + "|" + (c.anchor.change ?? "@")
            if let i = out.firstIndex(where: { $0.key == key }) { out[i].comments.append(c) }
            else { out.append(Group(key: key, repo: repo, subject: c.anchor.change == nil ? "working copy" : c.anchor.changeSubject, comments: [c])) }
        }
        return out
    }
}
