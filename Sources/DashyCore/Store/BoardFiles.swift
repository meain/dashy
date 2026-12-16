import Foundation

/// The message board on disk: one JSON file per entry, so a reply or a read mark rewrites a few KB and
/// nothing reads or rewrites a file that grows with the board.
///
///     board/
///       entries/2026-11/<uuid>.json   live entries (the folder is the month the entry was first posted)
///       archive/2026-11/<uuid>.json   expired or evicted entries; never loaded, kept for digging
///
/// An entry never changes folder while live (a repost with the same key is a new entry with its own id), so its path
/// follows from the entry alone. Writes are atomic and happen in order on a private queue; the caller only
/// hands over a copy.
public final class BoardFiles: @unchecked Sendable {
    public let directory: URL
    private let queue = DispatchQueue(label: "dashy.board-files")

    public init(directory: URL) {
        self.directory = directory
    }

    var entriesDirectory: URL { directory.appendingPathComponent("entries", isDirectory: true) }
    var archiveDirectory: URL { directory.appendingPathComponent("archive", isDirectory: true) }

    private static let monthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    private static func month(_ d: Date) -> String { monthFormatter.string(from: d) }

    func url(_ id: UUID, createdAt: Date, in root: URL) -> URL {
        root.appendingPathComponent(Self.month(createdAt), isDirectory: true).appendingPathComponent("\(id.uuidString.lowercased()).json")
    }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    /// Every live entry. A file that doesn't decode is skipped and left where it is.
    public func loadAll() -> [BoardEntry] {
        let fm = FileManager.default
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        var out: [BoardEntry] = []
        let months = (try? fm.contentsOfDirectory(at: entriesDirectory, includingPropertiesForKeys: nil)) ?? []
        for m in months {
            for f in (try? fm.contentsOfDirectory(at: m, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "json" {
                guard let data = try? Data(contentsOf: f), let e = try? d.decode(BoardEntry.self, from: data) else { continue }
                out.append(e)
            }
        }
        return out
    }

    /// Create or rewrite an entry's file.
    public func write(_ e: BoardEntry) {
        let target = url(e.id, createdAt: e.createdAt, in: entriesDirectory)
        queue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let data = try? Self.encoder().encode(e) else { return }
            try? data.write(to: target, options: .atomic)
        }
    }

    /// Delete an entry for good (the user removed it, an agent retracted it, or a repost replaced it).
    public func remove(_ e: BoardEntry) {
        let target = url(e.id, createdAt: e.createdAt, in: entriesDirectory)
        queue.async { try? FileManager.default.removeItem(at: target) }
    }

    /// Move an entry out of the live folder: it expired or was evicted, but isn't deleted.
    public func archive(_ e: BoardEntry) {
        let from = url(e.id, createdAt: e.createdAt, in: entriesDirectory)
        let to = url(e.id, createdAt: e.createdAt, in: archiveDirectory)
        queue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Write the latest copy (the live file may be a write behind), then drop the live one.
            if let data = try? Self.encoder().encode(e) { try? data.write(to: to, options: .atomic) }
            try? fm.removeItem(at: from)
        }
    }

    /// Wait for queued writes (tests, app quit).
    public func flush() { queue.sync {} }
}
