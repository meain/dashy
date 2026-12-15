import DashyCore
import SwiftUI
import WebKit

/// The peek-definition box: the candidates for an identifier and the lines at the one being shown.
struct DefinitionPeek {
    static let height = 14
    var word: String
    var hits: [DefinitionHit] = []
    var index = 0
    var snippet: [String] = []
    var searching = false
    /// Why there is nothing to show, when it isn't simply "no match".
    var note: String?
}

/// What a key does to the peek box.
enum PeekAction { case close, open, previous, next }

/// One visible line of the file tree.
private struct TreeRow: Identifiable {
    let path: String   // full repo-relative path (dirs without trailing slash)
    let name: String
    let depth: Int
    let isDir: Bool
    var id: String { (isDir ? "d:" : "f:") + path }
}

/// The name field for a new file: focused on appear, ↩ creates, esc cancels.
private struct NewFileField: View {
    @Binding var text: String
    let placeholder: String
    let onSubmit: () -> Void
    let onCancel: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text).textFieldStyle(.plain).font(Typo.ui(size: 12, design: .monospaced))
            .focused($focused)
            .onSubmit(onSubmit)
            .onExitCommand(perform: onCancel)
            .onAppear { focused = true }
    }
}

/// Which of the review's repos the Files tab shows: a menu button (like the Review rail's repo chips, but one line)
/// and the add-directory button. Only drawn when there is more than one repo.
private struct FilesRepoMenu: View {
    @Bindable var state: ReviewState
    @ViewState private var open = false

    var body: some View {
        HStack(spacing: 6) {
            Button { open = true } label: {
                HStack(spacing: 5) {
                    Text(state.filesRepo?.name ?? "repo").font(Typo.ui(size: 12, weight: .medium))
                        .lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.up.chevron.down").font(Typo.ui(size: 9)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 6).padding(.vertical, 3)
            }
            .buttonStyle(.dashyBorderless)
            .help(state.filesRepo.map { Format.tildify($0.root) } ?? "")
            .popover(isPresented: $open, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(state.repos) { r in
                        Button { open = false; state.setFilesRepo(r) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark").font(Typo.ui(size: 10))
                                    .opacity(r.root == state.filesRepo?.root ? 1 : 0)
                                Text(r.name).font(Typo.ui(size: 12)).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 4)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.dashyBorderless)
                        .help(Format.tildify(r.root))
                    }
                }
                .padding(6)
                .frame(width: 240)
                .dashyControls()
            }
            Spacer(minLength: 0)
            AddDirectoryButton(state: state)
        }
    }
}

/// The repository's files as they are now, as a collapsible tree (a flat list while filtering).
struct RepoFileList: View {
    @Bindable var state: ReviewState
    @ViewState private var pos = ScrollPosition()
    @ViewState private var restored = false

    var body: some View {
        let rows = state.searchContents ? [] : rows()
        VStack(alignment: .leading, spacing: 0) {
            if state.repos.count > 1 {
                FilesRepoMenu(state: state).padding(.horizontal, 10).padding(.top, 10)
            }
            HStack(spacing: 4) {
                SectionHeader(headerTitle)
                Spacer(minLength: 4)
                IconButton("plus", help: "New file") { state.beginNewFile(in: newFileTarget) }
                IconButton("chevron.left.2", help: "Hide files") { state.filesCollapsed = true }
            }
            .padding(.horizontal, 12).padding(.top, state.repos.count > 1 ? 6 : 12).padding(.bottom, 6)
            searchField
                .padding(.horizontal, 10).padding(.bottom, 6)
            ScrollView {
                if state.searchContents {
                    contentResults
                } else {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if let dir = state.newFileDir { newFileField(dir: dir) }
                        ForEach(rows) { row in rowView(row) }
                        if state.repoFilesTruncated {
                            Text("Only the first \(FolderFiles.limit.formatted()) files are listed." + (state.vcs != nil && state.filesIncludeIgnored ? " Turn off Ignored to list what the repository tracks." : ""))
                                .font(Typo.ui(size: 11)).foregroundStyle(.tertiary).padding(8)
                        }
                    }
                    .padding(.horizontal, 6).padding(.bottom, 8)
                }
            }
            .scrollPosition($pos)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
                if restored { state.treeScrollY = y }
            }
            .task {
                try? await Task.sleep(for: .milliseconds(80))
                if state.treeScrollY > 0 { pos.scrollTo(y: state.treeScrollY) }
                restored = true
            }
            if let vcs = state.vcs {
                Text("\(vcs.kind.rawValue) in \(Format.tildify(vcs.root))").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                    .lineLimit(2).padding(12)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { state.pendingDelete != nil }, set: { if !$0 { state.pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) {
                if let p = state.pendingDelete?.path { Task { await state.deleteRepoPath(p) } }
                state.pendingDelete = nil
            }
        }
        .onChange(of: state.fileFilter) { state.scheduleContentSearch() }
        .onChange(of: state.searchContents) { state.scheduleContentSearch() }
        .onChange(of: state.contentCaseSensitive) { state.scheduleContentSearch() }
        .onChange(of: state.contentRegex) { state.scheduleContentSearch() }
        .onChange(of: state.contentWholeWord) { state.scheduleContentSearch() }
    }

    private var deleteTitle: String {
        guard let d = state.pendingDelete else { return "" }
        return "Move \(d.isDir ? "folder " : "")\((d.path as NSString).lastPathComponent)\(d.isDir ? " and its contents" : "") to the Trash?"
    }

    /// Where the + button puts a new file: beside the open file, or in the root.
    private var newFileTarget: String {
        guard let sel = state.selectedRepoFile else { return "" }
        return (sel as NSString).deletingLastPathComponent
    }

