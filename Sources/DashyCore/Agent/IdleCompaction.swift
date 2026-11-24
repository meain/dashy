import Foundation

/// When to compact an idle agent: shortly before its prompt cache expires, so the next message reads a
/// short summary instead of rewriting the whole history. The timing and the skip rules follow what Claude
/// Code does in its own terminal (the adapter never runs that), see `docs/agents/sessions-and-vcs.md`.
public enum IdleCompaction {
    public struct Config: Sendable, Equatable {
        public var enabled: Bool
        /// Context size, in tokens, an agent must have reached.
        public var minTokens: Int
        /// Show the countdown on the card in the last `countdownWindow` before it fires.
        public var countdown: Bool

        public init(enabled: Bool, minTokens: Int, countdown: Bool) {
            self.enabled = enabled
            self.minTokens = minTokens
            self.countdown = countdown
        }

        public static let off = Config(enabled: false, minTokens: 100_000, countdown: false)
    }

    /// The 1-hour prompt cache. Agents on the 5-minute cache never qualify: the window is too short for a
    /// compaction to pay off.
    public static let oneHour: TimeInterval = 3600
    /// Fire at this share of the cache lifetime: 54 minutes of the 60.
    public static let fireFraction = 0.9
    /// How late the check may run. A Mac that slept through the window has no cache left to read, so
    /// compacting then would pay for the whole history uncached.
    public static let lateness: TimeInterval = 120
    /// The card shows a countdown this long before it fires.
    public static let countdownWindow: TimeInterval = 600

    public enum Skip: String, Sendable {
        case disabled, optedOut, notRunning, busy, notOneHour, small, lapsed, alreadyTried
    }

    public enum Verdict: Equatable, Sendable {
        case fire
        case wait(until: Date)
        case skip(Skip)
    }

    public static func fireDate(lastRequest: Date, ttl: TimeInterval) -> Date {
        lastRequest.addingTimeInterval(ttl * fireFraction)
    }

    /// What to do with an agent now. `ready` is `canCompactNow` and no subagents or background tasks running:
    /// an agent with background work counts as active, even if skipping costs a cache bust.
    public static func verdict(now: Date, lastRequestAt: Date?, ttl: TimeInterval?, contextUsed: Int?, config: Config,
                               optedOut: Bool, ready: Bool, attemptedFor: Date?) -> Verdict
    {
        guard config.enabled else { return .skip(.disabled) }
        guard !optedOut else { return .skip(.optedOut) }
        guard let lastRequestAt else { return .skip(.notRunning) }
        guard ready else { return .skip(.busy) }
        guard ttl == oneHour else { return .skip(.notOneHour) }
        guard (contextUsed ?? 0) >= config.minTokens else { return .skip(.small) }
        let fire = fireDate(lastRequest: lastRequestAt, ttl: oneHour)
        if now < fire { return .wait(until: fire) }
        if now > fire.addingTimeInterval(lateness) { return .skip(.lapsed) }
        if attemptedFor == lastRequestAt { return .skip(.alreadyTried) }
        return .fire
    }
}

extension AgentSession {
    /// The agent's place in the idle-compaction schedule right now.
    @MainActor
    public func idleCompactionVerdict(now: Date = Date()) -> IdleCompaction.Verdict {
        IdleCompaction.verdict(now: now, lastRequestAt: lastRequestAt, ttl: cacheTTL, contextUsed: usage?.used,
                               config: idleCompactionConfig(), optedOut: record.noIdleCompaction == true,
                               ready: canCompactNow && !hasBackgroundWork, attemptedFor: idleAttemptFor)
    }

    /// When the agent will be compacted, or nil when it won't be (off, too small, busy, on the short cache).
    @MainActor
    public var idleCompactionAt: Date? {
        switch idleCompactionVerdict() {
        case .wait(let d): return d
        case .fire: return Date()
        case .skip: return nil
        }
    }
}

/// What Claude Code's log says about the prompt cache of a session.
public struct CacheClock: Sendable, Equatable {
    /// When the last response was logged.
    public var lastRequestAt: Date?
    /// The lifetime the newest cache write asked for: 3600 or 300.
    public var ttl: TimeInterval?

    public init(lastRequestAt: Date? = nil, ttl: TimeInterval? = nil) {
        self.lastRequestAt = lastRequestAt
        self.ttl = ttl
    }
}

extension SessionLog {
    /// The cache lifetime in use and the time of the last response, read from the end of the session log.
    /// A response that only read the cache says nothing about the lifetime, so the newest one that wrote
    /// to it decides.
    public static func cacheClock(sessionId: String, cwd: String, tailBytes: Int = 1_000_000) -> CacheClock? {
        guard let url = file(sessionId: sessionId, cwd: cwd), let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd() else { return nil }
        let iso = ISO8601DateFormatter.acp
        var clock = CacheClock()
        // Newest first; the first line of a partial tail may be cut off, and fails to parse.
        for raw in data.split(separator: 0x0A, omittingEmptySubsequences: true).reversed() {
            guard let v = try? JSONValue.parse(Data(raw)), v["type"]?.stringValue == "assistant",
                  v["isSidechain"]?.boolValue != true, let usage = v["message"]?["usage"]
            else { continue }
            if clock.lastRequestAt == nil, let ts = v["timestamp"]?.stringValue { clock.lastRequestAt = iso.date(from: ts) }
            if clock.ttl == nil, let c = usage["cache_creation"] {
                if (c["ephemeral_1h_input_tokens"]?.intValue ?? 0) > 0 { clock.ttl = IdleCompaction.oneHour }
                else if (c["ephemeral_5m_input_tokens"]?.intValue ?? 0) > 0 { clock.ttl = 300 }
            }
            if clock.lastRequestAt != nil, clock.ttl != nil { break }
        }
        return clock.lastRequestAt == nil && clock.ttl == nil ? nil : clock
    }
}
