import Foundation

/// What an agent was doing, as the Timeline tab draws it. Everything else (idle, done, error, background) is "idle".
public enum ActivityKind: String, Codable, Sendable {
    case working, needsYou, idle

    public init(_ state: AgentState) {
        switch state {
        case .needsYou: self = .needsYou
        case .working, .connecting: self = .working
        default: self = .idle
        }
    }
}

/// One state change of one agent, as a line of `activity.jsonl`.
public struct ActivityEvent: Codable, Sendable, Equatable {
    public var id: UUID
    public var title: String
    public var kind: ActivityKind
    public var at: Date
}

/// A stretch of time an agent spent working or waiting on you.
public struct ActivitySegment: Identifiable, Sendable, Equatable {
    public var agentId: UUID
    public var title: String
    public var kind: ActivityKind
    public var start: Date
    public var end: Date
    public var id: String { "\(agentId)-\(start.timeIntervalSince1970)" }
    public var duration: TimeInterval { end.timeIntervalSince(start) }
}

/// The numbers above the swimlanes.
public struct ActivityStats: Sendable, Equatable {
    public var agents = 0
    /// Time at least one agent was working.
    public var busy: TimeInterval = 0
    /// Time at least one agent was waiting on you.
    public var waited: TimeInterval = 0
    public var longestWait: TimeInterval = 0

    public init(_ segments: [ActivitySegment]) {
        agents = Set(segments.map(\.agentId)).count
        busy = Self.union(segments.filter { $0.kind == .working })
        waited = Self.union(segments.filter { $0.kind == .needsYou })
        longestWait = segments.filter { $0.kind == .needsYou }.map(\.duration).max() ?? 0
    }

    /// Length of the union of the segments, so two agents working at once count once.
    static func union(_ segments: [ActivitySegment]) -> TimeInterval {
        var total: TimeInterval = 0
        var end: Date?
        for s in segments.sorted(by: { $0.start < $1.start }) {
            if let e = end, s.start < e {
                if s.end > e { total += s.end.timeIntervalSince(e); end = s.end }
            } else {
                total += s.duration
                end = s.end
            }
        }
        return total
    }
}

/// A log of when each agent worked, waited on you or sat idle, kept for two weeks. State changes are appended to
/// `activity.jsonl` next to `state.json`; segments are replayed from them, and the agent that is in a state now
/// has an open segment that runs to the present.
public final class ActivityLog: @unchecked Sendable {
    public static let keepDays = 14

    private let file: URL?
    private let queue = DispatchQueue(label: "dashy.activity-log")
    private let lock = NSLock()
    private var events: [ActivityEvent] = []
    private var current: [UUID: ActivityKind] = [:]

    /// Loads and prunes `file`. An agent still working when the last run ended is closed at the last time seen.
    public init(file: URL?, now: Date = Date()) {
        self.file = file
        guard let file, let data = try? Data(contentsOf: file) else { return }
        let d = Self.decoder
        var loaded = data.split(separator: UInt8(ascii: "\n")).compactMap { try? d.decode(ActivityEvent.self, from: Data($0)) }
        let cutoff = now.addingTimeInterval(-Double(Self.keepDays) * 86400)
        let pruned = loaded.count
        loaded.removeAll { $0.at < cutoff }
        events = loaded
        for e in loaded { current[e.id] = e.kind }
        let last = loaded.map(\.at).max() ?? now
        for (id, k) in current where k != .idle {
            let title = loaded.last { $0.id == id }?.title ?? ""
            events.append(ActivityEvent(id: id, title: title, kind: .idle, at: last))
            current[id] = .idle
        }
        if pruned != loaded.count || events.count != loaded.count { rewrite() }
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// Note what an agent is doing; nothing is written unless it changed.
    public func record(_ id: UUID, title: String, kind: ActivityKind, at: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        // An agent seen idle for the first time has nothing to draw.
        if current[id] == nil, kind == .idle { current[id] = .idle; return }
        guard current[id] != kind else { return }
        current[id] = kind
        let e = ActivityEvent(id: id, title: title, kind: kind, at: at)
        events.append(e)
        append(e)
    }

    /// Agents that are no longer listed (archived, deleted) stop where they are.
    public func retain(only ids: Set<UUID>, at: Date = Date()) {
        lock.lock()
        let gone = current.filter { !ids.contains($0.key) && $0.value != .idle }.map(\.key)
        let titles = gone.map { id in events.last { $0.id == id }?.title ?? "" }
        lock.unlock()
        for (id, t) in zip(gone, titles) { record(id, title: t, kind: .idle, at: at) }
    }

    /// Quit: every agent is idle from now.
    public func closeAll(at: Date = Date()) { retain(only: [], at: at) }

    /// The working and waiting stretches that overlap `[since, until]`, clipped to it, oldest first.
    public func segments(since: Date, until: Date = Date()) -> [ActivitySegment] {
        lock.lock(); defer { lock.unlock() }
        var open: [UUID: ActivityEvent] = [:]
        var out: [ActivitySegment] = []
        func close(_ e: ActivityEvent, at end: Date) {
            guard e.kind != .idle else { return }
            let s = max(e.at, since), f = min(end, until)
            if f > s { out.append(ActivitySegment(agentId: e.id, title: e.title, kind: e.kind, start: s, end: f)) }
        }
        for e in events {
            if let prev = open[e.id] { close(prev, at: e.at) }
            open[e.id] = e
        }
        for e in open.values { close(e, at: until) }
        return out.sorted { $0.start < $1.start }
    }

    private func append(_ e: ActivityEvent) {
        guard let file, var encoded = try? Self.encoder.encode(e) else { return }
        encoded.append(UInt8(ascii: "\n"))
        let line = encoded
        queue.async {
            if let h = try? FileHandle(forWritingTo: file) {
                _ = try? h.seekToEnd()
                try? h.write(contentsOf: line)
                try? h.close()
            } else {
                try? line.write(to: file, options: .atomic)
            }
        }
    }

    private func rewrite() {
        guard let file else { return }
        var all = Data()
        for e in events {
            if let line = try? Self.encoder.encode(e) { all.append(line); all.append(UInt8(ascii: "\n")) }
        }
        let data = all
        queue.async { try? data.write(to: file, options: .atomic) }
    }

    /// Waits for pending writes (tests, quit).
    public func flush() { queue.sync {} }
}