    private func newFileField(dir: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "doc.badge.plus").font(Typo.ui(size: 10)).foregroundStyle(.secondary).frame(width: 10)
                NewFileField(text: $state.newFileName, placeholder: dir.isEmpty ? "path/name.ext" : "\(dir)/…",
                             onSubmit: { Task { await state.createNewFile() } }, onCancel: { state.cancelNewFile() })
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(Palette.subtle.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
            if let err = state.newFileError {
                Text(err).font(Typo.ui(size: 11)).foregroundStyle(.red).padding(.horizontal, 8)
            }
        }
        .padding(.bottom, 4)
    }

    private var headerTitle: String {
        guard state.searchContents else { return "\(state.repoFiles.count) file\(state.repoFiles.count == 1 ? "" : "s")" }
        if state.fileFilter.trimmingCharacters(in: .whitespaces).isEmpty { return "Search in files" }
        if state.contentSearching { return "Searching…" }
        let hits = state.contentResult.hits
        let files = Set(hits.map(\.path)).count
        let more = state.contentResult.truncated ? "+" : ""
        return "\(hits.count)\(more) match\(hits.count == 1 ? "" : "es") in \(files) file\(files == 1 ? "" : "s")"
    }

    private var searchField: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(state.searchContents ? "Search in files" : "Filter files", text: $state.fileFilter).textFieldStyle(.plain)
                .font(Typo.ui(size: 12))
                .onSubmit {
                    if state.searchContents, let h = state.contentResult.hits.first { open(h) }
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Palette.subtle.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
            HStack(spacing: 6) {
                SegmentedPicker(selection: $state.searchContents, options: [(false, "Name"), (true, "Content")])
                if state.searchContents {
                    optionChip("Aa", on: $state.contentCaseSensitive, help: "Match case")
                    optionChip(".*", on: $state.contentRegex, help: "Regular expression")
                    optionChip("W", on: $state.contentWholeWord, help: "Whole word")
                } else if state.vcs != nil {
                    optionChip("Ignored", on: Binding(get: { state.filesIncludeIgnored }, set: { state.setIncludeIgnored($0) }),
                               help: state.filesIncludeIgnored ? "Listing every file on disk, ignored ones (build output, dependencies) too"
                                   : "Include files the repository ignores (build output, dependencies)")
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func optionChip(_ title: String, on: Binding<Bool>, help: String) -> some View {
        Button { on.wrappedValue.toggle() } label: {
            Text(title).font(Typo.ui(size: 11, weight: .medium, design: .monospaced))
                .padding(.horizontal, 7).padding(.vertical, 3)
                .foregroundStyle(on.wrappedValue ? .primary : .secondary)
                .background(on.wrappedValue ? Palette.subtle : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func open(_ hit: ContentHit) {
        state.expandAncestors(of: hit.path)
        state.selectRepoFile(hit.path, line: hit.line)
    }

    /// Hits grouped by file, in the order ripgrep returned them.
    @ViewBuilder
    private var contentResults: some View {
        let hits = state.contentResult.hits
        if let err = state.contentError {
            Text(err).font(Typo.ui(size: 11)).foregroundStyle(.red).padding(12)
        } else if hits.isEmpty {
            Text(state.contentSearching || state.fileFilter.trimmingCharacters(in: .whitespaces).isEmpty ? "" : "No matches")
                .font(Typo.ui(size: 12)).foregroundStyle(.secondary).padding(12)
        } else {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(groups(hits), id: \.path) { g in
                    HStack(spacing: 6) {
                        Text((g.path as NSString).lastPathComponent).font(Typo.ui(size: 12, weight: .medium, design: .monospaced))
                        Text((g.path as NSString).deletingLastPathComponent).font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                            .lineLimit(1).truncationMode(.head)
                        Spacer(minLength: 4)
                        Text("\(g.hits.count)").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 2)
                    ForEach(g.hits) { h in hitRow(h) }
                }
                if state.contentResult.truncated {
                    Text("More matches than shown. Narrow the search.").font(Typo.ui(size: 11)).foregroundStyle(.tertiary).padding(8)
                }
            }
            .padding(.horizontal, 6).padding(.bottom, 8)
        }
    }

    private func groups(_ hits: [ContentHit]) -> [(path: String, hits: [ContentHit])] {
        var order: [String] = []
        var by: [String: [ContentHit]] = [:]
        for h in hits {
            if by[h.path] == nil { order.append(h.path) }
            by[h.path, default: []].append(h)
        }
        return order.map { ($0, by[$0] ?? []) }
    }

    private func hitRow(_ h: ContentHit) -> some View {
        let selected = state.selectedRepoFile == h.path && state.reveal?.start == h.line
        return Button { open(h) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(h.line)").font(Typo.ui(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
                    .frame(minWidth: 26, alignment: .trailing)
                Text(highlighted(h)).font(Typo.ui(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 3)
            .background(selected ? Palette.subtle : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The line without its indentation, with the matches marked.
    private func highlighted(_ h: ContentHit) -> AttributedString {
        let lead = h.text.prefix { $0 == " " || $0 == "\t" }.count
        let chars = Array(h.text.dropFirst(lead))
        var s = AttributedString(String(chars))
        let all = Array(s.characters.indices)
        for r in h.ranges {
            let lo = r.lowerBound - lead, hi = r.upperBound - lead
            guard lo >= 0, hi <= chars.count, lo < hi else { continue }
            let end = hi == all.count ? s.endIndex : all[hi]
            s[all[lo]..<end].backgroundColor = Color.yellow.opacity(0.4)
        }
        return s
    }

    private func rowView(_ row: TreeRow) -> some View {
        let selected = !row.isDir && state.selectedRepoFile == row.path
        let filtering = !state.fileFilter.isEmpty
        return Button {
            if row.isDir {
                if state.expandedDirs.contains(row.path) { state.expandedDirs.remove(row.path) } else { state.expandedDirs.insert(row.path) }
            } else {
                state.selectRepoFile(row.path)
            }
        } label: {
            HStack(spacing: 6) {
                if row.isDir {
                    Image(systemName: state.expandedDirs.contains(row.path) ? "chevron.down" : "chevron.right")
                        .font(Typo.ui(size: 9, weight: .semibold)).foregroundStyle(.secondary).frame(width: 10)
                } else {
                    Color.clear.frame(width: 10, height: 1)
                }
                Text(filtering ? row.path : row.name)
                    .font(Typo.ui(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.head)
                    .foregroundStyle(row.isDir ? .secondary : .primary)
                Spacer(minLength: 4)
                if !row.isDir, state.hasStashedEdit(row.path) {
                    Circle().fill(Palette.need).frame(width: 6, height: 6).help("Unsaved edits: open the file to save or revert them")
                }
            }
            .padding(.leading, 8 + CGFloat(row.depth) * 12).padding(.trailing, 8).padding(.vertical, 5)
            .background(selected ? Palette.subtle : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("New file here…") {
                state.beginNewFile(in: row.isDir ? row.path : (row.path as NSString).deletingLastPathComponent)
            }
            Button("Move to Trash…", role: .destructive) { state.pendingDelete = (row.path, row.isDir) }
        }
    }

    private func rows() -> [TreeRow] {
        let q = state.fileFilter.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            return state.repoFiles.filter { $0.lowercased().contains(q) }.prefix(500)
                .map { TreeRow(path: $0, name: ($0 as NSString).lastPathComponent, depth: 0, isDir: false) }
        }
        var out: [TreeRow] = []
        var seen: Set<String> = []
        for path in state.repoFiles {
            let parts = path.split(separator: "/").map(String.init)
            var dir = ""
            var hidden = false
            for (i, part) in parts.dropLast().enumerated() {
                dir = dir.isEmpty ? part : dir + "/" + part
                if hidden { break }
                if seen.insert(dir).inserted { out.append(TreeRow(path: dir, name: part, depth: i, isDir: true)) }
                if !state.expandedDirs.contains(dir) { hidden = true }
            }
            if !hidden { out.append(TreeRow(path: path, name: parts.last ?? path, depth: parts.count - 1, isDir: false)) }
        }
        return out
    }
}

/// How the Files tab shows a file.
private enum FileKind {
    case image, markdown, html, text

    init(path: String) {
        switch (path as NSString).pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tif", "tiff", "svg", "ico": self = .image
        case "md", "markdown", "mdx": self = .markdown
        case "html", "htm", "xhtml": self = .html
        default: self = .text
        }
    }

    var canRender: Bool { self == .markdown || self == .html }
}

/// The selected file as it is on disk: an editor for text (Save, Revert, and Reload or Overwrite when the agent
/// changed it under unsaved edits), a rendered view for markdown and HTML, and a preview for images.
struct RepoFileViewer: View {
    @Bindable var state: ReviewState
    /// Set in the popup: adds a Close button and an "Open in Files tab" entry to the ⋯ menu.
    var onClose: (() -> Void)? = nil
    var onOpenInFiles: (() -> Void)? = nil
    /// Set in the popup: adds a button that toggles between the normal and the largest popup size.
    var onToggleSize: (() -> Void)? = nil
    var sizeExpanded = false
    @Environment(AppModel.self) private var model
    @ViewState private var showSource = false
    @ViewState private var allowScripts = false
    /// The text selected in the rendered page right now.
    @ViewState private var docSelection: DocQuote?
    /// The threads rail is shown whenever the file has comments; this closes it (⋯ menu). A new comment opens it again.
    @ViewState private var commentsHidden = true
    @ViewState private var moreOpen = false
    @ViewState private var shareOpen = false

    var body: some View {
        if let path = state.selectedRepoFile {
            let kind = FileKind(path: path)
            let full = (state.repoRoot as NSString).appendingPathComponent(path)
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    // An HTML page shows its own title; everything else its file name. The tooltip has the full path.
                    Group {
                        if kind == .html, let t = state.editText.flatMap(NoteStore.htmlTitle(of:)) {
                            Text(t).font(Typo.ui(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                        } else {
                            Text((path as NSString).lastPathComponent).font(Typo.ui(size: 13, weight: .semibold, design: .monospaced))
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .help(Format.tildify(full))
                    Spacer()
                    if let err = state.saveError {
                        Text(err).font(Typo.ui(size: 12)).foregroundStyle(.red).lineLimit(1)
                    }
                    if !state.jumpBack.isEmpty {
                        Button { state.goBack() } label: {
                            HStack(spacing: 4) { Text("Back"); Kbd("⌃-") }
                        }
                        .buttonStyle(.dashy).controlSize(.small)
                        .help("Back to where you peeked from")
                    }
                    if state.editText != nil, kind.canRender, !showSource {
                        Button { if let q = docSelection { state.beginDocComment(q) } } label: {
                            HStack(spacing: 4) { Text("Comment"); Kbd("⌘⌥M") }
                        }
                        .buttonStyle(.dashy).controlSize(.small)
                        .keyboardShortcut("m", modifiers: [.command, .option])
                        .disabled(docSelection == nil)
                        .help("Select text in the page first")
                    }
                    if state.editText != nil, !kind.canRender || showSource {
                        Button { state.beginFileComment() } label: {
                            HStack(spacing: 4) { Text("Comment"); Kbd("⌘⌥M") }
                        }
                        .buttonStyle(.dashy).controlSize(.small)
                        .keyboardShortcut("m", modifiers: [.command, .option])
                    }
                    if kind.canRender {
                        IconSegmentedPicker(selection: $showSource, options: [
                            (false, "eye", "Rendered"),
                            (true, "chevron.left.forwardslash.chevron.right", "Source"),
                        ])
                        if scriptsToggleVisible(kind: kind, detected: true) {
                            Button { allowScripts.toggle() } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: allowScripts ? "circle.fill" : "circle").font(Typo.ui(size: 7))
                                        .foregroundStyle(allowScripts ? Color.accentColor : .secondary)
                                    Text("Scripts")
                                }
                            }
                            .buttonStyle(.dashy).controlSize(.small)
                                .help("Run JavaScript in this page (off by default; the page can reach the network)")
                        }
                    }
                    if state.isDirtyEdit, state.diskChanged {
                        // The file moved under the edits (the agent wrote to it): saving would undo that, so ask.
                        if state.saveError == nil {
                            Text(ReviewState.changedOnDiskMessage).font(Typo.ui(size: 12)).foregroundStyle(Palette.need).lineLimit(1)
                        }
                        Button("Reload from disk") { state.revertEdit() }
                            .buttonStyle(.dashy).controlSize(.small)
                            .help("Drop your edits and show the file as it is now")
                        Button("Overwrite") { Task { await state.saveEdit(force: true) } }
                            .buttonStyle(.dashyProminent).controlSize(.small)
                            .help("Save your version over what is on disk")
                    } else if state.isDirtyEdit {
                        Button("Revert") { state.revertEdit() }
                            .buttonStyle(.dashy).controlSize(.small)
                        Button("Save") { Task { await state.saveEdit() } }
                            .buttonStyle(.dashyProminent).controlSize(.small)
                            .keyboardShortcut("s", modifiers: .command)
                    }
                    Button { moreOpen = true } label: { headerGlyph("ellipsis") }
                        .buttonStyle(.dashy).controlSize(.small)
                        .help("Share, reload, copy path" + (onOpenInFiles == nil ? "" : ", open in Files tab"))
                        .background(Color.clear.popover(isPresented: $shareOpen, arrowEdge: .bottom) {
                            FileSharePopover(share: model.fileShare, path: full) { shareOpen = false }
                        })
                        .popover(isPresented: $moreOpen, arrowEdge: .bottom) {
                            VStack(alignment: .leading, spacing: 2) {
                                if let onOpenInFiles {
                                    moreRow("Open in Files tab") { onOpenInFiles() }
                                }
                                if scriptsToggleVisible(kind: kind, detected: false) {
                                    moreRow(allowScripts ? "Scripts: on" : "Scripts: off") { allowScripts.toggle() }
                                }
                                moreRow("Share…") {
                                    shareOpen = true
                                    Task { await model.fileShare.share(path: full) }
                                }
                                moreRow("Reload from disk") { Task { await state.loadFileText() } }
                                moreRow("Copy path") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(full, forType: .string)
                                }
                            }
                            .padding(6).frame(width: 190).dashyControls()
                        }
                    IconButton("arrow.up.forward.square", help: "Open in the external editor (closes this popup)") {
                        model.openInEditor(full)
                        onClose?()
                    }
                        .padding(.leading, 12)
                    if let onToggleSize {
                        IconButton(sizeExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                                   help: sizeExpanded ? "Shrink: back to the normal popup size" : "Expand: make the popup fill most of the Dashy window",
                                   action: onToggleSize)
                    }
                    if let onClose {
                        IconButton("xmark", help: "Close (esc)", action: onClose)
                            .keyboardShortcut(.cancelAction)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 8)
                Divider()
                HStack(spacing: 0) {
                    content(kind: kind, full: full)
                    if kind != .image, (!state.fileComments.isEmpty && !commentsHidden) || state.selection?.path == path {
                        ColumnResizeHandle(width: $state.commentsPanelWidth, range: 240...560, inverted: true, reset: 300)
                        commentRail(path: path)
                    } else if kind != .image, commentsHidden, !state.fileComments.isEmpty {
                        collapsedCommentRail
                    }
                }
            }
            .onDisappear { state.selection = nil }
            .onChange(of: state.selection?.path == path) { _, composing in if composing { commentsHidden = false } }
            .onChange(of: path) { commentsHidden = true }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "folder").font(Typo.ui(size: 30)).foregroundStyle(.tertiary)
                Text(state.loading ? "Loading…" : "Pick a file").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The thin strip left when the comments pane is collapsed: the open count and a vertical label.
    /// The whole strip reopens the pane.
    private var collapsedCommentRail: some View {
        let open = state.fileComments.filter(\.isOpen).count
        return Button { commentsHidden = false } label: {
            VStack(spacing: 8) {
                Text("◂").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                Text("\(open)").font(Typo.ui(size: 11, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 5).background(Capsule().fill(Color.accentColor))
                Text("COMMENTS").font(Typo.ui(size: 10.5, weight: .semibold)).kerning(0.6)
                    .foregroundStyle(.secondary).fixedSize()
                    .rotationEffect(.degrees(90)).frame(width: 14, height: 80)
                Spacer(minLength: 0)
            }
            .padding(.top, 8).frame(width: 28).frame(maxHeight: .infinity)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("0", modifiers: [.command, .option])
        .help("Show the comments (⌘⌥0)")
        .overlay(alignment: .leading) { Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1) }
    }

    /// Threads for the file, beside the editor; the composer opens on top for a new comment.
    private func commentRail(path: String) -> some View {
        let comments = state.fileComments
        let open = comments.filter(\.isOpen).count
        let drafts = state.drafts.count
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                SectionHeader("\(open) open comment\(open == 1 ? "" : "s")")
                Spacer()
                if state.selection?.path != path {
                    Button { commentsHidden = true } label: { Text("▸") }
                        .buttonStyle(.dashy).controlSize(.small)
                        .keyboardShortcut("0", modifiers: [.command, .option])
                        .help("Collapse the comments (⌘⌥0)")
                }
                if drafts > 0 {
                    Button("Send \(drafts) draft\(drafts == 1 ? "" : "s")") { state.sendDrafts() }
                        .buttonStyle(.dashyProminent).font(Typo.ui(size: 12))
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if state.selection?.path == path {
                        CommentComposer(state: state, inset: 10)
                    }
                    ForEach(comments) { c in
                        Button {
                            state.requestReveal(c.anchor.startLine, c.anchor.endLine)
                        } label: {
                            Text("Go to \(c.anchor.lineLabel)").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain).padding(.horizontal, 10).padding(.top, 6)
                        CommentThread(state: state, comment: c, inset: 10)
                    }
                }
                .padding(.bottom, 10)
            }
        }
        .frame(width: state.commentsPanelWidth)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))
    }

    /// The selected text of the open comments made on the rendered page, to mark in it.
    private var docHighlights: [String] { state.fileComments.filter(\.isOpen).compactMap { $0.anchor.doc?.text } }

    /// The Scripts toggle belongs to a rendered HTML page. It is a bar button when a script was detected
    /// (`detected: true`) and a ⋯ menu row when none was (`detected: false`), so it is always reachable.
    private func scriptsToggleVisible(kind: FileKind, detected: Bool) -> Bool {
        guard kind == .html, !showSource, let text = state.editText else { return false }
        return HTMLScripts.hasScripts(text) == detected
    }

    /// A header icon: one fixed size so the ⋯, open, expand and close boxes all match.
    private func headerGlyph(_ symbol: String) -> some View {
        Icon(symbol, size: .regular, role: .tint(.primary), weight: .medium, framed: false)
            .frame(width: 22, height: 14)
    }

    private func moreRow(_ title: String, action: @escaping () -> Void) -> some View {
        Button { moreOpen = false; action() } label: {
            Text(title).font(Typo.ui(size: 12)).padding(.horizontal, 8).padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.dashyBorderless)
    }

    @ViewBuilder
    private func content(kind: FileKind, full: String) -> some View {
        if kind == .image {
            ImageFileView(path: full)
        } else if let text = state.editText, kind.canRender, !showSource {
            if kind == .markdown {
                // A web page, like HTML, so the text can be selected and commented on.
                HTMLFileView(path: full, root: state.repoRoot, text: text, markdown: true, highlights: docHighlights,
                             onSelect: { docSelection = $0 }, onComment: { state.beginDocComment($0) })
            } else {
                HTMLFileView(path: full, root: state.repoRoot, text: text, scripts: allowScripts, highlights: docHighlights,
                             onSelect: { docSelection = $0 }, onComment: { state.beginDocComment($0) })
            }
        } else if state.editText != nil {
            FileEditor(text: Binding(get: { state.editText ?? "" }, set: { state.editText = $0 }), path: state.selectedRepoFile ?? "",
                       marked: Set(state.fileComments.filter(\.isOpen).flatMap { $0.anchor.startLine...max($0.anchor.startLine, $0.anchor.endLine) }),
                       reveal: state.reveal,
                       onSelect: { state.caretLines = $0 },
                       onGoto: { word, line, usages in
                           if usages { state.findUsages(of: word) }
                           else if let path = state.selectedRepoFile { state.peekDefinition(word: word, path: path, line: line) }
                       },
                       onPeekKey: { action in
                           guard state.peek != nil else { return false }
                           switch action {
                           case .close: state.closePeek()
                           case .open: state.openPeek()
                           case .previous: state.movePeek(-1)
                           case .next: state.movePeek(1)
                           }
                           return true
                       },
                       onBack: { state.goBack() },
                       restoreY: state.fileScroll.flatMap { $0.path == state.selectedRepoFile ? $0.y : nil },
                       onScroll: { y in if let p = state.selectedRepoFile { state.fileScroll = (p, y) } })
                .id(state.selectedRepoFile)
                .clipped()
                .overlay(alignment: .bottom) {
                    if state.peek != nil { PeekBox(state: state).padding(8) }
                }
        } else {
            Text("Binary, non-UTF-8 or very large file").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The line-number gutter on the left and the text scroll view filling the rest. The gutter is a sibling, not an `NSRulerView`, whose tiling varies between macOS versions (it covered the first characters or left a wide gap).
private final class EditorContainer: NSView {
    let gutter: LineNumberGutter
    let scroll: NSScrollView

    init(gutter: LineNumberGutter, scroll: NSScrollView) {
        self.gutter = gutter
        self.scroll = scroll
        super.init(frame: .zero)
        addSubview(scroll)
        addSubview(gutter)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        arrange()
    }

    override func layout() {
        super.layout()
        arrange()
    }

    private func arrange() {
        let w = LineNumberGutter.width
        let gutterFrame = NSRect(x: 0, y: 0, width: w, height: bounds.height)
        let scrollFrame = NSRect(x: w, y: 0, width: max(0, bounds.width - w), height: bounds.height)
        if gutter.frame != gutterFrame { gutter.frame = gutterFrame }
        if scroll.frame != scrollFrame { scroll.frame = scrollFrame }
    }
}

/// The editor's text view, taking ⌘-click (go to definition, with ⇧ usages) and a few keys before the usual handling.
private final class CodeTextView: NSTextView {
    var onGoto: ((_ offset: Int, _ usages: Bool) -> Void)?
    var onKey: ((NSEvent) -> Bool)?

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), !event.modifierFlags.contains(.option) {
            onGoto?(characterIndexForInsertion(at: convert(event.locationInWindow, from: nil)), event.modifierFlags.contains(.shift))
            return
        }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if hasMarkedText() == false, onKey?(event) == true { return }
        super.keyDown(with: event)
    }
}

/// Peek definition: the candidate's lines in a box over the bottom of the editor.
private struct PeekBox: View {
    @Bindable var state: ReviewState
    @Environment(\.colorScheme) private var scheme
    @ViewState private var colored: AttributedString?

    var body: some View {
        if let p = state.peek {
            let hit = p.hits.indices.contains(p.index) ? p.hits[p.index] : nil
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    if let hit {
                        Text("\(hit.path):\(hit.line)").font(Typo.ui(size: 11, weight: .medium, design: .monospaced)).lineLimit(1).truncationMode(.head)
                        Text(hit.kind).font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                        if p.hits.count > 1 {
                            IconButton("chevron.left", help: "Previous (⌥←)", size: .small) { state.movePeek(-1) }
                            Text("\(p.index + 1) of \(p.hits.count)").font(Typo.ui(size: 11)).foregroundStyle(.secondary)
                            IconButton("chevron.right", help: "Next (⌥→)", size: .small) { state.movePeek(1) }
                        }
                    } else {
                        Text(p.word).font(Typo.ui(size: 11, weight: .medium, design: .monospaced))
                    }
                    Spacer(minLength: 4)
                    if hit != nil {
                        Button { state.openPeek() } label: { HStack(spacing: 4) { Text("Open"); Kbd("↩") } }
                            .buttonStyle(.dashyBorderless).font(Typo.ui(size: 11))
                    }
                    Button { state.findUsages(of: p.word) } label: { HStack(spacing: 4) { Text("Usages"); Kbd("⇧F12") } }
                        .buttonStyle(.dashyBorderless).font(Typo.ui(size: 11))
                    IconButton("xmark", help: "Close (esc)", size: .small) { state.closePeek() }
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                Divider()
                if let hit {
                    ScrollView([.horizontal, .vertical]) {
                        HStack(alignment: .top, spacing: 10) {
                            Text((hit.line..<(hit.line + max(p.snippet.count, 1))).map(String.init).joined(separator: "\n"))
                                .font(Typo.ui(size: 11, design: .monospaced)).foregroundStyle(.tertiary).multilineTextAlignment(.trailing)
                            Text(colored ?? AttributedString(p.snippet.joined(separator: "\n")))
                                .font(Typo.ui(size: 11, design: .monospaced)).lineLimit(nil)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                    }
                    .frame(height: min(210, CGFloat(max(p.snippet.count, 1)) * 16 + 14))
                    .task(id: "\(hit.id)#\(p.snippet.count)#\(scheme == .dark)") { await colorize(hit: hit, lines: p.snippet) }
                } else {
                    Text(p.searching ? "Looking for \(p.word)…" : (p.note ?? "No definition found for \(p.word)."))
                        .font(Typo.ui(size: 12)).foregroundStyle(.secondary).padding(10)
                }
            }
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color(nsColor: .separatorColor)))
            .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
        }
    }

    private func colorize(hit: DefinitionHit, lines: [String]) async {
        colored = nil
        guard !lines.isEmpty else { return }
        let text = lines.joined(separator: "\n")
        let runs = await CodeHighlighter.shared.colors(text, path: hit.path, dark: scheme == .dark)
        guard !runs.isEmpty, !Task.isCancelled else { return }
        let ns = NSMutableAttributedString(string: text)
        for run in runs where run.rgb.count == 3 && NSMaxRange(run.range) <= ns.length {
            ns.addAttribute(.foregroundColor, value: NSColor(srgbRed: run.rgb[0], green: run.rgb[1], blue: run.rgb[2], alpha: 1), range: run.range)
        }
        colored = try? AttributedString(ns, including: \.appKit)
    }
}

/// Monospaced, syntax-coloured text editor for the Files tab: no wrapping, no smart substitutions, undo built in.
/// Colours are re-applied shortly after each edit; they are attributes only, so the text is never touched.
private struct FileEditor: NSViewRepresentable {
    @Binding var text: String
    let path: String
    /// Lines with open comments, marked with a dot in the gutter.
    var marked: Set<Int> = []
    var reveal: (start: Int, end: Int, token: Int)?
    /// The first and last line of the selection, on every caret move.
    var onSelect: ((start: Int, end: Int)) -> Void = { _ in }
    /// ⌘-click or F12 on an identifier (with its line); `usages` for ⇧F12 and ⇧⌘-click.
    var onGoto: (_ word: String, _ line: Int, _ usages: Bool) -> Void = { _, _, _ in }
    /// A key for the peek box; returns false when no peek is open, so the editor gets the key.
    var onPeekKey: (PeekAction) -> Bool = { _ in false }
    var onBack: () -> Void = {}
    /// Where the file was scrolled to when it was last open; nil starts at the top.
    var restoreY: CGFloat?
    /// The vertical offset, on every scroll (reported only once the restore has happened).
    var onScroll: (CGFloat) -> Void = { _ in }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        var parent: FileEditor
        /// Where each line starts, for line numbers on caret moves and gutter draws; dropped on every text edit
        /// and rebuilt when next asked for.
        private var lineTable: LineStarts?

        /// 1-based line of a character offset in the editor's text.
        func line(at offset: Int) -> Int {
            guard let tv = textView else { return 1 }
            if lineTable == nil || lineTable?.length != tv.textStorage?.length { lineTable = LineStarts(tv.string as NSString) }
            return lineTable?.line(at: offset) ?? 1
        }

        nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                                     range editedRange: NSRange, changeInLength delta: Int)
        {
            guard editedMask.contains(.editedCharacters) else { return }
            MainActor.assumeIsolated { lineTable = nil }
        }
        nonisolated(unsafe) var scrollObserver: NSObjectProtocol?
        var restored = false
        deinit { if let o = scrollObserver { NotificationCenter.default.removeObserver(o) } }
        weak var textView: NSTextView?
        /// The selection when a peek opened; moving the caret elsewhere closes it.
        var peekAnchor: NSRange?

        /// Looks up the identifier at a click (`offset`), or at the caret / selection when nil.
        func goto(offset: Int?, usages: Bool) {
            guard let tv = textView else { return }
            let text = tv.string
            let sel = tv.selectedRange()
            var word: String?
            var at = offset ?? sel.location
            if offset == nil, sel.length > 0 {
                let picked = (text as NSString).substring(with: sel)
                if DefinitionSearch.isIdentifier(picked) { word = picked }
            }
            if word == nil {
                guard let found = DefinitionSearch.identifier(in: text, at: at) else { return }
                word = found.word
                at = found.range.location
            }
            guard let word else { return }
            peekAnchor = usages ? nil : sel
            parent.onGoto(word, line(at: at), usages)
        }

        /// F12 / ⇧F12, ⌃-, and Esc, ⏎ and ⌥←/⌥→ while a peek is open. Returns whether the key was used.
        func handleKey(_ e: NSEvent) -> Bool {
            let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
            switch e.keyCode {
            case 111 where mods.isEmpty: goto(offset: nil, usages: false); return true
            case 111 where mods == .shift: goto(offset: nil, usages: true); return true
            case 53 where mods.isEmpty: return parent.onPeekKey(.close)
            case 36 where mods.isEmpty, 76 where mods.isEmpty: return parent.onPeekKey(.open)
            case 123 where mods == .option: return parent.onPeekKey(.previous)
            case 124 where mods == .option: return parent.onPeekKey(.next)
            default: break
            }
            if mods == .control, e.charactersIgnoringModifiers == "-" { parent.onBack(); return true }
            return false
        }
        weak var ruler: LineNumberGutter?
        var lastRevealToken: Int?
        /// The text last exchanged with SwiftUI. `updateNSView` compares against this instead of
        /// `tv.string`, which bridges (copies) the whole file and compares it on every update.
        var synced = ""
        private var pending: Task<Void, Never>?
        init(_ p: FileEditor) { parent = p }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            let s = tv.string
            synced = s
            parent.text = s
            ruler?.needsDisplay = true
            rehighlight(delay: 0.25)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            let s = tv.string as NSString
            let r = tv.selectedRange()
            if let anchor = peekAnchor, anchor != r {
                peekAnchor = nil
                _ = parent.onPeekKey(.close)
            }
            // A selection that ends right after a newline doesn't include the next line.
            let last = r.length > 0 ? r.location + r.length - 1 : r.location
            parent.onSelect((line(at: min(r.location, s.length)), line(at: min(last, s.length))))
        }

        /// 1-based line number of a character offset.
        static func line(at offset: Int, in s: NSString) -> Int {
            var n = 1
            var i = 0
            while i < min(offset, s.length) {
                let r = s.range(of: "\n", range: NSRange(location: i, length: min(offset, s.length) - i))
                if r.location == NSNotFound { break }
                n += 1
                i = r.location + 1
            }
            return n
        }

        /// Selects whole lines `start...end` and scrolls to them.
        func reveal(start: Int, end: Int) {
            guard let tv = textView else { return }
            let s = tv.string as NSString
            var loc = 0
            for _ in 1..<max(start, 1) {
                let r = s.range(of: "\n", range: NSRange(location: loc, length: s.length - loc))
                if r.location == NSNotFound { return }
                loc = r.location + 1
            }
            var endLoc = loc
            for _ in start...max(start, end) {
                let r = s.range(of: "\n", range: NSRange(location: endLoc, length: s.length - endLoc))
                endLoc = r.location == NSNotFound ? s.length : r.location + 1
            }
            let range = NSRange(location: loc, length: max(0, endLoc - loc))
            tv.setSelectedRange(range)
            tv.scrollRangeToVisible(range)
            tv.window?.makeFirstResponder(tv)
        }

        func rehighlight(delay: Double = 0) {
            pending?.cancel()
            let path = parent.path
            pending = Task { [weak self] in
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled, let tv = self?.textView else { return }
                let snapshot = tv.string
                let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let runs = await CodeHighlighter.shared.colors(snapshot, path: path, dark: dark)
                // Edited again while highlighting: the next pass will colour the newer text.
                guard !Task.isCancelled, tv.string == snapshot, let storage = tv.textStorage else { return }
                storage.beginEditing()
                storage.addAttribute(.foregroundColor, value: NSColor.textColor, range: NSRange(location: 0, length: storage.length))
                for run in runs where run.rgb.count == 3 {
                    storage.addAttribute(.foregroundColor, value: NSColor(srgbRed: run.rgb[0], green: run.rgb[1], blue: run.rgb[2], alpha: 1), range: run.range)
                }
                storage.endEditing()
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        let tv = CodeTextView()
        let coordinator = context.coordinator
        tv.onGoto = { [weak coordinator] offset, usages in coordinator?.goto(offset: offset, usages: usages) }
        tv.onKey = { [weak coordinator] e in coordinator?.handleKey(e) ?? false }
        tv.isRichText = false
        tv.allowsUndo = true
        tv.font = FontSettings.shared.nsMono(size: 11.5)
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 12, height: 8)
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = true
        // Without an explicit max, the view can't grow past its first width, so long lines have nothing to scroll to.
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.autoresizingMask = [.width, .height]
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.delegate = context.coordinator
        tv.textColor = .textColor
        tv.string = text
        context.coordinator.synced = text
        scroll.documentView = tv
        let gutter = LineNumberGutter(scrollView: scroll, textView: tv)
        context.coordinator.textView = tv
        context.coordinator.ruler = gutter
        tv.textStorage?.delegate = coordinator
        gutter.lineNumber = { [weak coordinator] offset in coordinator?.line(at: offset) ?? 1 }
        context.coordinator.rehighlight()
        // Back on a file already read: a fresh reveal is replaced by the remembered offset, once layout has settled.
        if let y = restoreY, y > 0 {
            coordinator.lastRevealToken = reveal?.token
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak scroll, weak coordinator] in
                guard let scroll else { return }
                scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
                coordinator?.restored = true
            }
        } else {
            coordinator.restored = true
        }
        scroll.contentView.postsBoundsChangedNotifications = true
        coordinator.scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak coordinator, weak scroll] _ in
            MainActor.assumeIsolated {
                guard let coordinator, coordinator.restored, let scroll else { return }
                coordinator.parent.onScroll(scroll.contentView.bounds.origin.y)
            }
        }
        return EditorContainer(gutter: gutter, scroll: scroll)
    }

    func updateNSView(_ container: NSView, context: Context) {
        let c = context.coordinator
        c.parent = self
        if let ruler = c.ruler, ruler.marked != marked { ruler.marked = marked }
        guard let tv = (container as? EditorContainer)?.scroll.documentView as? NSTextView else { return }
        // Usually the same buffer as `synced`, so this is a pointer check, not a full compare.
        if text != c.synced {
            tv.string = text   // reverted or reloaded from outside
            c.synced = text
            c.ruler?.needsDisplay = true
            c.rehighlight()
        }
        if let reveal, reveal.token != c.lastRevealToken {
            c.lastRevealToken = reveal.token
            c.reveal(start: reveal.start, end: reveal.end)
        }
    }
}

