import Foundation

/// A cap on what one agent may spend: dollars and working time. Whichever trips first stops the run.
/// `usd` and `minutes` are the current caps; `stepUSD` and `stepMinutes` are the allowance the user set, which a
/// message sent to a tripped agent grants again on top of what is already spent.
public struct AgentBudget: Codable, Sendable, Hashable {
    public var usd: Double?
    public var minutes: Int?
    public var stepUSD: Double?
    public var stepMinutes: Int?
    /// Set when the cap stopped the run, so it fires once per crossing. Cleared when the cap is raised or re-armed.
    public var hit: String?

    public init(usd: Double? = nil, minutes: Int? = nil) {
        self.usd = usd.flatMap { $0 > 0 ? $0 : nil }
        self.minutes = minutes.flatMap { $0 > 0 ? $0 : nil }
        stepUSD = self.usd
        stepMinutes = self.minutes
    }

    /// No limit at all: the same as having no budget.
    public var isEmpty: Bool { usd == nil && minutes == nil }

    /// Fraction of the warn threshold at which the card turns amber.
    public static let warnAt = 0.8

    public enum Limit: String, Sendable { case usd, time }
    public enum Level: Int, Sendable, Comparable {
        case ok, warn, tripped
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    public struct Reading: Sendable, Equatable {
        public var level: Level
        /// The limit with the highest fraction of its cap used, if any is set.
        public var limit: Limit?
        public var fraction: Double
    }

    public func usdFraction(spent: Double) -> Double? { usd.map { spent / $0 } }
    public func timeFraction(workSeconds: Double) -> Double? { minutes.map { workSeconds / (Double($0) * 60) } }

    /// Where the agent stands against its caps: the worse of the two limits.
    public func reading(spent: Double, workSeconds: Double) -> Reading? {
        let candidates: [(Limit, Double)] = [
            usdFraction(spent: spent).map { (Limit.usd, $0) },
            timeFraction(workSeconds: workSeconds).map { (Limit.time, $0) },
        ].compactMap { $0 }
        guard let worst = candidates.max(by: { $0.1 < $1.1 }) else { return nil }
        let level: Level = worst.1 >= 1 ? .tripped : worst.1 >= Self.warnAt ? .warn : .ok
        return Reading(level: level, limit: worst.0, fraction: worst.1)
    }

    /// The text that explains a trip: "$10.31 of $10" or "20m of 20m".
    public func hitText(spent: Double, workSeconds: Double) -> String {
        guard let r = reading(spent: spent, workSeconds: workSeconds), let limit = r.limit else { return "Budget reached" }
        switch limit {
        case .usd: return "\(Self.money(spent)) of \(Self.money(usd ?? 0))"
        case .time: return "\(Self.duration(workSeconds)) of \(Self.duration(Double(minutes ?? 0) * 60))"
        }
    }

    /// "12m", "1h 05m", "45s".
    public static func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded(.down))
        if s < 60 { return "\(s)s" }
        let m = s / 60
        if m < 60 { return "\(m)m" }
        return String(format: "%dh %02dm", m / 60, m % 60)
    }

    /// The caps after a message sent to a tripped agent: each tripped cap grows to what is spent plus the
    /// original allowance, so the agent gets a fresh allowance rather than tripping again at once.
    public mutating func rearm(spent: Double, workSeconds: Double) {
        if let u = usd, spent >= u { usd = spent + (stepUSD ?? u) }
        if let m = minutes, workSeconds >= Double(m) * 60 {
            minutes = Int((workSeconds / 60).rounded(.up)) + (stepMinutes ?? m)
        }
        hit = nil
    }
}

extension AgentBudget {
    /// "$4.72" (cents), "$10" for whole caps.
    public static func money(_ v: Double) -> String {
        v == v.rounded() ? String(format: "$%.0f", v) : String(format: "$%.2f", v)
    }
}
