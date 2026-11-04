import Foundation

/// Numbers for the Session tab that come from Claude Code's own log (the adapter doesn't report them).
public struct LogStats: Sendable, Equatable {
    public var inputTokens = 0
    public var outputTokens = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    public var thinkingSeconds = 0
    public var speed: String?
    public var serviceTier: String?
    /// Claude Code's version, from the newest line that has one.
    public var version: String?
    /// Skills the log attributes turns to, with how often.
    public var skills: [String: Int] = [:]
    /// Context size (input plus cache) after each response, thinned to at most `maxPoints` values.
    public var context: [Int] = []

    public static let maxPoints = 24

    public init() {}

    /// Share of input served from the prompt cache, 0 to 1.
    public var cacheHit: Double? {
        let total = inputTokens + cacheRead + cacheWrite
        return total > 0 ? Double(cacheRead) / Double(total) : nil
    }

    public var isEmpty: Bool { self == LogStats() }
}

public enum SessionStatsReader {
    /// Reads a session log. Responses are written as several lines sharing one message id, so usage is
    /// counted once per id (the last line has the final numbers).
    public static func read(_ url: URL) -> LogStats {
        guard let data = try? Data(contentsOf: url) else { return LogStats() }
        var stats = LogStats()
        var usageByMessage: [String: [String: Int]] = [:]
        var order: [String] = []
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            if let v = obj["version"] as? String { stats.version = v }
            if let ms = obj["thinkingDurationMs"] as? Int { stats.thinkingSeconds += ms / 1000 }
            if let s = obj["attributionSkill"] as? String, !s.isEmpty { stats.skills[s, default: 0] += 1 }
            guard obj["type"] as? String == "assistant", let message = obj["message"] as? [String: Any],
                  let usage = message["usage"] as? [String: Any] else { continue }
            let id = (message["id"] as? String) ?? (obj["uuid"] as? String) ?? UUID().uuidString
            if usageByMessage[id] == nil { order.append(id) }
            usageByMessage[id] = [
                "in": usage["input_tokens"] as? Int ?? 0,
                "out": usage["output_tokens"] as? Int ?? 0,
                "read": usage["cache_read_input_tokens"] as? Int ?? 0,
                "write": usage["cache_creation_input_tokens"] as? Int ?? 0,
            ]
            if let s = usage["speed"] as? String { stats.speed = s }
            if let t = usage["service_tier"] as? String { stats.serviceTier = t }
        }
        var context: [Int] = []
        for id in order {
            guard let u = usageByMessage[id] else { continue }
            stats.inputTokens += u["in"] ?? 0
            stats.outputTokens += u["out"] ?? 0
            stats.cacheRead += u["read"] ?? 0
            stats.cacheWrite += u["write"] ?? 0
            context.append((u["in"] ?? 0) + (u["read"] ?? 0) + (u["write"] ?? 0))
        }
        stats.context = thin(context, to: LogStats.maxPoints)
        return stats
    }

    /// At most `n` values, the last of each bucket, so a trend keeps its shape.
    static func thin(_ values: [Int], to n: Int) -> [Int] {
        guard values.count > n else { return values }
        return (1...n).map { values[min(values.count - 1, $0 * values.count / n - 1)] }
    }
}

/// What the agent's tool calls add up to.
public struct ToolStats: Sendable, Equatable {
    public var byKind: [(kind: ToolKind, count: Int)] = []
    public var failed = 0
    /// The longest finished calls, longest first.
    public var slowest: [(title: String, seconds: Double)] = []
    /// Calls to MCP tools, per server.
    public var mcp: [(server: String, count: Int)] = []
    public var skills: [String: Int] = [:]
    public var total = 0

    public init() {}

    public static func == (a: ToolStats, b: ToolStats) -> Bool {
        a.failed == b.failed && a.total == b.total && a.byKind.map(\.count) == b.byKind.map(\.count)
            && a.slowest.map(\.seconds) == b.slowest.map(\.seconds) && a.mcp.map(\.count) == b.mcp.map(\.count)
            && a.skills == b.skills
    }

    public static func scan(_ tools: [ToolCallState]) -> ToolStats {
        var s = ToolStats()
        var kinds: [ToolKind: Int] = [:]
        var servers: [String: Int] = [:]
        var timed: [(String, Double)] = []
        for t in tools {
            s.total += 1
            kinds[t.kind, default: 0] += 1
            if t.status == .failed { s.failed += 1 }
            if let end = t.finishedAt { timed.append((t.title, end.timeIntervalSince(t.startedAt))) }
            if let name = t.toolName {
                if name.hasPrefix("mcp__") {
                    let parts = name.split(separator: "_", omittingEmptySubsequences: true)
                    if parts.count >= 2 { servers[String(parts[1]), default: 0] += 1 }
                } else if name == "Skill", let skill = t.rawInput?["skill"]?.stringValue {
                    s.skills[skill, default: 0] += 1
                }
            }
        }
        let order: [ToolKind] = [.read, .edit, .search, .execute, .fetch, .delete, .move, .think, .switchMode, .other]
        s.byKind = order.compactMap { k in kinds[k].map { (k, $0) } }
        s.slowest = timed.sorted { $0.1 > $1.1 }.prefix(3).map { (title: $0.0, seconds: $0.1) }
        s.mcp = servers.sorted { $0.value > $1.value }.map { (server: $0.key, count: $0.value) }
        return s
    }
}