/// Line numbers in a gutter beside the text view, with a dot on lines that carry an open comment.
private final class LineNumberGutter: NSView {
    static let width: CGFloat = 50
    var marked: Set<Int> = [] { didSet { needsDisplay = true } }
    /// The line of a character offset (the editor keeps a table of line starts, so this isn't a count from the top).
    var lineNumber: (Int) -> Int = { _ in 1 }
    private weak var scrollView: NSScrollView?
    private weak var clientView: NSTextView?
    private var ruleThickness: CGFloat { Self.width }

    override var isFlipped: Bool { true }

    init(scrollView: NSScrollView, textView: NSTextView) {
        self.scrollView = scrollView
        clientView = textView
        super.init(frame: .zero)
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(redraw), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func redraw() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.withAlphaComponent(0.25).setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
        drawHashMarksAndLabels(in: dirtyRect)
    }

    private func drawHashMarksAndLabels(in rect: NSRect) {
        guard let tv = clientView, let lm = tv.layoutManager, let tc = tv.textContainer,
              let visible = scrollView?.contentView.bounds else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: FontSettings.shared.nsMono(size: 10.5), .foregroundColor: NSColor.tertiaryLabelColor]
        let s = tv.string as NSString
        let glyphs = lm.glyphRange(forBoundingRect: visible, in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var number = lineNumber(chars.location)
        var idx = s.lineRange(for: NSRange(location: min(chars.location, s.length), length: 0)).location

        func draw(_ n: Int, fragment: NSRect) {
            let y = convert(NSPoint(x: 0, y: fragment.minY + tv.textContainerOrigin.y), from: tv).y
            let label = "\(n)" as NSString
            let size = label.size(withAttributes: attrs)
            label.draw(at: NSPoint(x: ruleThickness - size.width - 8, y: y + (fragment.height - size.height) / 2), withAttributes: attrs)
            if marked.contains(n) {
                NSColor.controlAccentColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: 6, y: y + fragment.height / 2 - 3, width: 6, height: 6)).fill()
            }
        }

        while idx < s.length, idx <= NSMaxRange(chars) {
            let line = s.lineRange(for: NSRange(location: idx, length: 0))
            let glyph = lm.glyphIndexForCharacter(at: line.location)
            draw(number, fragment: lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil))
            number += 1
            idx = NSMaxRange(line)
        }
        // The empty line after a final newline, or an empty file.
        if idx >= s.length, s.length == 0 || s.hasSuffix("\n") {
            let extra = lm.extraLineFragmentRect
            if extra.height > 0 { draw(number, fragment: extra) }
        }
    }
}

