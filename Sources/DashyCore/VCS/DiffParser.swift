import Foundation

public struct FileDiff: Identifiable, Sendable, Hashable {
    public enum Status: String, Sendable, Hashable { case modified = "M", added = "A", deleted = "D", renamed = "R" }

    public var path: String
    public var oldPath: String?
    public var status: Status
    public var hunks: [DiffHunk]
    public var isBinary: Bool
    /// From `old mode` / `new mode` lines: set only when the permissions changed (e.g. 100644 → 100755).
    public var oldMode: String?
    public var newMode: String?
    public var id: String { path }

    public init(path: String, oldPath: String? = nil, status: Status, hunks: [DiffHunk], isBinary: Bool = false,
                oldMode: String? = nil, newMode: String? = nil)
    {
        self.path = path
        self.oldPath = oldPath
        self.status = status
        self.hunks = hunks
        self.isBinary = isBinary
        self.oldMode = oldMode
        self.newMode = newMode
    }

    public var added: Int { count(.added) }
    public var removed: Int { count(.removed) }
    /// Added plus removed lines.
    public var changedLines: Int { hunks.reduce(0) { n, h in h.lines.reduce(n) { $1.kind == .context ? $0 : $0 + 1 } } }

    private func count(_ kind: DiffLine.Kind) -> Int {
        hunks.reduce(0) { n, h in h.lines.reduce(n) { $1.kind == kind ? $0 + 1 : $0 } }
    }

    /// The letter for a status badge (A, D, R); nil for a plain modification, which needs none.
    public var badge: String? { status == .modified ? nil : status.rawValue }

    /// "100644 → 100755" when the file's mode changed.
    public var modeChange: String? {
        guard let o = oldMode, let n = newMode, o != n else { return nil }
        return "\(o) → \(n)"
    }

    /// The path it was renamed from, when that differs from `path`.
    public var renamedFrom: String? { status == .renamed ? oldPath.flatMap { $0 == path ? nil : $0 } : nil }

    /// One line saying why a text diff has no lines to show (a pure rename, a mode change, an empty file); nil
    /// when it has lines or is binary (binary files say so on their own).
    public var emptyNote: String? {
        guard hunks.isEmpty, !isBinary else { return nil }
        switch status {
        case .renamed: return "Renamed, contents unchanged" + (modeChange.map { "; mode changed \($0)" } ?? "")
        case .added: return "New empty file"
        case .deleted: return "Deleted an empty file"
        case .modified: return modeChange.map { "Mode changed \($0), contents unchanged" } ?? "No changes to the contents"
        }
    }

    /// Build from full old/new text (ACP diff content, untracked files).
    public static func fromTexts(path: String, old: String?, new: String?, context: Int = 3) -> FileDiff {
        let lines = LineDiff.diff(LineDiff.lines(old ?? ""), LineDiff.lines(new ?? ""))
        let status: Status = old == nil ? .added : (new == nil ? .deleted : .modified)
        return FileDiff(path: path, status: status, hunks: LineDiff.hunks(lines, context: context))
    }
}

/// Parses `git diff` / `jj diff --git` output.
public enum DiffParser {
    public static func parse(_ text: String) -> [FileDiff] {
        var files: [FileDiff] = []
        var cur: FileDiff?
        var hunk: DiffHunk?
        var oldLine = 0, newLine = 0
        // Lines still expected in the current hunk, per side (so "--- x" inside a hunk is a removal, not a header).
        var oldLeft = 0, newLeft = 0

        func flushHunk() {
            if let h = hunk { cur?.hunks.append(h) }
            hunk = nil
            oldLeft = 0
            newLeft = 0
        }
        func flushFile() {
            flushHunk()
            if let c = cur { files.append(c) }
            cur = nil
        }

        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)

            if hunk != nil, oldLeft > 0 || newLeft > 0 {
                let first = line.first
                if first == "+" && newLeft > 0 {
                    hunk!.lines.append(DiffLine(kind: .added, text: String(line.dropFirst()), oldLine: nil, newLine: newLine))
                    newLine += 1; newLeft -= 1
                    continue
                }
                if first == "-" && oldLeft > 0 {
                    hunk!.lines.append(DiffLine(kind: .removed, text: String(line.dropFirst()), oldLine: oldLine, newLine: nil))
                    oldLine += 1; oldLeft -= 1
                    continue
                }
                if (first == " " || line.isEmpty) && oldLeft > 0 && newLeft > 0 {
                    hunk!.lines.append(DiffLine(kind: .context, text: String(line.dropFirst()), oldLine: oldLine, newLine: newLine))
                    oldLine += 1; newLine += 1; oldLeft -= 1; newLeft -= 1
                    continue
                }
            }
            if line.hasPrefix("\\") { continue } // "\ No newline at end of file"

            if line.hasPrefix("diff --git ") {
                flushFile()
                let (a, b) = splitGitPaths(String(line.dropFirst("diff --git ".count)))
                cur = FileDiff(path: b ?? a ?? "", oldPath: nil, status: .modified, hunks: [])
                if let a, let b, a != b { cur?.oldPath = a }
                continue
            }
            guard cur != nil else { continue }
            if line.hasPrefix("@@") {
                flushHunk()
                if let h = parseHunkHeader(line) {
                    hunk = h
                    oldLine = h.oldStart
                    newLine = h.newStart
                    oldLeft = h.oldCount
                    newLeft = h.newCount
                }
            } else if line.hasPrefix("new file mode") {
                cur?.status = .added
            } else if line.hasPrefix("deleted file mode") {
                cur?.status = .deleted
            } else if line.hasPrefix("rename from ") {
                cur?.oldPath = String(line.dropFirst(12)); cur?.status = .renamed
            } else if line.hasPrefix("rename to ") {
                cur?.path = String(line.dropFirst(10)); cur?.status = .renamed
            } else if line.hasPrefix("old mode ") {
                cur?.oldMode = String(line.dropFirst(9))
            } else if line.hasPrefix("new mode ") {
                cur?.newMode = String(line.dropFirst(9))
            } else if line.hasPrefix("Binary files") || line.hasPrefix("GIT binary patch") {
                cur?.isBinary = true
            }
        }
        flushFile()
        return files
    }

    static func parseHunkHeader(_ line: String) -> DiffHunk? {
        // @@ -a,b +c,d @@ header
        let parts = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
        guard parts.count >= 3 else { return nil }
        func nums(_ s: Substring) -> (Int, Int) {
            let body = s.dropFirst()
            let p = body.split(separator: ",")
            let start = Int(p.first ?? "0") ?? 0
            let count = p.count > 1 ? Int(p[1]) ?? 1 : 1
            return (start, count)
        }
        let (os, oc) = nums(parts[1])
        let (ns, nc) = nums(parts[2])
        var header = ""
        if let r = line.range(of: "@@", options: [], range: line.index(line.startIndex, offsetBy: 2)..<line.endIndex) {
            header = String(line[r.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        return DiffHunk(oldStart: os, oldCount: oc, newStart: ns, newCount: nc, header: header, lines: [])
    }

    static func splitGitPaths(_ s: String) -> (String?, String?) {
        // "a/x b/y" — paths can contain spaces; split at " b/" when the halves match.
        if let r = s.range(of: " b/") {
            let a = String(s[s.startIndex..<r.lowerBound])
            let b = String(s[r.upperBound...])
            return (a.hasPrefix("a/") ? String(a.dropFirst(2)) : a, b)
        }
        return (s, s)
    }
}
