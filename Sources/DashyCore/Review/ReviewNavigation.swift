import Foundation

/// Which files or commits to go to next while reviewing. Pure, so it can be tested without a repository.
public enum ReviewOrder {
    /// The index of the next entry after `index` that isn't reviewed, wrapping round the list, or nil when every
    /// other entry is reviewed. The entry at `index` itself is never returned.
    public static func nextPending(after index: Int, reviewed: [Bool]) -> Int? {
        guard reviewed.count > 1, reviewed.indices.contains(index) else { return nil }
        for step in 1..<reviewed.count {
            let i = (index + step) % reviewed.count
            if !reviewed[i] { return i }
        }
        return nil
    }
}

/// Keyboard movement through a review's diff: hunks, lines and comment threads, as positions in list order.
/// Pure, so the order can be tested without a repository or a view.
public enum DiffNavigation {
    /// A place in the review: the file's index in the list, then the line's place within the file's hunks
    /// (`offset(hunk:line:)`).
    public struct Position: Comparable, Hashable, Sendable {
        public var file: Int
        public var offset: Int
        public init(file: Int, offset: Int) {
            self.file = file
            self.offset = offset
        }
        public static func < (a: Position, b: Position) -> Bool { (a.file, a.offset) < (b.file, b.offset) }
    }

    /// Lines per hunk the offsets leave room for.
    static let stride = 1_000_000

    /// Where line `line` of hunk `hunk` sits within its file.
    public static func offset(hunk: Int, line: Int) -> Int { hunk * stride + line }

    /// Past every line of a file: where comments on lines the diff doesn't show are placed.
    public static let endOfFile = Int.max / 2

    /// The first changed line of each hunk (the first line when a hunk has only context).
    public static func hunkStops(_ hunks: [DiffHunk]) -> [Int] {
        hunks.enumerated().compactMap { i, h in
            guard !h.lines.isEmpty else { return nil }
            return offset(hunk: i, line: h.lines.firstIndex { $0.kind != .context } ?? 0)
        }
    }

    /// The offset of the line with number `number` on the given side (old side: removed lines; new side: added
    /// and context lines), or nil when no hunk shows it.
    public static func offset(number: Int, oldSide: Bool, in hunks: [DiffHunk]) -> Int? {
        for (i, h) in hunks.enumerated() {
            if let k = h.lines.firstIndex(where: { oldSide ? ($0.kind == .removed && $0.oldLine == number) : ($0.kind != .removed && $0.newLine == number) }) {
                return offset(hunk: i, line: k)
            }
        }
        return nil
    }

    /// The offset of `line` in `hunks`, matched by its numbers and kind.
    public static func offset(of line: DiffLine, in hunks: [DiffHunk]) -> Int? {
        for (i, h) in hunks.enumerated() {
            if let k = h.lines.firstIndex(where: { $0.kind == line.kind && $0.oldLine == line.oldLine && $0.newLine == line.newLine }) {
                return offset(hunk: i, line: k)
            }
        }
        return nil
    }

    /// The line at `offset`, if there is one.
    public static func line(at offset: Int, in hunks: [DiffHunk]) -> DiffLine? {
        let h = offset / stride, l = offset % stride
        guard offset >= 0, h < hunks.count, l < hunks[h].lines.count else { return nil }
        return hunks[h].lines[l]
    }

    /// The line `delta` lines on from `line` (across hunks, within the file), clamped at the ends.
    public static func move(_ line: DiffLine, by delta: Int, in hunks: [DiffHunk]) -> DiffLine? {
        let flat = hunks.flatMap(\.lines)
        guard let i = flat.firstIndex(where: { $0.kind == line.kind && $0.oldLine == line.oldLine && $0.newLine == line.newLine }) else {
            return flat.first
        }
        return flat[min(max(i + delta, 0), flat.count - 1)]
    }

    /// The index in `stops` (sorted) to go to from here: with `current` (the index already on), the neighbour;
    /// otherwise the first stop after `from` (dir 1) or the last before it (dir -1). Nil at either end.
    public static func step(_ stops: [Position], current: Int? = nil, from: Position?, dir: Int) -> Int? {
        guard !stops.isEmpty else { return nil }
        if let c = current, stops.indices.contains(c) {
            let n = c + (dir > 0 ? 1 : -1)
            return stops.indices.contains(n) ? n : nil
        }
        guard let from else { return dir > 0 ? 0 : stops.count - 1 }
        return dir > 0 ? stops.firstIndex { $0 > from } : stops.lastIndex { $0 < from }
    }
}

/// The folded groups (repo roots) of one column.
public struct FoldSet: Sendable, Equatable {
    public private(set) var folded: Set<String>
    public init(_ folded: Set<String> = []) { self.folded = folded }

    public func contains(_ id: String) -> Bool { folded.contains(id) }

    public mutating func toggle(_ id: String) {
        if !folded.insert(id).inserted { folded.remove(id) }
    }

    public mutating func unfold(_ id: String) { folded.remove(id) }

    /// "Fold all" when anything is open, "Expand all" when everything is already folded.
    public func allFolded(_ ids: [String]) -> Bool { !ids.isEmpty && ids.allSatisfy(folded.contains) }

    public mutating func toggleAll(_ ids: [String]) {
        if allFolded(ids) { ids.forEach { folded.remove($0) } } else { ids.forEach { folded.insert($0) } }
    }
}