/// An image file, scaled down to fit and never up.
private struct ImageFileView: View {
    let path: String
    @ViewState private var image: NSImage?
    @ViewState private var failed = false

    var body: some View {
        Group {
            if let image {
                VStack(spacing: 8) {
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(maxWidth: image.size.width, maxHeight: image.size.height)
                    Text("\(Int(image.size.width)) × \(Int(image.size.height))")
                        .font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                }
                .padding(18)
            } else {
                Text(failed ? "Can't read this image" : "Loading…").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: path) {
            image = nil; failed = false
            let p = path
            let loaded = await Task.detached { NSImage(contentsOfFile: p) }.value
            if loaded == nil { failed = true } else { image = loaded }
        }
    }
}

/// An HTML file in a web view, scripts off unless `scripts` (the header toggle). Relative images and styles load from the repo; links open in the browser.
/// With `markdown`, `text` is markdown shown as a page of its own, so selected text can be commented on like HTML.
/// Selecting text reports it through `onSelect`; the popover's Comment button calls `onComment`; `highlights` are
/// the selected texts of open comments, marked in the page.
private struct HTMLFileView: NSViewRepresentable {
    let path: String
    let root: String
    let text: String
    var scripts = false
    var markdown = false
    var highlights: [String] = []
    var onSelect: ((DocQuote?) -> Void)? = nil
    var onComment: ((DocQuote) -> Void)? = nil

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded = ""
        var marked = ""
        var proxy = DocMessageProxy()

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            // A `dashy://` link (a link click, or a script setting `location.href`, like the html-picker's Send button)
            // goes to Dashy's own handler. WebKit can't load the scheme itself, so allowing it would do nothing.
            if let url = action.request.url, let scheme = url.scheme?.lowercased(), LinkRouter.schemes.contains(scheme) {
                _ = MarkdownText.launch(url)
                decisionHandler(.cancel)
            } else if action.navigationType == .linkActivated, let url = action.request.url {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.allow)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { marked = ""; applyHighlights(webView) }

