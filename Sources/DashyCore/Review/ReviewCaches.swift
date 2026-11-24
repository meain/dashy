import Foundation

/// Fingerprints of a repo's loaded diffs (`FileMark.fingerprint` per file), computed once when a diff is stored
/// rather than on every read. Keyed like the diffs (one key per commit version).
public struct DiffFingerprints: Sendable {
    private var prints: [String: [String]] = [:]
    /// How many files have been hashed, for tests.
    public private(set) var hashed = 0

    public init() {}

    /// Brings the cache in line with the diffs after they changed from `old` to `new`: keys that went away are
    /// dropped, keys whose files changed (or are new) are hashed again. Unchanged arrays share storage, so the
    /// comparison is a pointer check for them.
    public mutating func update(old: [String: [FileDiff]], new: [String: [FileDiff]]) {
        for k in prints.keys where new[k] == nil { prints[k] = nil }
        for (k, files) in new where prints[k] == nil || old[k] != files {
            prints[k] = files.map(FileMark.fingerprint)
            hashed += files.count
        }
    }

    /// The fingerprints of the files stored under `key`, in the same order; nil when nothing is stored there.
    public func prints(_ key: String) -> [String]? { prints[key] }
}

/// File marks looked up by agent, repo, change and path instead of a scan of every mark of every agent.
/// The last mark wins, like `fileMarks.last { ... }`.
public struct FileMarkIndex: Sendable {
    struct Key: Hashable {
        var agent: UUID
        var repoRoot: String
        var change: String
        var path: String
    }

    private var byKey: [Key: FileMark] = [:]

    public init(_ marks: [FileMark]) {
        byKey.reserveCapacity(marks.count)
        for m in marks { byKey[Key(agent: m.agentId, repoRoot: m.repoRoot, change: m.change, path: m.path)] = m }
    }

    public func mark(agent: UUID, repoRoot: String, change: String, path: String) -> FileMark? {
        byKey[Key(agent: agent, repoRoot: repoRoot, change: change, path: path)]
    }
}

public enum ReviewFolding {
    /// Files changing more lines than this start folded behind a "Large diff" row, like generated files.
    public static let largeDiffLines = 1_500

    public static func isLarge(_ f: FileDiff) -> Bool { f.changedLines > largeDiffLines }
}
