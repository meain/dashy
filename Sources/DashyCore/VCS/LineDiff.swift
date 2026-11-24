import Foundation

public struct DiffLine: Sendable, Hashable {
    public enum Kind: Sendable, Hashable { case context, added, removed }
    public var kind: Kind
    public var text: String
    /// 1-based line numbers in the old/new file (nil for the side the line doesn't exist on).
    public var oldLine: Int?
    public var newLine: Int?

    public init(kind: Kind, text: String, oldLine: Int?, newLine: Int?) {
        self.kind = kind
        self.text = text
        self.oldLine = oldLine
        self.newLine = newLine
    }
}

public struct DiffHunk: Sendable, Hashable, Identifiable {
    public var oldStart: Int
    public var oldCount: Int
    public var newStart: Int
    public var newCount: Int
    public var header: String
    public var lines: [DiffLine]
    public var id: String { "\(oldStart),\(newStart)" }

    public init(oldStart: Int, oldCount: Int, newStart: Int, newCount: Int, header: String = "", lines: [DiffLine]) {
        self.oldStart = oldStart
        self.oldCount = oldCount
        self.newStart = newStart
        self.newCount = newCount
        self.header = header
        self.lines = lines
    }

    public var title: String {
        "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@" + (header.isEmpty ? "" : " \(header)")
    }
}

/// Line-based diff (Myers O(ND)) used for ACP `diff` content, which carries full old/new text.
public enum LineDiff {
    public static func lines(_ s: String) -> [String] {
        if s.isEmpty { return [] }
        var l = s.components(separatedBy: "\n")
        if l.last == "" { l.removeLast() }
        return l
    }

    /// Full edit script between two texts.
    public static func diff(old: String?, new: String) -> [DiffLine] {
        diff(lines(old ?? ""), lines(new))
    }

    public static func diff(_ a: [String], _ b: [String]) -> [DiffLine] {
        let n = a.count, m = b.count
        if n == 0 { return b.enumerated().map { DiffLine(kind: .added, text: $0.element, oldLine: nil, newLine: $0.offset + 1) } }
        if m == 0 { return a.enumerated().map { DiffLine(kind: .removed, text: $0.element, oldLine: $0.offset + 1, newLine: nil) } }

        // Trim common prefix/suffix so big files with small edits stay cheap.
        var pre = 0
        while pre < n, pre < m, a[pre] == b[pre] { pre += 1 }
        var suf = 0
        while suf < n - pre, suf < m - pre, a[n - 1 - suf] == b[m - 1 - suf] { suf += 1 }
        let a2 = Array(a[pre..<(n - suf)]), b2 = Array(b[pre..<(m - suf)])

        var out: [DiffLine] = []
        for i in 0..<pre { out.append(DiffLine(kind: .context, text: a[i], oldLine: i + 1, newLine: i + 1)) }
        for op in myers(a2, b2) {
            switch op {
            case .equal(let i, let j): out.append(DiffLine(kind: .context, text: a2[i], oldLine: pre + i + 1, newLine: pre + j + 1))
            case .delete(let i): out.append(DiffLine(kind: .removed, text: a2[i], oldLine: pre + i + 1, newLine: nil))
            case .insert(let j): out.append(DiffLine(kind: .added, text: b2[j], oldLine: nil, newLine: pre + j + 1))
            }
        }
        for k in 0..<suf {
            let i = n - suf + k, j = m - suf + k
            out.append(DiffLine(kind: .context, text: a[i], oldLine: i + 1, newLine: j + 1))
        }
        return out
    }

    enum Op { case equal(Int, Int), delete(Int), insert(Int) }

    /// Above this many edits the texts are treated as unrelated: everything old is removed and everything new
    /// added. Keeps the work (O((N+M)·D)) and the trace (O(D²)) bounded for large rewrites.
    static let maxEdits = 2_000

    static func myers(_ a: [String], _ b: [String], maxEdits: Int = LineDiff.maxEdits) -> [Op] {
        let n = a.count, m = b.count
        if n == 0 { return (0..<m).map { .insert($0) } }
        if m == 0 { return (0..<n).map { .delete($0) } }
        let max = n + m
        var v = [Int](repeating: 0, count: 2 * max + 2)
        // trace[d] holds V as it was before step d, only for the diagonals step d can read: k in -(d+1)...(d+1).
        var trace: [(lower: Int, v: [Int])] = []
        var found = false
        outer: for d in 0...Swift.min(max, maxEdits) {
            let lower = Swift.max(0, max - d - 1), upper = Swift.min(v.count - 1, max + d + 1)
            trace.append((lower, Array(v[lower...upper])))
            for k in stride(from: -d, through: d, by: 2) {
                let idx = k + max
                var x: Int
                if k == -d || (k != d && v[idx - 1] < v[idx + 1]) { x = v[idx + 1] } else { x = v[idx - 1] + 1 }
                var y = x - k
                while x < n, y < m, a[x] == b[y] { x += 1; y += 1 }
                v[idx] = x
                if x >= n, y >= m { found = true; break outer }
            }
        }
        guard found else { return (0..<n).map { .delete($0) } + (0..<m).map { .insert($0) } }
        // Backtrack.
        var ops: [Op] = []
        var x = n, y = m
        for d in stride(from: trace.count - 1, through: 0, by: -1) {
            let slice = trace[d]
            func vv(_ k: Int) -> Int { slice.v[k + max - slice.lower] }
            let k = x - y
            let prevK: Int
            if k == -d || (k != d && vv(k - 1) < vv(k + 1)) { prevK = k + 1 } else { prevK = k - 1 }
            let prevX = vv(prevK)
            let prevY = prevX - prevK
            while x > prevX, y > prevY { x -= 1; y -= 1; ops.append(.equal(x, y)) }
            if d > 0 {
                if x == prevX { y -= 1; ops.append(.insert(y)) } else { x -= 1; ops.append(.delete(x)) }
            }
        }
        while x > 0, y > 0 { x -= 1; y -= 1; ops.append(.equal(x, y)) }
        return ops.reversed()
    }

    /// Group an edit script into hunks with `context` lines around changes.
    public static func hunks(_ lines: [DiffLine], context: Int = 3) -> [DiffHunk] {
        let changed = lines.indices.filter { lines[$0].kind != .context }
        guard !changed.isEmpty else { return [] }
        var ranges: [ClosedRange<Int>] = []
        for i in changed {
            let r = max(0, i - context)...min(lines.count - 1, i + context)
            if let last = ranges.last, r.lowerBound <= last.upperBound + 1 {
                ranges[ranges.count - 1] = last.lowerBound...max(last.upperBound, r.upperBound)
            } else {
                ranges.append(r)
            }
        }
        return ranges.map { r in
            let slice = Array(lines[r])
            let oldStart = slice.first { $0.oldLine != nil }?.oldLine ?? 0
            let newStart = slice.first { $0.newLine != nil }?.newLine ?? 0
            return DiffHunk(oldStart: oldStart, oldCount: slice.filter { $0.kind != .added }.count,
                            newStart: newStart, newCount: slice.filter { $0.kind != .removed }.count, lines: slice)
        }
    }

    public static func stats(_ lines: [DiffLine]) -> (added: Int, removed: Int) {
        var a = 0, r = 0
        for l in lines {
            if l.kind == .added { a += 1 } else if l.kind == .removed { r += 1 }
        }
        return (a, r)
    }
}
