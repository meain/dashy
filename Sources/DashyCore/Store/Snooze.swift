import Foundation

/// How long to hide an agent from Agents.
public enum SnoozeUntil: Equatable, Sendable {
    /// Until the agent next needs you or finishes a turn.
    case nextMessage
    /// Until the agent finishes its turn; permission requests don't wake it.
    case done
    case date(Date)

    /// 9:00 tomorrow.
    public static func tomorrow(from now: Date = Date(), calendar: Calendar = .current) -> Date {
        let next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(86400)
        return at9(next, calendar)
    }

    /// 9:00 on the Monday after today (a Monday snoozes to the following one).
    public static func nextMonday(from now: Date = Date(), calendar: Calendar = .current) -> Date {
        let weekday = calendar.component(.weekday, from: now)
        let ahead = (9 - weekday) % 7 == 0 ? 7 : (9 - weekday) % 7
        let day = calendar.date(byAdding: .day, value: ahead, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(7 * 86400)
        return at9(day, calendar)
    }

    private static func at9(_ day: Date, _ calendar: Calendar) -> Date {
        calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
    }
}

extension AgentStore {
    /// The topmost agent of a subagent: requests from subagents belong to the card the user sees.
    static func top(of s: AgentSession) -> AgentSession {
        var t = s
        while let p = t.parent { t = p }
        return t
    }

    public var snoozed: [AgentSession] {
        agents.filter { $0.record.isSnoozed && !$0.isSubagent }
            .sorted {
                switch ($0.record.snoozedUntil, $1.record.snoozedUntil) {
                case let (a?, b?): return a < b
                case (nil, _?): return true
                default: return false
                }
            }
    }

    /// Agents shown in the Agents tab.
    public var unsnoozed: [AgentSession] { agents.filter { !$0.record.isSnoozed } }

    public func snooze(_ id: UUID, until: SnoozeUntil) {
        guard let i = agents.firstIndex(where: { $0.id == id }), !agents[i].isSubagent else { return }
        let s = agents[i]
        switch until {
        case .nextMessage: s.record.snoozedUntil = nil; s.record.snoozedUntilMessage = true; s.record.snoozedUntilDone = nil
        case .done: s.record.snoozedUntil = nil; s.record.snoozedUntilMessage = nil; s.record.snoozedUntilDone = true
        case .date(let d): s.record.snoozedUntil = d; s.record.snoozedUntilMessage = nil; s.record.snoozedUntilDone = nil
        }
        // The card that takes its place, as archiving does.
        if selectedId == id {
            let rest = agents.filter { !$0.record.isSnoozed }
            selectedId = rest.isEmpty ? nil : rest[min(i, rest.count - 1)].id
        }
        save()
        // The watcher sleeps until the earliest snooze ends; this one may end sooner.
        if snoozeTask != nil, case .date = until { startSnoozeWatcher() }
    }

    public func unsnooze(_ id: UUID) { wake(id) }

    /// `onlyIfUntilMessage`: a turn ended, so wake the message and done snoozes, not timed ones.
    /// `forRequest`: a permission request or question, which a done snooze ignores.
    func wake(_ id: UUID, onlyIfUntilMessage: Bool = false, forRequest: Bool = false) {
        guard let s = agents.first(where: { $0.id == id }), s.record.isSnoozed else { return }
        if onlyIfUntilMessage && s.record.snoozedUntilMessage != true && s.record.snoozedUntilDone != true { return }
        if forRequest && s.record.snoozedUntilDone == true { return }
        s.record.snoozedUntil = nil
        s.record.snoozedUntilMessage = nil
        s.record.snoozedUntilDone = nil
        save()
    }

    /// Wake every agent whose time has come. Returns them, for tests.
    @discardableResult
    public func wakeDue(now: Date = Date()) -> [AgentSession] {
        let due = agents.filter { ($0.record.snoozedUntil ?? .distantFuture) <= now }
        for s in due { wake(s.id) }
        return due
    }

    /// Check once right away, so snoozes that ran out while Dashy was closed end at launch, then sleep until the
    /// next snooze runs out (at most `snoozeRecheck`, so a clock change or a missed restart can't strand one).
    /// `snooze` restarts it, so a new, earlier time is seen.
    public func startSnoozeWatcher() {
        snoozeTask?.cancel()
        wakeDue()
        startDuePlanned()
        snoozeTask = Task { [weak self] in
            while !Task.isCancelled {
                let wait = self?.nextSnoozeWait() ?? AgentStore.snoozeRecheck
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                self?.wakeDue()
                self?.startDuePlanned()
            }
        }
    }

    static let snoozeRecheck: TimeInterval = 5 * 60

    /// Seconds until the next timed snooze runs out, between 1 and `snoozeRecheck`.
    func nextSnoozeWait(now: Date = Date()) -> TimeInterval {
        guard let next = (agents.compactMap(\.record.snoozedUntil) + [nextPlannedStart()].compactMap { $0 }).min() else { return Self.snoozeRecheck }
        return min(max(1, next.timeIntervalSince(now) + 0.5), Self.snoozeRecheck)
    }
}