        var pending: [String] = []
        func applyHighlights(_ view: WKWebView) {
            let key = pending.joined(separator: "\u{1}")
            guard key != marked else { return }
            marked = key
            guard let data = try? JSONSerialization.data(withJSONObject: pending), let json = String(data: data, encoding: .utf8) else { return }
            view.evaluateJavaScript("window.__dashySetHL && window.__dashySetHL(\(json))", in: nil, in: .defaultClient, completionHandler: nil)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let entry = WebViewPool.docs.take { proxy in
            let prefs = WKWebpagePreferences()
            prefs.allowsContentJavaScript = false
            let config = WKWebViewConfiguration()
            config.defaultWebpagePreferences = prefs
            // Our own content world: runs even though the page's scripts are off, and the page can't see it.
            config.userContentController.addUserScript(WKUserScript(source: DocCommentScript.source, injectionTime: .atDocumentEnd,
                                                                    forMainFrameOnly: true, in: .defaultClient))
            config.userContentController.add(proxy, contentWorld: .defaultClient, name: "sel")
            config.userContentController.add(proxy, contentWorld: .defaultClient, name: "comment")
            return WKWebView(frame: .zero, configuration: config)
        }
        context.coordinator.proxy = entry.proxy
        entry.view.navigationDelegate = context.coordinator
        return entry.view
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        WebViewPool.docs.give(view, proxy: coordinator.proxy)
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let c = context.coordinator
        c.proxy.onSelect = onSelect
        c.proxy.onComment = onComment
        c.pending = highlights
        let key = path + "\n" + (markdown ? "md" : scripts ? "js" : "nojs") + "\n" + text
        guard c.loaded != key else { c.applyHighlights(view); return }
        c.loaded = key
        view.configuration.defaultWebpagePreferences.allowsContentJavaScript = scripts && !markdown
        if markdown {
            // A file URL (not loadHTMLString: with a base URL that rendered blank) so relative images load; the page
            // is written to a temp file and may read the repo through its <base>.
            let dir = NSTemporaryDirectory() + "dashy-md"
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let file = dir + "/" + String(path.hashValue.magnitude, radix: 16) + ".html"
            let base = URL(fileURLWithPath: path).deletingLastPathComponent().absoluteString
            // Code fences are coloured first (a few milliseconds), so the page loads once, already coloured.
            let markdownText = text
            Task { @MainActor [weak view, weak c] in
                let colored = await DocCommentScript.colorize(markdownText)
                guard let view, let c, c.loaded == key else { return }
                try? DocCommentScript.page(markdown: markdownText, base: base, colored: colored).write(toFile: file, atomically: true, encoding: .utf8)
                view.loadFileURL(URL(fileURLWithPath: file), allowingReadAccessTo: URL(fileURLWithPath: "/"))
            }
        } else {
            // The file URL form (not loadHTMLString) so relative images and styles can read from the repo.
            view.loadFileURL(URL(fileURLWithPath: path), allowingReadAccessTo: URL(fileURLWithPath: root))
        }
    }
}

/// The file viewer in a sheet: opened from a diff's file button or a path link in the chat. "Open in Files tab" moves
/// the same file to the agent's Review.
struct FilePopupSheet: View {
    @Bindable var state: ReviewState
    @Environment(AppModel.self) private var model
    /// Starts at the normal size; the Expand button grows it to most of the Dashy window (not the screen), so an edge of
    /// the window stays visible behind it.
    @ViewState private var expanded = false
    @ViewState private var host = FilePopupSizing.fallbackHost
    var startExpanded = false

