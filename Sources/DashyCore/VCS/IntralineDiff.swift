import Foundation

/// Word-level changes inside a hunk: each run of removed lines followed by a run of added lines is paired line by
/// line, and the tokens that differ within a pair are marked. Pairs that share too little, or are too long to
/// compare cheaply, get no marks (the whole-line tint says enough).
public enum IntralineDiff {
    /// Line index in the hunk → the changed stretches of that line, as UTF-16 offsets into `untab(text)` (the text
    /// the diff rows draw). Lines without marks are absent.
    public typealias Marks = [Int: [Range<Int>]]

    /// Pairs with a longer line (UTF-16 units) are not compared.
    public static let maxLineLength = 1_000
    /// Pairs with more tokens on either side are not compared (the token LCS is quadratic).
    public static let maxTokens = 300
    /// Share of characters (both sides) that must be unchanged for the marks to be worth showing.
    public static let minSimilarity = 0.4

    /// The marks for one hunk's lines.
    public static func marks(_ lines: [DiffLine]) -> Marks {
        var out: Marks = [:]
        var i = 0
        while i < lines.count {
            guard lines[i].kind == .removed else { i += 1; continue }
            let removedStart = i
            while i < lines.count, lines[i].kind == .removed { i += 1 }
            let addedStart = i
            while i < lines.count, lines[i].kind == .added { i += 1 }
            let pairs = min(addedStart - removedStart, i - addedStart)
            for k in 0..<pairs {
                let r = removedStart + k, a = addedStart + k
                guard let (old, new) = pair(lines[r].text, lines[a].text) else { continue }
                if !old.isEmpty { out[r] = old }
                if !new.isEmpty { out[a] = new }
            }
        }
        return out
    }

    /// The changed stretches of `old` and `new` (offsets into their untabbed text), or nil when the lines are
    /// identical, too different or too long.
    public static func pair(_ old: String, _ new: String) -> (old: [Range<Int>], new: [Range<Int>])? {
        let a = Array(untab(old).utf16), b = Array(untab(new).utf16)
        guard a != b, !a.isEmpty, !b.isEmpty, a.count <= maxLineLength, b.count <= maxLineLength else { return nil }
        let ta = tokens(a), tb = tokens(b)
        guard ta.count <= maxTokens, tb.count <= maxTokens else { return nil }
        // Tokens compared as small integers.
        var ids: [ArraySlice<UInt16>: Int] = [:]
        func id(_ s: ArraySlice<UInt16>) -> Int {
            if let v = ids[s] { return v }
            let v = ids.count
            ids[s] = v
            return v
        }
        let ia = ta.map { id(a[$0]) }, ib = tb.map { id(b[$0]) }
        let (ma, mb) = lcs(ia, ib)
        var kept = 0
        for (i, r) in ta.enumerated() where ma[i] { kept += r.count }
        for (i, r) in tb.enumerated() where mb[i] { kept += r.count }
        guard Double(kept) / Double(a.count + b.count) >= minSimilarity else { return nil }
        return (ranges(ta, ma, a), ranges(tb, mb, b))
    }

    /// Tabs as four spaces, like the highlighter draws them.
    public static func untab(_ s: String) -> String {
        s.contains("\t") ? s.replacingOccurrences(of: "\t", with: "    ") : s
    }

    /// Words (letters, digits, `_`, anything non-ASCII), runs of spaces, and single punctuation characters.
    static func tokens(_ u: [UInt16]) -> [Range<Int>] {
        enum Class { case word, space, punct }
        func cls(_ c: UInt16) -> Class {
            if c == 32 || c == 9 { return .space }
            if c >= 128 || (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 { return .word }
            return .punct
        }
        var out: [Range<Int>] = []
        var i = 0
        while i < u.count {
            let k = cls(u[i])
            var j = i + 1
            if k != .punct { while j < u.count, cls(u[j]) == k { j += 1 } }
            out.append(i..<j)
            i = j
        }
        return out
    }

    /// Which tokens of each side are part of a longest common subsequence.
    static func lcs(_ a: [Int], _ b: [Int]) -> ([Bool], [Bool]) {
        let n = a.count, m = b.count
        // Suffix lengths, row-major (n+1) x (m+1).
        var t = [UInt16](repeating: 0, count: (n + 1) * (m + 1))
        let w = m + 1
        if n > 0, m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    t[i * w + j] = a[i] == b[j] ? t[(i + 1) * w + j + 1] + 1 : max(t[(i + 1) * w + j], t[i * w + j + 1])
                }
            }
        }
        var ma = [Bool](repeating: false, count: n), mb = [Bool](repeating: false, count: m)
        var i = 0, j = 0
        while i < n, j < m {
            if a[i] == b[j] { ma[i] = true; mb[j] = true; i += 1; j += 1 }
            else if t[(i + 1) * w + j] >= t[i * w + j + 1] { i += 1 }
            else { j += 1 }
        }
        return (ma, mb)
    }

    /// The unmatched tokens as merged stretches. A run of spaces between two changed tokens joins them, so a
    /// changed phrase reads as one mark rather than several.
    static func ranges(_ toks: [Range<Int>], _ matched: [Bool], _ u: [UInt16]) -> [Range<Int>] {
        var changed = matched.map { !$0 }
        if toks.count > 2 {
            for k in 1..<(toks.count - 1) where !changed[k] && changed[k - 1] && changed[k + 1] && u[toks[k].lowerBound] == 32 {
                changed[k] = true
            }
        }
        var out: [Range<Int>] = []
        for (k, r) in toks.enumerated() where changed[k] {
            if let last = out.last, last.upperBound == r.lowerBound {
                out[out.count - 1] = last.lowerBound..<r.upperBound
            } else {
                out.append(r)
            }
        }
        // Spaces at the edges of a mark with other text in it are noise (which space the LCS kept is arbitrary).
        return out.map { r in
            var lo = r.lowerBound, hi = r.upperBound
            while lo < hi, u[lo] == 32 { lo += 1 }
            while hi > lo, u[hi - 1] == 32 { hi -= 1 }
            return lo < hi ? lo..<hi : r
        }
    }
}
