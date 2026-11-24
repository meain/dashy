import Foundation

/// A row in the New Agent project picker.
public struct ProjectEntry: Equatable, Identifiable, Sendable {
    public let path: String
    /// Came from the recent list (as opposed to the folder scan or a typed path).
    public let isRecent: Bool
    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
}

/// Finds and ranks the projects the New Agent picker offers.
public enum ProjectIndex {
    public static var defaultRoot: String { NSHomeDirectory() + "/dev" }

    private static let rootsLock = NSLock()
    nonisolated(unsafe) private static var rootsValue: [String]?

    /// The folders `scan()` looks in: the Project roots setting, set by `AgentStore` whenever its settings
    /// change. `~/dev` until then.
    public static var roots: [String] {
        get { rootsLock.withLock { rootsValue } ?? [defaultRoot] }
        set { rootsLock.withLock { rootsValue = newValue } }
    }

    /// Repositories under every root in `roots`, each to `depth`, in root order without repeats.
    /// Missing roots are skipped quietly.
    public static func scan(roots: [String]? = nil, depth: Int = 2) -> [String] {
        var seen = Set<String>()
        return (roots ?? self.roots).flatMap { scan(root: ($0 as NSString).expandingTildeInPath, depth: depth) }
            .filter { seen.insert($0).inserted }
    }

    /// Git or jj repositories up to `depth` folders below `root` (`~/dev/<group>/<repo>` is depth 2).
    public static func scan(root: String, depth: Int = 2) -> [String] {
        var found: [String] = []
        let fm = FileManager.default
        func visit(_ dir: String, _ level: Int) {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for name in names.sorted() where !name.hasPrefix(".") {
                let path = dir + "/" + name
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { continue }
                if fm.fileExists(atPath: path + "/.git") || fm.fileExists(atPath: path + "/.jj") {
                    found.append(path)
                } else if level < depth {
                    visit(path, level + 1)
                }
            }
        }
        visit(root, 1)
        return found
    }

    /// The rows for `query`. With no query: recents in the order given, then the rest of the scan.
    /// With a query: matches only, best first (name prefix, name substring, name subsequence, path substring),
    /// recents before the rest on a tie. A typed path (`~/x`, `/x`) that is a folder is offered as is.
    public static func rank(query: String, recents: [String], scanned: [String], limit: Int = 60) -> [ProjectEntry] {
        let recentSet = Set(recents)
        var seen = Set<String>()
        let all = (recents + scanned).filter { seen.insert($0).inserted }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()

        if q.isEmpty {
            return all.prefix(limit).map { ProjectEntry(path: $0, isRecent: recentSet.contains($0)) }
        }

        var scored: [(entry: ProjectEntry, score: Int, order: Int)] = []
        for (i, p) in all.enumerated() {
            let name = (p as NSString).lastPathComponent.lowercased()
            let score: Int
            if name.hasPrefix(q) { score = 0 }
            else if name.contains(q) { score = 1 }
            else if isSubsequence(q, of: name) { score = 2 }
            else if p.lowercased().contains(q) { score = 3 }
            else { continue }
            scored.append((ProjectEntry(path: p, isRecent: recentSet.contains(p)), score, i))
        }
        scored.sort { a, b in
            if a.score != b.score { return a.score < b.score }
            if a.entry.isRecent != b.entry.isRecent { return a.entry.isRecent }
            return a.order < b.order
        }
        var out = scored.map(\.entry)
        if q.hasPrefix("/") || q.hasPrefix("~") {
            let typed = (query.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: typed, isDirectory: &isDir), isDir.boolValue,
               !out.contains(where: { $0.path == typed })
            {
                out.insert(ProjectEntry(path: typed, isRecent: false), at: 0)
            }
        }
        return Array(out.prefix(limit))
    }

    private static func isSubsequence(_ needle: String, of hay: String) -> Bool {
        var it = needle.makeIterator()
        guard var want = it.next() else { return true }
        for c in hay where c == want {
            guard let next = it.next() else { return true }
            want = next
        }
        return false
    }
}