    var body: some View {
        let size = FilePopupSizing.size(host: host, expanded: expanded)
        RepoFileViewer(state: state, onClose: { model.filePopupState = nil },
                       onOpenInFiles: { model.openFilePopupInFiles() },
                       onToggleSize: { expanded.toggle() }, sizeExpanded: expanded)
        .frame(width: size.width, height: size.height)
        .background(HostWindowReader { host = $0 })
        .onAppear { if startExpanded { expanded = true } }
    }
}

/// Reports the size of the window a sheet hangs from, and again whenever that window is resized. It asks the sheet's own
/// window (not the key window, which is nil while the app is in the background).
struct HostWindowReader: NSViewRepresentable {
    var onSize: (CGSize) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = ReaderView()
        v.onSize = onSize
        return v
    }

    func updateNSView(_ view: NSView, context: Context) { (view as? ReaderView)?.onSize = onSize }

    final class ReaderView: NSView {
        var onSize: (CGSize) -> Void = { _ in }
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observer.map(NotificationCenter.default.removeObserver)
            // The sheet is attached to its parent a moment after the view lands in its window.
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }

        private func attach() {
            guard let sheet = window,
                  let host = sheet.sheetParent ?? NSApp.windows.first(where: { $0.attachedSheet === sheet }) else { return }
            report(host)
            observer = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: host, queue: .main) { [weak self] n in
                if let w = n.object as? NSWindow { self?.report(w) }
            }
        }

        private func report(_ w: NSWindow) {
            if let size = w.contentView?.bounds.size { DispatchQueue.main.async { [onSize] in onSize(size) } }
        }
    }
}

