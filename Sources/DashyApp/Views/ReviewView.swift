import DashyCore
import SwiftUI

struct ReviewView: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model
    @ViewState private var state: ReviewState?

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            ReviewTopBar()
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
            let vcs = await VCSDetector.detected(agent.record.cwd)
            if state == nil { state = ReviewState(agent: agent, store: model.store, vcs: vcs) }
        }
    }
}

/// The review window's own header, like Overview's: our traffic lights, back, the tabs, then status on the right.
struct ReviewTopBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let needs = model.store.needsYouCount
        ZStack {
            SegmentedPicker(selection: $model.reviewTab, options: ReviewTab.allCases.map { ($0, $0.rawValue) })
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

struct ReviewContent: View {
    @Bindable var state: ReviewState
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                if model.reviewTab == .history {
                    CommitGraph(state: state).frame(width: 330)
                    Divider()
                }
                if model.reviewTab == .files {
                    RepoFileList(state: state).frame(width: 300)
                } else {
                    FileList(state: state, files: currentFiles).frame(width: model.reviewTab == .history ? 220 : 260)
                }
                Divider()
                VStack(spacing: 0) {
                    if let e = state.error {
                        Label(e, systemImage: "exclamationmark.triangle").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(10).background(Palette.subtle.opacity(0.4))
                    }
                    if model.reviewTab == .files {
                        RepoFileViewer(state: state)
                    } else {
                        if model.reviewTab == .history, let c = selectedCommit { CommitHeader(state: state, commit: c) }
                        DiffPane(state: state, files: currentFiles, change: model.reviewTab == .history ? selectedCommit : nil)
                        ReviewBar(state: state)
                    }
                }
            }
        }
        .task(id: model.reviewTab) { await reload() }
        .onChange(of: state.base) { _, _ in Task { await state.loadChanges() } }
        .onChange(of: state.agent.inFlightPrompts) { _, n in if n == 0 { Task { await reload() } } }
    }

    private var currentFiles: [FileDiff] { model.reviewTab == .changes ? state.files : state.commitFiles }
    private var selectedCommit: Commit? { state.commits.first { $0.id == state.selectedCommit } }

    private func reload() async {
        switch model.reviewTab {
        case .changes: await state.loadChanges()
        case .history: await state.loadHistory()
        case .files: await state.loadFiles()
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(state.agent.title).font(Typo.ui(size: 14, weight: .semibold)).lineLimit(1)
            Text("›").foregroundStyle(.tertiary)
            Text("Review").foregroundStyle(.secondary)
            if state.loading { ProgressView().controlSize(.small) }
            Spacer()
            Button { Task { await reload() } } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.dashyBorderless)
                .help("Reload")
            Button { model.openInTerminalApp(state.agent) } label: { Image(systemName: "terminal") }.buttonStyle(.dashyBorderless)
            Button { model.reviewOpen = false } label: { HStack(spacing: 5) { Text("Back to chat"); Kbd("⌘D") } }
        }
        .padding(.horizontal, 18).padding(.vertical, 9)
    }
}

// MARK: - File list

struct FileList: View {
    @Bindable var state: ReviewState
    let files: [FileDiff]
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                SectionHeader("\(files.count) file\(files.count == 1 ? "" : "s")",
                              trailing: "+\(files.reduce(0) { $0 + $1.added }) −\(files.reduce(0) { $0 + $1.removed })")
            }
            .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(files) { f in
                        let open = state.comments.filter { $0.anchor.path == f.path && $0.isOpen }.count
                        Button { state.selectedPath = f.path } label: {
                            HStack(spacing: 8) {
                                Text(f.status.rawValue).font(Typo.ui(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(f.status == .added ? Palette.added : f.status == .deleted ? Palette.removed : Color(red: 0.72, green: 0.47, blue: 0.12))
                                    .frame(width: 12)
                                Text(f.path).font(Typo.ui(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.head)
                                Spacer(minLength: 4)
                                if open > 0 { Text("\(open)").font(Typo.ui(size: 11, weight: .semibold)).foregroundStyle(Color.accentColor) }
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(state.selectedPath == f.path ? Palette.subtle : .clear, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 6)
            }
            if model.reviewTab == .changes {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Compare against").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                    RadioList(selection: $state.base, options: ChangesBase.allCases.map { ($0, $0.rawValue) })
                    if let vcs = state.vcs {
                        Text("\(vcs.kind.rawValue) in \(Format.tildify(vcs.root))").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                            .lineLimit(2)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
                .padding(10)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Show").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                    Toggle("Only changes since my review", isOn: $state.sinceReview).font(Typo.ui(size: 12))
                        .onChange(of: state.sinceReview) { _, _ in Task { await state.loadCommitDiff() } }
                }
                .padding(12)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))
    }
}

// MARK: - Commit graph

struct CommitGraph: View {
    @Bindable var state: ReviewState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                TextField("revset", text: $state.revset)
                    .textFieldStyle(.plain).font(Typo.ui(size: 11.5, design: .monospaced))
                    .onSubmit { Task { await state.loadHistory() } }
                Text("this agent").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(Palette.subtle, in: RoundedRectangle(cornerRadius: 6))
            .padding(10)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(state.commits.enumerated()), id: \.element.id) { i, c in
                        CommitRow(state: state, commit: c, first: i == 0, last: i == state.commits.count - 1)
                    }
                    if state.commits.isEmpty && !state.loading {
                        Text("No commits in this revset").font(Typo.ui(size: 12)).foregroundStyle(.tertiary).padding(12)
                    }
                }
                .padding(.horizontal, 6)
            }
            Text("Click a commit · ⇧-click for a range · m mark reviewed. Comments on jj commits follow the change through amend, squash and rebase.")
                .font(Typo.ui(size: 11)).foregroundStyle(.secondary).padding(12)
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }
}

