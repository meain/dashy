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
}