/// How big the file popup is: bounded by the Dashy window it sits on, so it never spills outside it.
enum FilePopupSizing {
    /// The smallest it gets (still usable on an 11-inch laptop), unless the window itself is smaller.
    static let minSize = CGSize(width: 640, height: 420)
    /// The normal size on a roomy window, and the share of a small window it may take.
    static let normalSize = CGSize(width: 1100, height: 760)
    static let normalShare = CGSize(width: 0.8, height: 0.85)
    /// Expanded takes this share of the window; the rest is the edge that shows Dashy behind.
    static let expandedShare: CGFloat = 0.9
    /// The edge that always stays, whatever the sizes above say.
    static let edge: CGFloat = 20

    static func size(host: CGSize, expanded: Bool) -> CGSize {
        let cap = CGSize(width: max(0, host.width - 2 * edge), height: max(0, host.height - 2 * edge))
        func fit(_ want: CGSize) -> CGSize {
            CGSize(width: min(max(want.width, minSize.width), cap.width), height: min(max(want.height, minSize.height), cap.height))
        }
        let normal = fit(CGSize(width: min(normalSize.width, host.width * normalShare.width),
                                height: min(normalSize.height, host.height * normalShare.height)))
        guard expanded else { return normal }
        let big = fit(CGSize(width: host.width * expandedShare, height: host.height * expandedShare))
        return CGSize(width: max(big.width, normal.width), height: max(big.height, normal.height))
    }

