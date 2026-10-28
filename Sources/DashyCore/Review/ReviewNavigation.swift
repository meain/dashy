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
