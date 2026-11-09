import Foundation

/// Something an agent scheduled to wake itself later. The tab, the Overview chip and the phone only know this
/// shape; a `WakeupDetector` per agent kind fills in what that agent lets us see.
public struct Wakeup: Identifiable, Sendable, Hashable {
    public enum Kind: String, Sendable { case wakeup, cron }
    public enum State: String, Sendable { case pending, fired, cancelled, expired }

    /// The tool call that scheduled it.
    public var id: String
    public var kind: Kind
    public var prompt: String
    public var reason: String?
    /// For a cron: the expression, or the adapter's words for it ("Every 5 minutes").
    public var scheduleText: String?
    public var jobId: String?
    public var recurring: Bool
    public var scheduledAt: Date
    /// When it should fire. Parsed from text, so good to a few seconds; nil when the agent gave no time.
    public var due: Date?
    public var expiresAt: Date?
    public var state: State = .pending
    public var firedAt: Date?
    public var firedCount = 0
    /// The divider entry in the thread added when it fired; the reply is the agent text after it.
    public var firedEntryId: String?
    /// Waiting for the agent to confirm it removed a cron.
    public var cancelling = false
    public var cancellable: Bool
    /// Seconds between runs when the schedule is a plain interval, so a recurring one can show the next run.
    public var interval: TimeInterval?

    public init(id: String, kind: Kind, prompt: String, reason: String? = nil, scheduleText: String? = nil, jobId: String? = nil,
                recurring: Bool = false, scheduledAt: Date = Date(), due: Date? = nil, expiresAt: Date? = nil,
                state: State = .pending, firedAt: Date? = nil, firedCount: Int = 0, cancellable: Bool = false, interval: TimeInterval? = nil)
    {
        self.id = id; self.kind = kind; self.prompt = prompt; self.reason = reason; self.scheduleText = scheduleText
        self.jobId = jobId; self.recurring = recurring; self.scheduledAt = scheduledAt; self.due = due
        self.expiresAt = expiresAt; self.state = state; self.firedAt = firedAt; self.firedCount = firedCount
        self.cancellable = cancellable; self.interval = interval
    }

    public var isPending: Bool { state == .pending }

    /// The title for a row: the reason if the agent gave one, else the prompt's first line.
    public var title: String {
        if let r = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty { return r }
        return Wakeup.shortPrompt(prompt)
    }

    /// Loop sentinels such as `<<autonomous-loop-dynamic>>` mean nothing to a reader.
    public var promptIsSentinel: Bool { prompt.hasPrefix("<<") && prompt.hasSuffix(">>") }

    public static func shortPrompt(_ p: String) -> String {
        let first = p.split(whereSeparator: \.isNewline).first.map(String.init) ?? p
        if first.hasPrefix("<<"), first.hasSuffix(">>") { return "Loop check" }
        return first.count > 80 ? String(first.prefix(79)) + "…" : first
    }

    /// Moves a recurring wakeup to its next run after one fired.
    mutating func advance(from now: Date) {
        guard let iv = interval, iv > 0, var d = due else { due = nil; return }
        while d <= now { d = d.addingTimeInterval(iv) }
        due = d
    }
}

/// What a detector can tell us, so the UI only shows controls that work.
public struct WakeupAbilities: Sendable, Hashable {
    /// The agent says when a wakeup is due (so there is a countdown).
    public var knowsDue: Bool
    /// The due time is exact, not read from text.
    public var exactDue: Bool
    public var canCancel: Bool
    public var recurring: Bool
    public init(knowsDue: Bool = false, exactDue: Bool = false, canCancel: Bool = false, recurring: Bool = false) {
        self.knowsDue = knowsDue; self.exactDue = exactDue; self.canCancel = canCancel; self.recurring = recurring
    }
}

/// Reads one agent kind's own scheduling tools. Add a detector per agent kind and register it in `WakeupDetectors`;
/// nothing else changes. Detectors see finished tool calls only.
public protocol WakeupDetector: Sendable {
    var abilities: WakeupAbilities { get }
    /// A wakeup this finished tool call scheduled, if it was one.
    func scheduled(by tool: ToolCallState, at now: Date) -> Wakeup?
    /// The job id this finished tool call cancelled, if it was a cancel.
    func cancelledJob(by tool: ToolCallState) -> String?
    /// The message that asks the agent to cancel a wakeup, when it can be cancelled.
    func cancelRequest(for wakeup: Wakeup) -> String?
}