struct CommitRow: View {
    @Bindable var state: ReviewState
    let commit: Commit
    let first: Bool
    let last: Bool

    private var inRange: Bool {
        guard let a = state.selectedCommit, let b = state.rangeEnd,
              let i = state.commits.firstIndex(where: { $0.id == a }), let j = state.commits.firstIndex(where: { $0.id == b }),
              let k = state.commits.firstIndex(where: { $0.id == commit.id }) else { return false }
        return k >= min(i, j) && k <= max(i, j)
    }

    var body: some View {
        let selected = state.selectedCommit == commit.id || inRange
        HStack(alignment: .top, spacing: 8) {
            ZStack {
                VStack(spacing: 0) {
                    Rectangle().fill(first ? .clear : Palette.line).frame(width: 2)
                    Rectangle().fill(last ? .clear : Palette.line).frame(width: 2)
                }
                node
            }
            .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(commit.isWorkingCopy && commit.subject.isEmpty ? "Working copy" : (commit.subject.isEmpty ? "(no description)" : commit.subject))
                        .font(Typo.ui(size: 12.5, weight: .medium)).lineLimit(1)
                        .foregroundStyle(commit.isImmutable ? .secondary : .primary)
                    tag
                }
                HStack(spacing: 8) {
                    Text(String(commit.shortId.prefix(8))).foregroundStyle(Palette.changeId).fontWeight(.semibold)
                    if commit.isWorkingCopy { Text("@") }
                    if let t = state.turn(for: commit), !commit.isImmutable { Text("turn \(t)") }
                    if !commit.bookmarks.isEmpty { Text(commit.bookmarks.joined(separator: ",")) }
                    Text(Format.ago(commit.date))
                }
                .font(Typo.ui(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            }
            .padding(.vertical, 7)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .background(selected ? Palette.subtle : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.shift), state.selectedCommit != nil {
                state.rangeEnd = commit.id
            } else {
                state.selectedCommit = commit.id
                state.rangeEnd = nil
            }
            Task { await state.loadCommitDiff() }
        }
        .contextMenu {
            Button(state.markState(commit) == .reviewed ? "Mark Unreviewed" : "Mark Reviewed") { state.toggleReviewed(commit) }
            Button("Copy Change ID") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(commit.id, forType: .string)
            }
        }
    }

    @ViewBuilder private var node: some View {
        if commit.isWorkingCopy {
            Circle().fill(Palette.work).frame(width: 11, height: 11)
        } else if commit.isImmutable {
            RoundedRectangle(cornerRadius: 2).fill(Color.secondary).frame(width: 10, height: 10)
        } else {
            Circle().strokeBorder(Color.accentColor, lineWidth: 2)
                .background(Circle().fill(state.selectedCommit == commit.id ? Color.accentColor : Color(nsColor: .textBackgroundColor)))
                .frame(width: 11, height: 11)
        }
    }

    @ViewBuilder private var tag: some View {
        let open = state.comments.filter { $0.anchor.change == commit.id && $0.isOpen }.count
        switch state.markState(commit) {
        case .reviewed: Pill(text: "✓ reviewed").foregroundStyle(Palette.work)
        case .changed: Pill(text: "changed since review", style: .need)
        case .none: EmptyView()
        }
        if open > 0 { Pill(text: "\(open) open", style: .accent) }
    }
}