    static var fallbackHost: CGSize {
        NSScreen.main?.visibleFrame.size ?? CGSize(width: 1200, height: 800)
    }
}


/// The Share button's popover: a QR code for the file's link, when it expires, Copy link and Stop.
struct FileSharePopover: View {
    let share: FileShare
    let path: String
    var onDone: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            if let link = share.link(for: path) {
                Text("Open on your phone").font(Typo.ui(size: 13, weight: .semibold))
                QRView(text: link.url).frame(width: 160, height: 160)
                Text(link.url).font(Typo.mono(size: 10)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).textSelection(.enabled)
                Text("Same network only. Expires \(link.expires.formatted(date: .omitted, time: .shortened)).")
                    .font(Typo.ui(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack(spacing: 8) {
                    Button("Copy link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(link.copyURL, forType: .string)
                    }
                    .buttonStyle(.dashy).controlSize(.small)
                    .help(link.copyURL == link.url ? "Copy the link" : "Copy the Tailscale link, which also works away from home")
                    Button("Stop") { share.stop(link.token); onDone() }
                        .buttonStyle(.dashy).controlSize(.small)
                        .help("Turn the link off now")
                }
            } else if let err = share.error {
                Text(err).font(Typo.ui(size: 12)).foregroundStyle(.red).frame(width: 190)
            } else {
                Text("Starting…").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
            }
        }
        .padding(12).frame(width: 210).dashyControls()
    }
}
