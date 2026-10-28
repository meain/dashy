import Foundation

/// A directory an agent worked in: a repository, or a plain directory when no repository encloses the edits.
public struct TouchedDirectory: Sendable, Hashable, Identifiable {
    public var root: String
    /// Nil when the directory isn't a jj or git repository.
    public var vcs: VCSKind?
    /// Files edited there through edit tools.
    public var edits: Int
    /// Mentions in Bash commands (`cd X`, `git -C X`, `jj -R X`).
    public var commands: Int
    /// Files only read or searched there.
    public var reads: Int
    public var id: String { root }

    /// Worth listing without being asked: the agent changed something there, or pointed a command at it.
    public var isActive: Bool { edits > 0 || commands > 0 }
}

/// Which directories an agent touched, worked out from its tool calls.
public enum TouchedRepos {
    /// Directories for `tools`, the agent's own directory first, then by how much was edited.
    /// Paths are resolved against `cwd`; anything outside any repository is grouped by directory.
    public static func scan(tools: [ToolCallState], cwd: String, fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [TouchedDirectory] {
        var byRoot: [String: TouchedDirectory] = [:]
        var order: [String] = []
        var loose: [(dir: String, edit: Bool)] = []

        func add(_ root: String, _ vcs: VCSKind?, edit: Int = 0, command: Int = 0, read: Int = 0) {
            if var d = byRoot[root] {
                d.edits += edit; d.commands += command; d.reads += read
                byRoot[root] = d
            } else {
                byRoot[root] = TouchedDirectory(root: root, vcs: vcs, edits: edit, commands: command, reads: read)
                order.append(root)
            }
        }
        func record(_ path: String, edit: Bool, command: Bool = false) {
            let abs = resolve(path, cwd: cwd)
            // A file's directory (the file may have been deleted, so test the path, not the file).
            let dir = command || isDirectory(abs) ? abs : (abs as NSString).deletingLastPathComponent
            guard fileExists(dir) else { return }
            if let (kind, root) = VCSDetector.root(of: dir).map({ ($0.kind, $0.root) }) {
                add(root, kind, edit: edit ? 1 : 0, command: command ? 1 : 0, read: edit || command ? 0 : 1)
            } else {
                loose.append((dir, edit || command))
            }
        }

        // The agent's own directory is always part of its review.
        if let (kind, root) = VCSDetector.root(of: cwd).map({ ($0.kind, $0.root) }) { add(root, kind) } else { add(cwd, nil) }

        for t in tools where t.status != .failed {
            let isEdit = t.kind == .edit || t.kind == .delete || t.kind == .move || !t.diffs.isEmpty
            for p in t.paths { record(p, edit: isEdit) }
            if let cmd = t.command { for d in commandDirectories(cmd, cwd: cwd) { record(d, edit: false, command: true) } }
        }

        // Plain directories: keep the shortest one when one contains another, so a deep file doesn't make its own entry.
        let dirs = Set(loose.map(\.dir)).sorted { $0.count < $1.count }
        var kept: [String] = []
        for d in dirs where !kept.contains(where: { d == $0 || d.hasPrefix($0 + "/") }) { kept.append(d) }
        for l in loose {
            guard let owner = kept.first(where: { l.dir == $0 || l.dir.hasPrefix($0 + "/") }) else { continue }
            add(owner, nil, edit: l.edit ? 1 : 0, read: l.edit ? 0 : 1)
        }

        let first = order.first
        return order.compactMap { byRoot[$0] }.sorted { a, b in
            if a.root == first { return true }
            if b.root == first { return false }
            return (a.edits, a.commands, a.reads) > (b.edits, b.commands, b.reads)
        }
    }

    /// `cd X`, `git -C X` and `jj -R X` targets in a shell command line.
    public static func commandDirectories(_ command: String, cwd: String) -> [String] {
        let patterns = [#"(?:^|[;&|(\s])cd\s+("[^"]+"|'[^']+'|[^\s;&|)]+)"#,
                        #"\bgit\s+(?:-[a-zA-Z]\s+\S+\s+)*-C\s+("[^"]+"|'[^']+'|[^\s;&|)]+)"#,
                        #"\bjj\s+(?:-[a-zA-Z]\s+\S+\s+)*(?:-R|--repository)[\s=]+("[^"]+"|'[^']+'|[^\s;&|)]+)"#]
        var out: [String] = []
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p) else { continue }
            let ns = command as NSString
            for m in re.matches(in: command, range: NSRange(location: 0, length: ns.length)) where m.numberOfRanges > 1 {
                var raw = ns.substring(with: m.range(at: 1))
                if raw.count >= 2, let f = raw.first, f == "\"" || f == "'", raw.last == f { raw = String(raw.dropFirst().dropLast()) }
                if raw.isEmpty || raw.hasPrefix("$") || raw == "-" { continue }
                let abs = resolve(raw, cwd: cwd)
                if !out.contains(abs) { out.append(abs) }
            }
        }
        return out
    }

    static func resolve(_ path: String, cwd: String) -> String {
        let p = (path as NSString).expandingTildeInPath
        let abs = p.hasPrefix("/") ? p : (cwd as NSString).appendingPathComponent(p)
        return URL(fileURLWithPath: abs).standardizedFileURL.path
    }

    private static func isDirectory(_ path: String) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &d) && d.boolValue
    }
}

extension AgentSession {
    /// Directories this agent has worked in so far (see `TouchedRepos`).
    public var touchedDirectories: [TouchedDirectory] {
        TouchedRepos.scan(tools: orderedTools, cwd: record.cwd)
    }
}