struct CommitHeader: View {
    @Bindable var state: ReviewState
    let commit: Commit
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(commit.subject.isEmpty ? (commit.isWorkingCopy ? "Working copy" : "(no description)") : commit.subject)
                    .font(Typo.ui(size: 15, weight: .semibold))
                Spacer()
                if !commit.isWorkingCopy {
                    Button {
                        state.toggleReviewed(commit)
                    } label: {
                        HStack(spacing: 5) {
                            Text(state.markState(commit) == .reviewed ? "✓ Reviewed" : "Mark reviewed")
                            Kbd("m")
                        }
                    }
                }
            }
            HStack(spacing: 12) {
                Text(commit.shortId).foregroundStyle(Palette.changeId).fontWeight(.semibold)
                Text("commit \(commit.commitId.prefix(8))")
                if !commit.author.isEmpty { Text("by \(commit.author)") }
                if let t = state.turn(for: commit) { Text("turn \(t)") }
                Text(Format.ago(commit.date) == "now" ? "just now" : Format.ago(commit.date) + " ago")
            }
            .font(Typo.ui(size: 11.5, design: .monospaced)).foregroundStyle(.secondary)
            if state.showingInterdiff {
                HStack(spacing: 8) {
                    StateDot(state: .needsYou)
                    Text("Changed since you reviewed it. Showing only what changed since then.")
                    Spacer()
                    Button("Full commit") { state.sinceReview = false; Task { await state.loadCommitDiff() } }
                        .buttonStyle(.dashyBorderless)
                }
                .font(Typo.ui(size: 12.5))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Palette.needBackground, in: RoundedRectangle(cornerRadius: 8))
                .padding(.top, 6)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .overlay(alignment: .bottom) { Divider() }
        .onAppear { registerKey() }
        .onChange(of: commit.id) { _, _ in registerKey() }
        .onDisappear { KeyRouter.shared.clearLetter("m", owner: state.agent.id) }
    }

    private func registerKey() {
        let s = state
        KeyRouter.shared.setLetter("m", owner: state.agent.id) { s.toggleSelectedReviewed() }
    }
}

// MARK: - Diff pane with comments

struct DiffPane: View {
    @Bindable var state: ReviewState
    let files: [FileDiff]
    let change: Commit?
    @Environment(AppModel.self) private var model

    private var file: FileDiff? { files.first { $0.path == state.selectedPath } ?? files.first }

    var body: some View {
        if let file {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(file.path).font(Typo.ui(size: 13, weight: .semibold, design: .monospaced)).lineLimit(1).truncationMode(.head)
                    if file.added > 0 { Text("+\(file.added)").foregroundStyle(Palette.added).font(Typo.ui(size: 12, design: .monospaced)) }
                    if file.removed > 0 { Text("−\(file.removed)").foregroundStyle(Palette.removed).font(Typo.ui(size: 12, design: .monospaced)) }
                    Spacer()
                    Button("Open in editor") { model.openInEditor((state.repoRoot as NSString).appendingPathComponent(file.path)) }
                        .buttonStyle(.dashyBorderless).font(Typo.ui(size: 12))
                }
                .padding(.horizontal, 18).padding(.vertical, 8)
                Divider()
                if !state.canComment {
                    Text("Range diff — select a single commit to comment.")
                        .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 18).padding(.vertical, 5)
                        .background(Palette.subtle.opacity(0.4))
                }
                let byLine = state.canComment ? commentsByLine(file) : [:]
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if file.isBinary { Text("Binary file").foregroundStyle(.secondary).padding() }
                        // One lazy row per diff line, so huge hunks don't lay out eagerly.
                        ForEach(rows(file), id: \.id) { row in
                            switch row.kind {
                            case .hunk(let title):
                                Text(title).font(Typo.ui(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 12).padding(.vertical, 4)
                                    .background(Palette.hunkBackground)
                            case .line(let l):
                                VStack(alignment: .leading, spacing: 0) {
                                    lineRow(l, file: file)
                                    threads(after: l, file: file, comments: byLine[key(l)] ?? [])
                                }
                            }
                        }
                        // Comments whose lines are no longer in this diff.
                        let orphans = state.canComment ? orphanComments(file, byLine: byLine) : []
                        if !orphans.isEmpty {
                            Text("Comments on lines not in this diff").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                                .padding(.horizontal, 18).padding(.top, 14)
                            ForEach(orphans) { c in CommentThread(state: state, comment: c) }
                        }
                    }
                    .padding(.bottom, 20)
                }
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "checkmark.circle").font(Typo.ui(size: 30)).foregroundStyle(.tertiary)
                Text(state.loading ? "Loading…" : "No changes").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func lineNo(_ l: DiffLine) -> Int? { l.newLine ?? l.oldLine }

    private func isSelected(_ l: DiffLine, _ file: FileDiff) -> Bool {
        guard let s = state.selection, s.path == file.path, let n = lineNo(l) else { return false }
        return (l.newLine == nil) == s.oldSide && n >= s.start && n <= s.end
    }

    private func lineRow(_ l: DiffLine, file: FileDiff) -> some View {
        let selected = isSelected(l, file)
        return HStack(spacing: 0) {
            DiffLineRow(line: l)
        }
        .overlay(alignment: .leading) {
            if selected { Rectangle().fill(Color.accentColor).frame(width: 3) }
        }
        .background(selected ? Color.accentColor.opacity(0.08) : .clear)
        .contentShape(Rectangle())
        .onTapGesture {
            guard state.canComment else { return }
            state.select(line: l, path: file.path, in: file, extend: NSEvent.modifierFlags.contains(.shift))
        }
    }

    struct Row {
        enum Kind { case hunk(String), line(DiffLine) }
        var id: Int
        var kind: Kind
    }

    private func rows(_ file: FileDiff) -> [Row] {
        var out: [Row] = []
        out.reserveCapacity(file.hunks.reduce(0) { $0 + $1.lines.count + 1 })
        for h in file.hunks {
            out.append(Row(id: out.count, kind: .hunk(h.title)))
            for l in h.lines { out.append(Row(id: out.count, kind: .line(l))) }
        }
        return out
    }

    private func key(_ l: DiffLine) -> String { "\(lineNo(l) ?? -1)-\(l.newLine == nil)" }

    private var commentChange: String? { change?.isWorkingCopy == true ? nil : change?.id }

    private func commentsByLine(_ file: FileDiff) -> [String: [ReviewComment]] {
        Dictionary(grouping: state.comments(path: file.path, change: commentChange)) {
            "\($0.anchor.endLine)-\($0.anchor.onOldSide)"
        }
    }

    @ViewBuilder private func threads(after l: DiffLine, file: FileDiff, comments: [ReviewComment]) -> some View {
        ForEach(comments) { c in CommentThread(state: state, comment: c) }
        if let s = state.selection, s.path == file.path, s.end == (lineNo(l) ?? -1), s.oldSide == (l.newLine == nil) {
            CommentComposer(state: state, change: change)
        }
    }

    private func orphanComments(_ file: FileDiff, byLine: [String: [ReviewComment]]) -> [ReviewComment] {
        var present = Set<String>()
        for h in file.hunks { for l in h.lines { present.insert(key(l)) } }
        return byLine.filter { !present.contains($0.key) }.flatMap(\.value).sorted { $0.createdAt < $1.createdAt }
    }
}

