import Foundation

/// A prompt Dashy starts on a timer, as a new agent each time.
public struct Schedule: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var name: String
    public var prompt: String
    public var projectPath: String
    public var isolation: Isolation
    /// The provider every run starts on, fixed when the schedule is made (`ProviderID` raw value; nil = Claude).
    public var provider: String?
    public var model: String?
    public var mode: String?
    public var effort: String?
    /// As typed: "every 30m", "daily 09:00", "weekdays 09:00" or a five-field cron expression.
    public var spec: String
    public var enabled: Bool
    /// Run once at launch when a run was missed while the app was closed. Otherwise missed runs are skipped.
    public var catchUp: Bool
    public var createdAt: Date
    /// Time up to which runs have been handled. The next run is the first match after it.
    public var cursor: Date
    public var lastRunAt: Date?
    public var lastAgentId: UUID?
    /// "started", "skipped: …" or "failed: …" (ending "(paused after N in a row)" when it paused itself).
    public var lastResult: String?
    /// What it did, oldest first (capped). Optional so older state files still load.
    public var history: [ScheduleEvent]?
    /// Timer runs that failed to start in a row since the last one that started (or the last auto-pause).
    /// At `AgentStore.schedulePauseAfter` the schedule pauses itself. Optional so older state files still load.
    public var failStreak: Int?
    /// Caps stamped on each run's agent: dollars and minutes of work. Nil means no limit.
    public var runBudgetUSD: Double?
    public var runBudgetMinutes: Int?

    public init(name: String, prompt: String, projectPath: String, spec: String, isolation: Isolation = .sameDirectory,
                model: String? = nil, mode: String? = nil, effort: String? = nil, catchUp: Bool = false, now: Date = Date(),
                provider: String? = nil)
    {
        self.provider = provider
        id = UUID()
        self.name = name
        self.prompt = prompt
        self.projectPath = projectPath
        self.spec = spec
        self.isolation = isolation
        self.model = model
        self.mode = mode
        self.effort = effort
        self.catchUp = catchUp
        enabled = true
        createdAt = now
        cursor = now
    }

    /// The budget each run starts with, if either limit is set.
    public var runBudget: AgentBudget? {
        let b = AgentBudget(usd: runBudgetUSD, minutes: runBudgetMinutes)
        return b.isEmpty ? nil : b
    }

    public var providerID: ProviderID { ProviderID.resolve(provider) }

    public func parsedSpec() throws -> ScheduleSpec { try ScheduleSpec.parse(spec) }

    /// When this schedule is next due, or nil if it is paused or the spec is invalid.
    public func nextRun() -> Date? {
        guard enabled, let s = try? parsedSpec() else { return nil }
        return s.next(after: cursor)
    }
}

public struct ScheduleError: Error, CustomStringConvertible, Sendable {
    public var description: String
    public init(_ d: String) { description = d }
}

public enum ScheduleSpec: Sendable, Equatable {
    case interval(TimeInterval)
    case cron(CronExpr)

    /// "every 30m" (s, m, h, d; at least a minute), "hourly", "daily 09:00", "weekdays 09:00", or a cron expression.
    public static func parse(_ input: String) throws -> ScheduleSpec {
        let s = input.trimmingCharacters(in: .whitespaces).lowercased()
        let words = s.split(separator: " ").map(String.init)
        guard let first = words.first else { throw ScheduleError("Empty schedule") }
        if first == "every", words.count == 2 { return .interval(try interval(words[1])) }
        if first == "hourly", words.count == 1 { return .cron(try CronExpr("0 * * * *")) }
        if first == "daily" || first == "weekdays", words.count == 2 {
            let hm = words[1].split(separator: ":")
            guard hm.count == 2, let h = Int(hm[0]), let m = Int(hm[1]), (0..<24).contains(h), (0..<60).contains(m) else {
                throw ScheduleError("Expected a time like 09:00, got \"\(words[1])\"")
            }
            return .cron(try CronExpr("\(m) \(h) * * \(first == "daily" ? "*" : "1-5")"))
        }
        if words.count == 5 { return .cron(try CronExpr(s)) }
        throw ScheduleError("Unrecognised schedule \"\(input)\". Use \"every 30m\", \"daily 09:00\", \"weekdays 09:00\" or a cron expression like \"0 9 * * 1-5\" (\"0 18 L * *\" is the last day of the month).")
    }

    static func interval(_ s: String) throws -> TimeInterval {
        guard let unit = s.last, let n = Double(s.dropLast()), n > 0 else { throw ScheduleError("Expected an interval like 30m, got \"\(s)\"") }
        let secs: Double
        switch unit {
        case "s": secs = n
        case "m": secs = n * 60
        case "h": secs = n * 3600
        case "d": secs = n * 86400
        default: throw ScheduleError("Unknown unit \"\(unit)\" in \"\(s)\" (use s, m, h or d)")
        }
        guard secs >= 60 else { throw ScheduleError("Intervals shorter than a minute aren't allowed") }
        return secs
    }

