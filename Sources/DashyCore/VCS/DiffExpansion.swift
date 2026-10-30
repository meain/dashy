import Foundation

/// The unchanged lines between two hunks (or before the first, or after the last), in new-file line numbers.
public struct DiffGap: Sendable, Hashable {
    public var index: Int
    /// First hidden line; `hi` is the last, nil after the last hunk until the file's length is known.
    public var lo: Int
    public var hi: Int?
    /// Old line number minus new line number for lines in the gap.
    public var delta: Int
    public var isFirst: Bool
    public var isLast: Bool
}

/// How much of a gap is shown: lines revealed from its top (continuing the hunk above) and from its bottom (above the next hunk).
public struct GapReveal: Sendable, Hashable {
    public var top = 0
    public var bottom = 0
    public init(top: Int = 0, bottom: Int = 0) { self.top = top; self.bottom = bottom }
}

/// Expanding a diff past its hunks: which lines are hidden and which of them a reveal shows.
public enum DiffExpansion {
    /// A hunk with no lines on a side has a start that points at the line before it.
    private static func first(_ start: Int, _ count: Int) -> Int { count == 0 ? start + 1 : start }

    /// One gap before each hunk and one after the last: `hunks.count + 1` in all.
    public static func gaps(_ hunks: [DiffHunk]) -> [DiffGap] {
        var out: [DiffGap] = []
        var prevEnd = 0
        var delta = 0
        for (i, h) in hunks.enumerated() {
            let ns = first(h.newStart, h.newCount), os = first(h.oldStart, h.oldCount)
            out.append(DiffGap(index: i, lo: prevEnd + 1, hi: ns - 1, delta: os - ns, isFirst: i == 0, isLast: false))
            prevEnd = ns + h.newCount - 1
            delta = (os + h.oldCount) - (ns + h.newCount)
        }
        out.append(DiffGap(index: hunks.count, lo: prevEnd + 1, hi: nil, delta: delta, isFirst: hunks.isEmpty, isLast: true))
        return out
    }

    /// The revealed lines at the top and bottom of a gap and how many stay hidden (nil: unknown, the file isn't loaded).
    public static func visible(_ gap: DiffGap, file: [String]?, reveal: GapReveal) -> (top: [DiffLine], bottom: [DiffLine], hidden: Int?) {
        guard let hi = gap.hi ?? file?.count else { return ([], [], nil) }
        let size = max(0, hi - gap.lo + 1)
        let t = min(max(0, reveal.top), size), b = min(max(0, reveal.bottom), size - t)
        func line(_ n: Int) -> DiffLine? {
            guard let file, n >= 1, n <= file.count else { return nil }
            return DiffLine(kind: .context, text: file[n - 1], oldLine: n + gap.delta, newLine: n)
        }
        let top = t > 0 ? (gap.lo..<(gap.lo + t)).compactMap(line) : []
        let bottom = b > 0 ? ((hi - b + 1)...hi).compactMap(line) : []
        return (top, bottom, size - t - b)
    }

    /// A file's text as lines, without the empty one a trailing newline leaves.
    public static func splitLines(_ text: String) -> [String] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        return lines
    }
}
