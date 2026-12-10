import Foundation

/// The phone's ⇧⌘N: one line goes to the same hidden haiku helper the Mac's quick-start panel uses
/// (`QuickStart.prepare` + `AgentStore.quickAsk`). It answers a question inline, or says it is a task, which
/// `quickask.agent` turns into an ordinary agent (no countdown card: the phone already confirmed it).
@MainActor
final class RemoteQuickAsks {
    enum State: String { case working, answered, task, starting, started, failed }

    final class Job {
        let id: String
        let device: String
        let question: String
        var state: State = .working
        /// The answer, streamed while working.
        var text = ""
        var activity = ""
        var sources: [String] = []
        var plan: QuickStartPlan?
        var agentId: UUID?
        var error: String?
        let created = Date()
        var task: Task<Void, Never>?
        weak var session: RemoteSession?

        init(id: String, device: String, question: String) {
            self.id = id
            self.device = device
            self.question = question
        }
    }

    typealias Engine = @MainActor (QuickStart.Prepared, @escaping @MainActor (AgentStore.QuickProgress) -> Void) async throws -> QuickStart.Outcome

    unowned let host: RemoteHost
    private var jobs: [String: Job] = [:]
    /// The helper run; tests swap it for a canned one.
    var engine: Engine

    static let keep: TimeInterval = 30 * 60
    static let maxJobs = 20

    init(host: RemoteHost) {
        self.host = host
        let store = host.store
        engine = { p, progress in try await store.quickAsk(p, onProgress: progress) }
    }

    private var defaults: QuickStart.Defaults {
        let s = host.store.settings
        return QuickStart.Defaults(model: s.defaultModel, mode: s.defaultMode, effort: s.defaultEffort,
                                   isolation: s.defaultIsolation.flatMap(Isolation.init(rawValue:)) ?? .sameDirectory)
    }

    /// Only the phone that asked may read or act on a job.
    func job(_ args: JSONValue, device: String) throws -> Job {
        guard let id = args["id"]?.stringValue, let j = jobs[id], j.device == device else { throw ControlError("No such quick ask") }
        return j
    }

    private func prune() {
        let now = Date()
        for (k, j) in jobs where now.timeIntervalSince(j.created) > Self.keep { j.task?.cancel(); jobs[k] = nil }
        while jobs.count >= Self.maxJobs, let oldest = jobs.values.min(by: { $0.created < $1.created }) {
            oldest.task?.cancel()
            jobs[oldest.id] = nil
        }
    }

    /// `quickask {text, previous?}`: returns at once; the answer streams as `quickask` events and `quickask.read`.
    func ask(_ args: JSONValue, device: String, session: RemoteSession) throws -> JSONValue {
        guard let text = args["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            throw ControlError("Missing text")
        }
        guard text.count <= 4000 else { throw ControlError("Too long for a quick ask") }
        // A follow-up ("and China?") carries the earlier answer, as the Mac's panel does.
        var previous: (question: String, answer: String)?
        if let p = args["previous"]?.stringValue, let j = jobs[p], j.device == device, j.state == .answered {
            previous = (j.question, j.text)
        }
        prune()
        let job = Job(id: String(UUID().uuidString.prefix(8)).lowercased(), device: device, question: text)
        job.session = session
        jobs[job.id] = job
        let paths = host.projectPaths()
        let prepared = QuickStart.prepare(text: text, defaults: defaults, recents: paths, scanned: [], previous: previous,
                                           provider: host.store.settings.defaultProviderID)
        job.task = Task { [weak self, job] in
            do {
                let outcome = try await self?.engine(prepared) { [weak self] p in
                    guard job.state == .working else { return }
                    let text = p.answer ?? job.text
                    guard text != job.text || p.activity != job.activity else { return }
                    job.text = text
                    job.activity = p.activity
                    self?.push(job)
                }
                try Task.checkCancellation()
                guard let outcome, job.state == .working else { return }
                job.activity = ""
                switch outcome {
                case .answer(let a, let sources):
                    job.text = a
                    job.sources = sources
                    job.state = .answered
                case .agent(let plan):
                    job.text = ""
                    job.plan = plan
                    job.state = .task
                }
            } catch is CancellationError {
                return
            } catch {
                guard job.state == .working else { return }
                job.state = .failed
                job.error = "\(error)"
            }
            self?.push(job)
        }
        return Self.json(job)
    }