struct CommentComposer: View {
    @Bindable var state: ReviewState
    let change: Commit?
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
                Button { state.addComment(change: change, sendNow: false) } label: {
                    HStack(spacing: 4) { Text("Add to review"); Kbd("⌘↩") }
                }
                .buttonStyle(.dashyProminent)
                .keyboardShortcut(.return, modifiers: .command)
                Button("Send now") { state.addComment(change: change, sendNow: true) }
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
                Text("You").font(Typo.ui(size: 12, weight: .semibold))
                Pill(text: (comment.anchor.change.map { "\($0.prefix(4)) · " } ?? "") + comment.anchor.lineLabel)
                statusPill
                Spacer()
                if comment.state == .draft && comment.replies.isEmpty {
                    Button { state.store.deleteComment(comment.id) } label: { Image(systemName: "trash") }.buttonStyle(.dashyBorderless)
                }
            }
            Text(comment.body).font(Typo.ui(size: 12.5)).textSelection(.enabled)
            ForEach(comment.replies) { r in
                Text("\(r.author): \(r.text)").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
            }
            if let reply = agentReply {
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
                if let cid = comment.anchor.commitId, let current = state.commits.first(where: { $0.id == comment.anchor.change }),
                   current.commitId != cid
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

struct ReviewBar: View {
    @Bindable var state: ReviewState
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            if model.reviewTab == .history {
                let reviewable = state.commits.filter { !$0.isWorkingCopy && !$0.isImmutable }
                Pill(text: "Reviewed \(reviewable.filter { state.markState($0) == .reviewed }.count)/\(reviewable.count)")
                    .fixedSize()
            }
            if !state.drafts.isEmpty {
                Pill(text: "\(state.drafts.count) pending", style: .accent).fixedSize()
            }
            let open = state.comments.filter { $0.state == .sent }.count
            if open > 0 { Pill(text: "\(open) open").fixedSize() }
            Spacer(minLength: 8)
            if model.reviewTab == .changes {
                Text("click a line to comment · ⇧-click extends").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Button("Discard") { for d in state.drafts { state.store.deleteComment(d.id) } }
                .disabled(state.drafts.isEmpty)
            Button { state.sendDrafts(); model.reviewOpen = false } label: {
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
