import Foundation

/// The "Repeat" part of the new-schedule and edit forms: friendly choices that turn into a schedule spec string.
public struct ScheduleDraft: Equatable, Sendable {
    public enum Repeat: String, CaseIterable, Sendable, Identifiable {
        case once = "Once", hourly = "Hourly", daily = "Daily", weekdays = "Weekdays", custom = "Custom…"
        public var id: String { rawValue }
    }

    public var repeatKind: Repeat = .once
    /// "HH:mm", local time.
    public var time = "09:00"
    /// 0 = Sunday … 6 = Saturday.
    public var days: Set<Int> = [1, 2, 3, 4, 5]
    /// Typed spec (`every 30m`, cron) that replaces the weekday picker when not empty.
    public var advanced = ""
    /// Run once when Dashy next opens if a run was missed (otherwise skip it).
    public var catchUp = false

    public init() {}

    /// Rebuild the choices from a stored spec.
    public init(spec: String, catchUp: Bool) {
        self.catchUp = catchUp
        let words = spec.trimmingCharacters(in: .whitespaces).lowercased().split(separator: " ").map(String.init)
        if words == ["hourly"] { repeatKind = .hourly; return }
        if words.count == 2, words[0] == "daily" || words[0] == "weekdays" {
            repeatKind = words[0] == "daily" ? .daily : .weekdays
            time = words[1]
            return
        }
        repeatKind = .custom
        if words.count == 5, words[2] == "*", words[3] == "*", let m = Int(words[0]), let h = Int(words[1]),
           (0..<60).contains(m), (0..<24).contains(h), let d = try? CronExpr.field(words[4], 0...7, "weekday")
        {
            time = String(format: "%02d:%02d", h, m)
            days = Set(d.map { $0 == 7 ? 0 : $0 })
        } else {
            advanced = spec
        }
    }

    /// `hour`/`minute` from `time`, if it reads as HH:mm.
    public var clock: (hour: Int, minute: Int)? {
        let p = time.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard p.count == 2, let h = Int(p[0]), let m = Int(p[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return (h, m)
    }

    private var timeText: String {
        guard let c = clock else { return time }
        return String(format: "%02d:%02d", c.hour, c.minute)
    }

    /// The spec string, or nil for a one-off run.
    public var spec: String? {
        switch repeatKind {
        case .once: return nil
        case .hourly: return "hourly"
        case .daily: return "daily \(timeText)"
        case .weekdays: return "weekdays \(timeText)"
        case .custom:
            let typed = advanced.trimmingCharacters(in: .whitespaces)
            if !typed.isEmpty { return typed }
            guard let c = clock, !days.isEmpty else { return "" }
            if days.count == 7 { return "daily \(timeText)" }
            return "\(c.minute) \(c.hour) * * \(days.sorted().map(String.init).joined(separator: ","))"
        }
    }

    /// Why the spec can't be used, or nil when it is fine (or a one-off).
    public var problem: String? {
        guard let s = spec else { return nil }
        let typed = advanced.trimmingCharacters(in: .whitespaces).isEmpty ? false : true
        let needsTime = repeatKind == .daily || repeatKind == .weekdays || (repeatKind == .custom && !typed)
        if needsTime, clock == nil { return "Enter a time like 09:00" }
        if repeatKind == .custom, !typed, days.isEmpty { return "Pick at least one day" }
        do { _ = try ScheduleSpec.parse(s) } catch { return "\(error)" }
        return nil
    }

    public func nextRun(after now: Date = Date()) -> Date? {
        guard let s = spec, problem == nil, let parsed = try? ScheduleSpec.parse(s) else { return nil }
        return parsed.next(after: now)
    }
}
