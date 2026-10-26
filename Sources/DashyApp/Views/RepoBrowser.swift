import DashyCore
import SwiftUI
import WebKit

/// One visible line of the file tree.
private struct TreeRow: Identifiable {
    let path: String   // full repo-relative path (dirs without trailing slash)
    let name: String
    let depth: Int
    let isDir: Bool
    var id: String { (isDir ? "d:" : "f:") + path }
}

/// The repository's files as they are now, as a collapsible tree (a flat list while filtering).
struct RepoFileList: View {
    @Bindable var state: ReviewState

    var body: some View {
        let rows = rows()
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader("\(state.repoFiles.count) file\(state.repoFiles.count == 1 ? "" : "s")")
                .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 6)
            TextField("Filter files", text: $state.fileFilter).textFieldStyle(.plain)
                .font(Typo.ui(size: 12))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Palette.subtle.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
                .padding(.horizontal, 10).padding(.bottom, 6)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(rows) { row in rowView(row) }
                }
                .padding(.horizontal, 6).padding(.bottom, 8)
            }
            if let vcs = state.vcs {
                Text("\(vcs.kind.rawValue) in \(Format.tildify(vcs.root))").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                    .lineLimit(2).padding(12)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))
    }

    private func rowView(_ row: TreeRow) -> some View {
        let selected = !row.isDir && state.selectedRepoFile == row.path
        let filtering = !state.fileFilter.isEmpty
        return Button {
            if row.isDir {
                if state.collapsedDirs.contains(row.path) { state.collapsedDirs.remove(row.path) } else { state.collapsedDirs.insert(row.path) }
            } else {
                state.selectRepoFile(row.path)
            }
        } label: {
            HStack(spacing: 6) {
                if row.isDir {
                    Image(systemName: state.collapsedDirs.contains(row.path) ? "chevron.right" : "chevron.down")
                        .font(Typo.ui(size: 9, weight: .semibold)).foregroundStyle(.secondary).frame(width: 10)
                } else {
                    Color.clear.frame(width: 10, height: 1)
                }
                Text(filtering ? row.path : row.name)
                    .font(Typo.ui(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.head)
                    .foregroundStyle(row.isDir ? .secondary : .primary)
                Spacer(minLength: 4)
            }
            .padding(.leading, 8 + CGFloat(row.depth) * 12).padding(.trailing, 8).padding(.vertical, 5)
            .background(selected ? Palette.subtle : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
                if state.collapsedDirs.contains(dir) { hidden = true }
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

/// Read-only view of the selected file's current contents.
struct RepoFileViewer: View {
    @Bindable var state: ReviewState
    @Environment(AppModel.self) private var model
    @ViewState private var showSource = false

    var body: some View {
        if let path = state.selectedRepoFile {
            let kind = FileKind(path: path)
            let full = (state.repoRoot as NSString).appendingPathComponent(path)
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(path).font(Typo.ui(size: 13, weight: .semibold, design: .monospaced)).lineLimit(1).truncationMode(.head)
                    Spacer()
                    if let err = state.saveError {
                        Text(err).font(Typo.ui(size: 12)).foregroundStyle(.red).lineLimit(1)
                    }
                    if kind.canRender {
                        SegmentedPicker(selection: $showSource, options: [(false, "Rendered"), (true, "Source")])
                    }
                    if state.isDirtyEdit {
                        Button("Revert") { state.revertEdit() }
                            .buttonStyle(.dashyBorderless).font(Typo.ui(size: 12))
                        Button("Save") { Task { await state.saveEdit() } }
                            .buttonStyle(.dashyProminent).font(Typo.ui(size: 12))
                            .keyboardShortcut("s", modifiers: .command)
                    }
                    Button("Copy path") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(full, forType: .string)
                    }
                    .buttonStyle(.dashyBorderless).font(Typo.ui(size: 12))
                    Button("Open in editor") { model.openInEditor(full) }
                        .buttonStyle(.dashyBorderless).font(Typo.ui(size: 12))
                }
                .padding(.horizontal, 18).padding(.vertical, 8)
                Divider()
                content(kind: kind, full: full)
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "folder").font(Typo.ui(size: 30)).foregroundStyle(.tertiary)
                Text(state.loading ? "Loading…" : "Pick a file").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func content(kind: FileKind, full: String) -> some View {
        if kind == .image {
            ImageFileView(path: full)
        } else if let text = state.editText, kind.canRender, !showSource {
            if kind == .markdown {
                ScrollView {
                    MarkdownText(text: text)
                        .frame(maxWidth: 760, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(18)
                }
            } else {
                HTMLFileView(path: full, root: state.repoRoot, text: text)
            }
        } else if state.editText != nil {
            FileEditor(text: Binding(get: { state.editText ?? "" }, set: { state.editText = $0 }), path: state.selectedRepoFile ?? "")
                .id(state.selectedRepoFile)
        } else {
            Text("Binary, non-UTF-8 or very large file").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Monospaced, syntax-coloured text editor for the Files tab: no wrapping, no smart substitutions, undo built in.
/// Colours are re-applied shortly after each edit; they are attributes only, so the text is never touched.
private struct FileEditor: NSViewRepresentable {
    @Binding var text: String
    let path: String

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: FileEditor
        weak var textView: NSTextView?
        private var pending: Task<Void, Never>?
        init(_ p: FileEditor) { parent = p }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
            rehighlight(delay: 0.25)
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

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        let tv = NSTextView()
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
        tv.autoresizingMask = [.width, .height]
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.delegate = context.coordinator
        tv.textColor = .textColor
        tv.string = text
        scroll.documentView = tv
        context.coordinator.textView = tv
        context.coordinator.rehighlight()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? NSTextView, tv.string != text else { return }
        tv.string = text   // reverted or reloaded from outside
        context.coordinator.rehighlight()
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

/// An HTML file in a web view with scripts off. Relative images and styles load from the repo; links open in the browser.
private struct HTMLFileView: NSViewRepresentable {
    let path: String
    let root: String
    let text: String

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded = ""

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.allow)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = false
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences = prefs
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let key = path + "\n" + text
        guard context.coordinator.loaded != key else { return }
        context.coordinator.loaded = key
        // The file URL form (not loadHTMLString) so relative images and styles can read from the repo.
        view.loadFileURL(URL(fileURLWithPath: path), allowingReadAccessTo: URL(fileURLWithPath: root))
    }
}