    public func next(after date: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .interval(let i): return date.addingTimeInterval(i)
        case .cron(let c): return c.next(after: date, calendar: calendar)
        }
    }
}

/// Five-field cron: minute hour day-of-month month day-of-week. Supports `*`, lists, ranges and `/step`,
/// plus `L` for the last day of the month and, in the weekday field, `5L` (last Friday) and `5#1` (first Friday).
public struct CronExpr: Sendable, Equatable {
    /// `nth` is 1...5 for the first to fifth such weekday of the month, or -1 for the last.
    struct NthWeekday: Sendable, Equatable { let weekday: Int, nth: Int }

    let minutes: Set<Int>, hours: Set<Int>, days: Set<Int>, months: Set<Int>, weekdays: Set<Int>
    let anyDay: Bool, anyWeekday: Bool
    let lastDay: Bool
    let nthWeekdays: [NthWeekday]

    public init(_ text: String) throws {
        let f = text.split(separator: " ").map(String.init)
        guard f.count == 5 else { throw ScheduleError("A cron expression has five fields: minute hour day month weekday") }
        minutes = try Self.field(f[0], 0...59, "minute")
        hours = try Self.field(f[1], 0...23, "hour")
        months = try Self.field(f[3], 1...12, "month")

        let dayParts = f[2].split(separator: ",").map(String.init)
        lastDay = dayParts.contains { $0.uppercased() == "L" }
        let plainDays = dayParts.filter { $0.uppercased() != "L" }
        days = plainDays.isEmpty ? [] : try Self.field(plainDays.joined(separator: ","), 1...31, "day")

        var nth: [NthWeekday] = []
        var plainWeekdays: [String] = []
        for part in f[4].split(separator: ",").map(String.init) {
            if let rule = try Self.nthWeekday(part) { nth.append(rule) } else { plainWeekdays.append(part) }
        }
        nthWeekdays = nth
        // 7 is also Sunday.
        weekdays = plainWeekdays.isEmpty ? [] : Set(try Self.field(plainWeekdays.joined(separator: ","), 0...7, "weekday").map { $0 == 7 ? 0 : $0 })

        anyDay = f[2].hasPrefix("*")
        anyWeekday = f[4].hasPrefix("*")
    }

    /// `5L` or `5#2`; nil when the part is not one of those forms.
    static func nthWeekday(_ part: String) throws -> NthWeekday? {
        let p = part.uppercased()
        let wd: Int, nth: Int
        if p.count == 2, p.hasSuffix("L"), let w = Int(p.dropLast()) {
            wd = w; nth = -1
        } else if let hash = p.firstIndex(of: "#") {
            guard let w = Int(p[..<hash]), let k = Int(p[p.index(after: hash)...]), (1...5).contains(k) else {
                throw ScheduleError("Bad weekday: \"\(part)\" (use for example 5#1 for the first Friday)")
            }
            wd = w; nth = k
        } else {
            return nil
        }
        guard (0...7).contains(wd) else { throw ScheduleError("weekday out of range 0-7: \"\(part)\"") }
        return NthWeekday(weekday: wd == 7 ? 0 : wd, nth: nth)
    }

    static func field(_ s: String, _ range: ClosedRange<Int>, _ name: String) throws -> Set<Int> {
        var out = Set<Int>()
        for part in s.split(separator: ",") {
            let stepSplit = part.split(separator: "/", maxSplits: 1).map(String.init)
            var step = 1
            if stepSplit.count == 2 {
                guard let st = Int(stepSplit[1]), st > 0 else { throw ScheduleError("Bad step in \(name): \"\(part)\"") }
                step = st
            }
            let base = stepSplit[0]
            var lo = range.lowerBound, hi = range.upperBound
            if base != "*" {
                let ends = base.split(separator: "-").map(String.init)
                guard ends.count <= 2, let a = Int(ends[0]) else { throw ScheduleError("Bad \(name): \"\(part)\"") }
                lo = a
                if ends.count == 2 {
                    guard let b = Int(ends[1]) else { throw ScheduleError("Bad \(name): \"\(part)\"") }
                    hi = b
                } else {
                    hi = stepSplit.count == 2 ? range.upperBound : a
                }
            }
            guard range.contains(lo), range.contains(hi), lo <= hi else { throw ScheduleError("\(name) out of range \(range.lowerBound)-\(range.upperBound): \"\(part)\"") }
            for v in stride(from: lo, through: hi, by: step) { out.insert(v) }
        }
        return out
    }

