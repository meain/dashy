import Foundation

/// A change to a schedule. Only the fields that are set are touched, so the pane and the card can each
/// send just what they edited. For model, mode and effort, "default" clears the override.
public struct ScheduleEdit: Sendable {
    public var name: String?
    public var prompt: String?
    public var spec: String?
    public var projectPath: String?
    public var isolation: Isolation?
    public var model: String?
    public var mode: String?
    public var effort: String?
    public var catchUp: Bool?
    public var enabled: Bool?
    /// Per-run caps. Zero (or less) clears the limit; nil leaves it as it is.
    public var runBudgetUSD: Double?
    public var runBudgetMinutes: Int?

    public init(name: String? = nil, prompt: String? = nil, spec: String? = nil, projectPath: String? = nil,
                isolation: Isolation? = nil, model: String? = nil, mode: String? = nil, effort: String? = nil,
                catchUp: Bool? = nil, enabled: Bool? = nil, runBudgetUSD: Double? = nil, runBudgetMinutes: Int? = nil)
    {
        self.runBudgetUSD = runBudgetUSD; self.runBudgetMinutes = runBudgetMinutes
        self.name = name; self.prompt = prompt; self.spec = spec; self.projectPath = projectPath
        self.isolation = isolation; self.model = model; self.mode = mode; self.effort = effort
        self.catchUp = catchUp; self.enabled = enabled
    }
}

extension AgentStore {
    /// Apply an edit. A blank name or prompt, a spec that doesn't parse and a project that isn't a folder
    /// are skipped, so the schedule keeps its last good value. A new name that another schedule uses gets a
    /// number. A changed spec, or resuming, counts from now, so editing never replays what was due before.
    /// Returns false when the schedule doesn't exist.
    @discardableResult
    public func updateSchedule(_ id: UUID, _ edit: ScheduleEdit, now: Date = Date()) -> Bool {
        guard let i = schedules.firstIndex(where: { $0.id == id }) else { return false }
        if let name = edit.name {
            let base = name.trimmingCharacters(in: .whitespaces)
            if !base.isEmpty {
                let taken = Set(schedules.filter { $0.id != id }.map { $0.name.lowercased() })
                var n = base
                var k = 2
                while taken.contains(n.lowercased()) { n = "\(base)-\(k)"; k += 1 }
                schedules[i].name = n
            }
        }
        if let prompt = edit.prompt {
            let p = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !p.isEmpty { schedules[i].prompt = p }
        }
        if let spec = edit.spec {
            let s = spec.trimmingCharacters(in: .whitespaces)
            if s != schedules[i].spec, (try? ScheduleSpec.parse(s)) != nil {
                schedules[i].spec = s
                schedules[i].cursor = now
            }
        }
        if let path = edit.projectPath {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue { schedules[i].projectPath = path }
        }
        if let iso = edit.isolation { schedules[i].isolation = iso }
        if let m = edit.model { schedules[i].model = m == "default" ? nil : m }
        if let m = edit.mode { schedules[i].mode = m == "default" ? nil : m }
        if let e = edit.effort { schedules[i].effort = e == "default" ? nil : e }
        if let c = edit.catchUp { schedules[i].catchUp = c }
        if let u = edit.runBudgetUSD { schedules[i].runBudgetUSD = u > 0 ? u : nil }
        if let m = edit.runBudgetMinutes { schedules[i].runBudgetMinutes = m > 0 ? m : nil }
        if let on = edit.enabled {
            if on, !schedules[i].enabled { schedules[i].cursor = now }
            schedules[i].enabled = on
        }
        return true
    }
}
