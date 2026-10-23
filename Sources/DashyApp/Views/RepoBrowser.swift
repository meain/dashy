import DashyCore
import SwiftUI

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

/// Read-only view of the selected file's current contents.
struct RepoFileViewer: View {
    @Bindable var state: ReviewState
    @Environment(AppModel.self) private var model

    var body: some View {
        if let path = state.selectedRepoFile {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(path).font(Typo.ui(size: 13, weight: .semibold, design: .monospaced)).lineLimit(1).truncationMode(.head)
                    Spacer()
                    Button("Copy path") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString((state.repoRoot as NSString).appendingPathComponent(path), forType: .string)
                    }
                    .buttonStyle(.dashyBorderless).font(Typo.ui(size: 12))
                    Button("Open in editor") { model.openInEditor((state.repoRoot as NSString).appendingPathComponent(path)) }
                        .buttonStyle(.dashyBorderless).font(Typo.ui(size: 12))
                }
                .padding(.horizontal, 18).padding(.vertical, 8)
                Divider()
                if let lines = state.fileLines {
                    GeometryReader { geo in
                        ScrollView([.vertical, .horizontal]) {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                                    HStack(alignment: .top, spacing: 12) {
                                        Text("\(i + 1)").foregroundStyle(.tertiary).frame(width: 44, alignment: .trailing)
                                        // One row per line: a wrapping Text in a two-axis ScrollView is squeezed to its narrowest width.
                                        codeText(line).lineLimit(1).fixedSize()
                                    }
                                    .font(Typo.mono(size: 11.5))
                                    .padding(.vertical, 0.5)
                                }
                            }
                            .textSelection(.enabled)
                            .padding(.vertical, 8).padding(.trailing, 18)
                            .frame(minWidth: geo.size.width, minHeight: geo.size.height, alignment: .topLeading)
                        }
                    }
                } else {
                    Text("Binary, non-UTF-8 or very large file").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "folder").font(Typo.ui(size: 30)).foregroundStyle(.tertiary)
                Text(state.loading ? "Loading…" : "Pick a file").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