    func dayMatches(_ day: Int, _ weekday0: Int, daysInMonth: Int) -> Bool {
        let d = days.contains(day) || (lastDay && day == daysInMonth)
        let w = weekdays.contains(weekday0) || nthWeekdays.contains {
            $0.weekday == weekday0 && ($0.nth == -1 ? day + 7 > daysInMonth : (day - 1) / 7 + 1 == $0.nth)
        }
        // Like cron: when both are restricted, either may match. `L` and `#` are exact, so they combine with AND.
        if !anyDay && !anyWeekday && !lastDay && nthWeekdays.isEmpty { return d || w }
        return d && w
    }

    /// The first matching minute strictly after `date`.
    public func next(after date: Date, calendar cal: Calendar = .current) -> Date? {
        var t = cal.dateInterval(of: .minute, for: date)?.start ?? date
        t = cal.date(byAdding: .minute, value: 1, to: t) ?? t
        let limit = cal.date(byAdding: .year, value: 5, to: t) ?? t
        while t < limit {
            let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: t)
            guard let mo = c.month, let d = c.day, let h = c.hour, let mi = c.minute, let wd = c.weekday else { return nil }
            if !months.contains(mo) {
                guard let first = cal.date(from: DateComponents(year: c.year, month: mo + 1, day: 1)) else { return nil }
                t = first
                continue
            }
            let daysInMonth = cal.range(of: .day, in: .month, for: t)?.count ?? 31
            if !dayMatches(d, wd - 1, daysInMonth: daysInMonth) {
                t = cal.startOfDay(for: cal.date(byAdding: .day, value: 1, to: t) ?? t)
                continue
            }
            if !hours.contains(h) {
                t = cal.date(bySetting: .minute, value: 0, of: cal.date(byAdding: .hour, value: 1, to: t) ?? t) ?? t
                continue
            }
            if !minutes.contains(mi) {
                t = cal.date(byAdding: .minute, value: 1, to: t) ?? t
                continue
            }
            return t
        }
        return nil
    }
}

/// One thing a schedule did, for its history: it started an agent, skipped a run, or failed to start.
public struct ScheduleEvent: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable { case started, skipped, failed }
    public var date: Date
    public var kind: Kind
    public var agentId: UUID?
    public var note: String?
    /// How a started run ended, written when its turn ends and again when it is archived. The fields below are
    /// optional so older state files still load; events from before them have no outcome.
    public var outcome: Outcome?
    /// When the run's last turn ended (or when it was archived mid-turn).
    public var endedAt: Date?
    public var cost: Double?
    /// The run asked for an answer or approval at some point, even if it went on to finish.
    public var askedYou: Bool?
    public var id: String { "\(date.timeIntervalSince1970)-\(kind.rawValue)" }

    public enum Outcome: String, Codable, Sendable {
        case done, error, needsYou, stopped, budget

        public var label: String {
            switch self {
            case .done: return "Done"
            case .error: return "Error"
            case .needsYou: return "Needed you"
            case .stopped: return "Stopped"
            case .budget: return "Budget"
            }
        }
    }

    /// From the start of the run to `endedAt`.
    public var duration: TimeInterval? { endedAt.map { max(0, $0.timeIntervalSince(date)) } }

    public init(date: Date, kind: Kind, agentId: UUID? = nil, note: String? = nil) {
        self.date = date
        self.kind = kind
        self.agentId = agentId
        self.note = note
    }
}

extension Schedule {
    public var events: [ScheduleEvent] { history ?? [] }

    public mutating func log(_ kind: ScheduleEvent.Kind, at date: Date, agent: UUID? = nil, note: String? = nil) {
        var h = history ?? []
        h.append(ScheduleEvent(date: date, kind: kind, agentId: agent, note: note))
        if h.count > 60 { h.removeFirst(h.count - 60) }
        history = h
    }

    /// Write how the run of `agent` ended onto its `started` event. `endedAt` nil keeps the end already
    /// recorded (archiving long after the turn ended doesn't stretch the duration), or uses `now` if none was.
    /// Returns false when this schedule has no started event for that agent.
    @discardableResult
    public mutating func recordOutcome(agent: UUID, outcome: ScheduleEvent.Outcome, cost: Double?, endedAt: Date?,
                                       now: Date = Date()) -> Bool
    {
        guard var h = history, let i = h.lastIndex(where: { $0.kind == .started && $0.agentId == agent }) else { return false }
        h[i].outcome = outcome
        if let cost { h[i].cost = cost }
        h[i].endedAt = endedAt ?? h[i].endedAt ?? now
        if outcome == .needsYou { h[i].askedYou = true }
        history = h
        return true
    }

    /// Note that the run of `agent` asked for an answer or approval.
    public mutating func noteAskedYou(agent: UUID) {
        guard var h = history, let i = h.lastIndex(where: { $0.kind == .started && $0.agentId == agent }),
              h[i].askedYou != true else { return }
        h[i].askedYou = true
        history = h
    }
}