    /// `quickask.agent {id}`: start the agent. A task uses the helper's pick; an answer (or a failed or unfinished
    /// ask) asks the helper for the pick first, like ⌘↩ in the Mac's panel. Returns at once with state `starting`.
    func makeAgent(_ job: Job) throws -> JSONValue {
        guard job.state != .starting, job.state != .started else { throw ControlError("Already started") }
        job.task?.cancel()
        let note = job.state == .answered && !job.text.isEmpty ? "A quick answer was already given:\n\(job.text)" : nil
        let known = job.state == .task ? job.plan : nil
        job.state = .starting
        job.error = nil
        let paths = host.projectPaths()
        let prepared = QuickStart.prepare(text: job.question, defaults: defaults, recents: paths, scanned: [], forceAgent: true,
                                           provider: host.store.settings.defaultProviderID)
        job.task = Task { [weak self, job] in
            guard let self else { return }
            do {
                var plan: QuickStartPlan
                if let known {
                    plan = known
                } else {
                    let outcome = try await self.engine(prepared) { p in
                        guard job.activity != p.activity else { return }
                        job.activity = p.activity
                        self.push(job)
                    }
                    guard case .agent(let p) = outcome else { throw QuickStart.Failure.unreadable }
                    plan = p
                }
                try Task.checkCancellation()
                // The same limits as `start`: a listed project, and no mode a phone can't pick.
                guard self.host.projectPaths().contains(plan.projectPath) else { throw QuickStart.Failure.noProject }
                if let m = plan.mode, !RemoteSession.modeAllowed(m, provider: self.host.store.settings.defaultProviderID) { plan.mode = nil }
                job.plan = plan
                var prompt = plan.context.map { "\(job.question)\n\nContext from a quick look:\n\($0)" } ?? job.question
                if let note { prompt += "\n\n\(note)" }
                self.host.store.lastError = nil
                let created = await self.host.store.create(
                    NewAgentRequest(prompt: prompt, projectPath: plan.projectPath, isolation: plan.isolation, mode: plan.mode,
                                    model: plan.model, effort: plan.effort, display: job.question),
                    keepSelection: true)
                guard let s = created else { throw ControlError(self.host.store.lastError ?? "Couldn't start the agent") }
                job.agentId = s.id
                job.activity = ""
                job.state = .started
            } catch is CancellationError {
                return
            } catch {
                job.state = .failed
                job.activity = ""
                job.error = (error as? ControlError)?.message ?? "\(error)"
            }
            self.push(job)
        }
        return Self.json(job)
    }

    func cancel(_ job: Job) {
        job.task?.cancel()
        jobs[job.id] = nil
    }

    private func push(_ job: Job) {
        job.session?.channel.send(RemoteSession.event("quickask", Self.json(job)))
    }

    static func json(_ j: Job) -> JSONValue {
        var o: [String: JSONValue] = ["id": .string(j.id), "state": .string(j.state.rawValue), "question": .string(j.question),
                                      "text": .string(j.text)]
        if !j.activity.isEmpty { o["activity"] = .string(j.activity) }
        if !j.sources.isEmpty { o["sources"] = .array(j.sources.map { .string($0) }) }
        if let p = j.plan { o["task"] = plan(p) }
        if let a = j.agentId { o["agent"] = .string(a.uuidString) }
        if let e = j.error { o["error"] = .string(e) }
        return .object(o)
    }

    static func plan(_ p: QuickStartPlan) -> JSONValue {
        var o: [String: JSONValue] = ["project": .string(p.projectPath), "name": .string((p.projectPath as NSString).lastPathComponent),
                                      "isolation": .string(p.isolation.rawValue), "summary": .string(p.summary)]
        if let m = p.model { o["model"] = .string(m) }
        if let m = p.mode { o["mode"] = .string(m) }
        if let e = p.effort { o["effort"] = .string(e) }
        if let c = p.context { o["context"] = .string(c) }
        return .object(o)
    }
}