extension WakeupDetector {
    public func cancelledJob(by tool: ToolCallState) -> String? { nil }
    public func cancelRequest(for wakeup: Wakeup) -> String? { nil }
}

public enum WakeupDetectors {
    /// The detector for an adapter, from the name it gives in `initialize`. Agents with nothing to detect get none.
    public static func detector(forAdapter name: String?) -> WakeupDetector? {
        guard let n = name?.lowercased() else { return ClaudeWakeupDetector() }
        if n.contains("claude") { return ClaudeWakeupDetector() }
        return nil
    }
}

// MARK: Claude

/// Claude Code's `ScheduleWakeup`, `CronCreate` and `CronDelete`. The adapter sends the input as `rawInput` and the
/// result as text only: "Next wakeup scheduled for 20:32:00 (in 73s)…" and "Scheduled recurring job 0c851f24 (Every 5
/// minutes). Next run: Nov 9 8:36pm. … Auto-expires after 7 days." (checked against adapter 0.94.0).
public struct ClaudeWakeupDetector: WakeupDetector {
    public init() {}
    public var abilities: WakeupAbilities { WakeupAbilities(knowsDue: true, exactDue: false, canCancel: true, recurring: true) }

    public func scheduled(by tool: ToolCallState, at now: Date) -> Wakeup? {
        guard tool.status == .completed, let input = tool.rawInput else { return nil }
        let text = tool.textContent
        switch tool.toolName ?? tool.title {
        case "ScheduleWakeup":
            guard let prompt = input["prompt"]?.stringValue else { return nil }
            var delay = input["delaySeconds"]?.doubleValue
            if let s = Self.firstMatch(#"\(in (\d+)s\)"#, in: text).flatMap(Double.init) { delay = s }
            return Wakeup(id: tool.id, kind: .wakeup, prompt: prompt, reason: input["reason"]?.stringValue, scheduleText: nil,
                          jobId: nil, recurring: false, scheduledAt: now, due: delay.map { now.addingTimeInterval($0) },
                          cancellable: false)
        case "CronCreate":
            guard let prompt = input["prompt"]?.stringValue else { return nil }
            let cron = input["cron"]?.stringValue
            let recurring = input["recurring"]?.boolValue ?? true
            let words = Self.firstMatch(#"job \w+ \(([^)]*)\)"#, in: text)
            var w = Wakeup(id: tool.id, kind: .cron, prompt: prompt, reason: nil, scheduleText: words ?? cron,
                           jobId: Self.firstMatch(#"job (\w+)"#, in: text), recurring: recurring, scheduledAt: now,
                           due: Self.nextRun(in: text, now: now), cancellable: true)
            if let days = Self.firstMatch(#"expires after (\d+) days?"#, in: text).flatMap(Double.init) {
                w.expiresAt = now.addingTimeInterval(days * 86400)
            }
            w.interval = Self.interval(cron: cron)
            return w
        default:
            return nil
        }
    }

    public func cancelledJob(by tool: ToolCallState) -> String? {
        guard tool.status == .completed, (tool.toolName ?? tool.title) == "CronDelete" else { return nil }
        return tool.rawInput?["id"]?.stringValue
    }

    public func cancelRequest(for wakeup: Wakeup) -> String? {
        guard wakeup.kind == .cron, let id = wakeup.jobId else { return nil }
        return "Cancel the scheduled job \(id) with CronDelete."
    }

    // MARK: Parsing

    static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    /// "Next run: Nov 9 8:36pm." has no year or zone: read it in the local zone, this year (or next if that is past).
    static func nextRun(in text: String, now: Date) -> Date? {
        guard let s = firstMatch(#"Next run: ([A-Za-z]{3} \d{1,2} \d{1,2}(?::\d{2})?[ap]m)"#, in: text) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        let cal = Calendar.current
        let year = cal.component(.year, from: now)
        for format in ["MMM d h:mma yyyy", "MMM d ha yyyy"] {
            f.dateFormat = format
            guard let d = f.date(from: "\(s) \(year)") else { continue }
            if d < now.addingTimeInterval(-3600), let next = f.date(from: "\(s) \(year + 1)") { return next }
            return d
        }
        return nil
    }

    /// Seconds between runs for `*/N * * * *` and `0 */N * * *`; nil for anything else.
    static func interval(cron: String?) -> TimeInterval? {
        guard let f = cron?.split(separator: " ").map(String.init), f.count == 5, f[2...].allSatisfy({ $0 == "*" }) else { return nil }
        if f[0].hasPrefix("*/"), f[1] == "*", let n = Double(f[0].dropFirst(2)), n > 0 { return n * 60 }
        if f[0] == "0", f[1].hasPrefix("*/"), let n = Double(f[1].dropFirst(2)), n > 0 { return n * 3600 }
        if f[0].allSatisfy(\.isNumber), f[1] == "*" { return 3600 }
        return nil
    }
}

// MARK: Session side

extension AgentSession {
    /// Pending ones first (soonest due first), then what already fired or was cancelled, newest first.
    public var wakeupsSorted: [Wakeup] {
        let pending = wakeups.filter(\.isPending).sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
        let done = wakeups.filter { !$0.isPending }.sorted { ($0.firedAt ?? $0.scheduledAt) > ($1.firedAt ?? $1.scheduledAt) }
        return pending + done
    }

    public var pendingWakeups: [Wakeup] { wakeups.filter(\.isPending) }

    /// The soonest pending wakeup with a time, for the Overview chip.
    public var nextWakeup: Wakeup? { pendingWakeups.filter { $0.due != nil }.min { $0.due! < $1.due! } ?? pendingWakeups.first }

    /// Called for every tool call update. Only finished calls count, and each only once.
    func noteWakeupTool(_ tool: ToolCallState) {
        guard let detector = wakeupDetector, tool.status == .completed, !seenWakeupTools.contains(tool.id) else { return }
        if let job = detector.cancelledJob(by: tool) {
            seenWakeupTools.insert(tool.id)
            if let i = wakeups.firstIndex(where: { $0.jobId == job }) { wakeups[i].state = .cancelled; wakeups[i].cancelling = false }
            return
        }
        if var w = detector.scheduled(by: tool, at: Date()) {
            seenWakeupTools.insert(tool.id)
            w.cancellable = w.cancellable && detector.abilities.canCancel
            wakeups.append(w)
        }
    }

    /// Output arrived with no prompt of ours in flight. If a wakeup is due, this is it: mark it fired and add a divider
    /// so the reply doesn't look unprompted. Returns true when a divider was added.
    @discardableResult
    func noteUnsolicitedOutput(now: Date = Date()) -> Bool {
        // A little early is fine: the due time is read from text and can be a few seconds off.
        let candidates = wakeups.indices.filter { wakeups[$0].isPending && (wakeups[$0].due ?? .distantFuture) <= now.addingTimeInterval(20) }
        guard let i = candidates.min(by: { (wakeups[$0].due ?? .distantPast) < (wakeups[$1].due ?? .distantPast) }) else { return false }
        let w = wakeups[i]
        let entry = TranscriptEntry(kind: .notice(severity: "wakeup"), text: Self.wakeupDividerText(w), turn: turn)
        appendEntry(entry)
        wakeups[i].firedAt = now
        wakeups[i].firedCount += 1
        wakeups[i].firedEntryId = entry.id
        if w.recurring { wakeups[i].advance(from: now) } else { wakeups[i].state = .fired }
        return true
    }

    static func wakeupDividerText(_ w: Wakeup) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        var s = "Woke up \(f.string(from: Date()))"
        let r = w.reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let why = !r.isEmpty ? r : (!w.promptIsSentinel && w.kind == .cron ? Wakeup.shortPrompt(w.prompt) : "")
        if !why.isEmpty { s += " · " + why }
        return s
    }

    /// The agent's first words after a wakeup fired.
    public func wakeupReply(_ w: Wakeup) -> String? {
        guard let id = w.firedEntryId, let i = entries.firstIndex(where: { $0.id == id }) else { return nil }
        let text = entries[(i + 1)...].prefix { if case .tool = $0.kind { return true }; return $0.kind != .user }
            .first { $0.kind == .agent }?.text
        return text.map { String($0.split(whereSeparator: \.isNewline).first ?? "").prefix(120).description }
    }

    /// For snapshot fixtures and the phone's previews: sets the list directly.
    public func setWakeupsForFixture(_ list: [Wakeup]) { wakeups = list }

    /// Asks the agent to cancel one (a cron; plain wakeups can't be cancelled).
    public func cancelWakeup(_ w: Wakeup) {
        guard let detector = wakeupDetector, w.cancellable, let i = wakeups.firstIndex(where: { $0.id == w.id }),
              !wakeups[i].cancelling, let text = detector.cancelRequest(for: w) else { return }
        wakeups[i].cancelling = true
        send(text)
    }
}
