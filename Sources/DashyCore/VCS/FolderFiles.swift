import Foundation

/// The current state of a folder for the file browsers: every regular file on disk, ignored and untracked ones
/// included, hidden files too. Only the repository's own metadata and `node_modules` are left out.
public enum FolderFiles {
    public static let limit = 20_000
    static let skipped: Set<String> = [".git", ".jj", "node_modules"]

    /// Root-relative paths, sorted. `truncated` is true when [limit] cut the walk short.
    public static func list(_ root: String) -> (paths: [String], truncated: Bool) {
        let base = URL(fileURLWithPath: root).standardizedFileURL
        guard let en = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                                                      options: [.skipsPackageDescendants]) else { return ([], false) }
        let prefix = base.path + "/"
        var out: [String] = []
        for case let url as URL in en {
            let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            if v?.isDirectory == true {
                if skipped.contains(url.lastPathComponent) { en.skipDescendants() }
                continue
            }
            guard v?.isRegularFile == true else { continue }
            let p = url.standardizedFileURL.path
            if p.hasPrefix(prefix) { out.append(String(p.dropFirst(prefix.count))) }
            if out.count > limit { return (Array(out.sorted().prefix(limit)), true) }
        }
        return (out.sorted(), false)
    }

    /// The Files tree's listing of `root`: what the repository lists (tracked and untracked, not ignored) by
    /// default, or the walk of the folder (`list`) with `includeIgnored`, without a repository, or when the
    /// repository can't list. `root` may be a folder inside the repository; paths are relative to it.
    public static func listing(_ root: String, vcs: (any VCS)?, includeIgnored: Bool) async -> (paths: [String], truncated: Bool) {
        if let vcs, !includeIgnored, let all = try? await vcs.listFiles() {
            let base = URL(fileURLWithPath: vcs.root).standardizedFileURL.path
            let dir = URL(fileURLWithPath: root).standardizedFileURL.path
            guard dir != base else { return (all, false) }
            guard dir.hasPrefix(base + "/") else { return await Task.detached { list(root) }.value }
            let prefix = String(dir.dropFirst(base.count + 1)) + "/"
            return (all.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }, false)
        }
        return await Task.detached { list(root) }.value
    }
}
