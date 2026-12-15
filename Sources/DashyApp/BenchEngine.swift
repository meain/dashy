import AppKit
import DashyCore
import SwiftUI

// Engine steps of `dashy --bench`: launch, state.json save, session/load replay, live streaming and the review
// model. Every step works on a private copy of the data folder (`BenchData`) or on fixtures, never on the
// live state, and prints `name: value unit` lines through `BenchOutput`.

/// The bench's output: `name: value unit` metric lines and `# ` comment lines, printed as they come and kept
/// for `--bench-out`. Names are stable so two runs can be diffed (`scripts/bench.sh compare`).
@MainActor
final class BenchOutput {
    private(set) var lines: [String] = []

    func comment(_ s: String) { emit("# " + s) }

    func metric(_ name: String, _ value: Double, _ unit: String, decimals: Int = 1) {
        emit("\(name): \(String(format: "%.\(decimals)f", value)) \(unit)")
    }

    func count(_ name: String, _ value: Int, _ unit: String = "count") { emit("\(name): \(value) \(unit)") }

    private func emit(_ line: String) {
        print(line)
        fflush(stdout)
        lines.append(line)
    }

    func write(to path: String) {
        try? (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }
}

/// A private copy of `state.json` and the `board` folder under /tmp. Loading the live file isn't read-only
/// (`Persistence.load` refreshes `state.json.bak`, a restore prunes board files and agents' record changes
/// save), so every step loads this copy instead.
struct BenchData {
    let dir: URL
    var stateURL: URL { dir.appendingPathComponent("state.json") }

    static func copy() -> BenchData {
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: "/tmp/dashy-bench-\(getpid())", isDirectory: true)
        try? fm.removeItem(at: dir)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let live = DashyPaths.appSupport
        try? fm.copyItem(at: live.appendingPathComponent("state.json"), to: dir.appendingPathComponent("state.json"))
        try? fm.copyItem(at: live.appendingPathComponent("board"), to: dir.appendingPathComponent("board"))
        return BenchData(dir: dir)
    }

    func cleanup() { try? FileManager.default.removeItem(at: dir) }

    static func size(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
    }
}

/// Main-thread busy time: from the run loop waking up (or being entered) until it is about to sleep (or exits),
/// after Core Animation's commit, so SwiftUI's update, layout and draw are counted. Callbacks only run on the
/// main thread.
final class MainBusy: @unchecked Sendable {
    private var start: CFAbsoluteTime?
    private(set) var total: Double = 0
    private var observers: [CFRunLoopObserver] = []

    func begin() {
        total = 0
        start = nil
        let wake = CFRunLoopActivity.entry.rawValue | CFRunLoopActivity.afterWaiting.rawValue
        let sleep = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
        let a = CFRunLoopObserverCreateWithHandler(nil, wake, true, CFIndex.min) { [self] _, _ in start = CFAbsoluteTimeGetCurrent() }
        let b = CFRunLoopObserverCreateWithHandler(nil, sleep, true, CFIndex.max) { [self] _, _ in
            if let s = start { total += CFAbsoluteTimeGetCurrent() - s }
            start = nil
        }
        for o in [a, b].compactMap({ $0 }) {
            CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
            observers.append(o)
        }
    }

    /// Busy milliseconds since `begin`.
    func end() -> Double {
        for o in observers { CFRunLoopRemoveObserver(CFRunLoopGetMain(), o, .commonModes) }
        observers = []
        return total * 1000
    }
}

@MainActor
enum BenchEngine {
    static func now() -> CFAbsoluteTime { CFAbsoluteTimeGetCurrent() }
    static func ms(since t: CFAbsoluteTime) -> Double { (CFAbsoluteTimeGetCurrent() - t) * 1000 }

    static func median(_ xs: [Double]) -> Double {
        guard !xs.isEmpty else { return 0 }
        let s = xs.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    static func settle(_ seconds: TimeInterval) {
        let until = Date().addingTimeInterval(seconds)
        while Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }

    /// Spin the main run loop until `done` is true or `timeout` passes. False on timeout.
    @discardableResult
    static func spin(timeout: TimeInterval, until done: () -> Bool) -> Bool {
        let until = Date().addingTimeInterval(timeout)
        while !done() {
            if Date() >= until { return false }
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
        return true
    }

    @MainActor final class Flag { var done = false }

    /// Run an async main-actor body to completion, spinning the run loop meanwhile.
    static func runAsync(timeout: TimeInterval = 120, _ body: @escaping @MainActor () async -> Void) {
        let flag = Flag()
        Task { @MainActor in
            await body()
            flag.done = true
        }
        spin(timeout: timeout) { flag.done }
    }

    // MARK: Data size

    /// Every Claude session log, largest first.
    static func sessionLogs() -> [(url: URL, bytes: Int)] {
        let projects = SessionLog.configDir.appendingPathComponent("projects")
        let fm = FileManager.default
        var out: [(URL, Int)] = []
        for d in (try? fm.contentsOfDirectory(atPath: projects.path)) ?? [] {
            let dir = projects.appendingPathComponent(d)
            for f in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".jsonl") {
                let u = dir.appendingPathComponent(f)
                out.append((u, BenchData.size(u)))
            }
        }
        return out.sorted { $0.1 > $1.1 }
    }

    // MARK: Launch

    /// What `AppDelegate.init` does: `Persistence.load` (inside `AgentStore.restore`, main thread), then
    /// `loadPreviews` parses each not-started agent's session log off the main thread and hops back for
    /// `applyPreview`. Reported whole (wall and main-thread busy) and broken down part by part.
    static func launch(_ out: BenchOutput, data: BenchData, state: PersistedState) {
        var loads: [Double] = []
        for _ in 0..<3 {
            let t = now()
            _ = Persistence(url: data.stateURL).load()
            loads.append(ms(since: t))
        }
        out.metric("launch.persistence_load_ms", median(loads), "ms")

        // The agents loadPreviews will fill: not archived, with a session log on disk.
        let withLog = state.agents.filter { r in
            guard !r.archived, let sid = r.sessionId else { return false }
            return SessionLog.file(sessionId: sid, cwd: r.cwd) != nil
        }
        let ids = Set(withLog.map(\.id))

        let store = AgentStore(persistence: Persistence(url: data.stateURL))
        let t0 = now()
        store.restore()
        let restore = ms(since: t0)
        out.metric("launch.restore_ms", restore, "ms")

        let busy = MainBusy()
        busy.begin()
        let t1 = now()
        let finished = spin(timeout: 60) {
            store.agents.allSatisfy { !ids.contains($0.id) || $0.isPreview }
        }
        let wall = ms(since: t1)
        let mainBusy = busy.end()
        if !finished { out.comment("launch: previews did not all arrive within 60 s") }
        out.count("launch.previews", withLog.count)
        out.metric("launch.previews_wall_ms", wall, "ms")
        out.metric("launch.previews_main_busy_ms", mainBusy, "ms")
        out.metric("launch.main_thread_ms", restore + mainBusy, "ms")

        // The same previews one by one: parsing (a background task in the app) and applying (main thread).
        var parse = 0.0, apply = 0.0, updates = 0
        for r in withLog {
            let t = now()
            guard let p = SessionLog.preview(sessionId: r.sessionId!, cwd: r.cwd) else { continue }
            parse += ms(since: t)
            updates += p.updates.count
            var rec = r
            rec.archived = false
            let s = AgentSession(record: rec)
            let t2 = now()
            s.applyPreview(p)
            apply += ms(since: t2)
        }
        out.count("launch.preview_updates", updates)
        out.metric("launch.preview_parse_ms", parse, "ms")
        out.metric("launch.apply_preview_ms", apply, "ms")
        settle(0.7)  // let the restored store's debounced saves (to the copy) finish
    }

    // MARK: state.json save

    /// One full encode and atomic write of the real state, the way `Persistence.save(immediately:)` does it.
    static func save(_ out: BenchOutput, data: BenchData, state: PersistedState) {
        let url = data.dir.appendingPathComponent("save-bench.json")
        let p = Persistence(url: url)
        var xs: [Double] = []
        for _ in 0..<3 {
            let t = now()
            p.save(state, immediately: true)
            xs.append(ms(since: t))
        }
        out.metric("save.encode_write_ms", median(xs), "ms")
        out.count("save.bytes", BenchData.size(url), "bytes")
    }

    // MARK: Replay

    /// The `cwd` a session log was recorded in (its entries carry it), so the log is found directly.
    private static func cwd(ofLog url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let head = (try? h.read(upToCount: 256 * 1024)) ?? Data()
        for raw in head.split(separator: 0x0A).prefix(200) {
            if let v = try? JSONValue.parse(Data(raw)), let c = v["cwd"]?.stringValue { return c }
        }
        return nil
    }

    /// An update as the adapter sends it during `session/load`: a JSON-RPC `session/update` line.
    private static func wireLine(_ u: SessionUpdate, sessionId: String) -> Data? {
        var update: JSONValue
        func chunk(_ kind: String, _ b: ContentBlock, _ mid: String?) -> JSONValue? {
            guard let c = try? JSONValue(encoding: b) else { return nil }
            var v: JSONValue = ["sessionUpdate": .string(kind), "content": c]
            if let mid { v = v.setting("messageId", .string(mid)) }
            return v
        }
        switch u {
        case .userMessageChunk(let b, let m): guard let v = chunk("user_message_chunk", b, m) else { return nil }; update = v
        case .agentMessageChunk(let b, let m): guard let v = chunk("agent_message_chunk", b, m) else { return nil }; update = v
        case .agentThoughtChunk(let b, let m): guard let v = chunk("agent_thought_chunk", b, m) else { return nil }; update = v
        case .toolCall(let f):
            guard let v = try? JSONValue(encoding: f) else { return nil }
            update = v.setting("sessionUpdate", "tool_call")
        case .toolCallUpdate(let f):
            guard let v = try? JSONValue(encoding: f) else { return nil }
            update = v.setting("sessionUpdate", "tool_call_update")
        default: return nil
        }
        let line: JSONValue = ["jsonrpc": "2.0", "method": "session/update",
                               "params": ["sessionId": .string(sessionId), "update": update]]
        return try? line.jsonData()
    }

    /// Replays the largest session logs whole through `AgentSession.handle()` in replay mode (`applyPreview`
    /// runs the same loop `session/load` drives), and times decoding the same updates from the wire.
    /// `DASHY_BENCH_LOGS=a.jsonl,b.jsonl` pins the logs; otherwise the `DASHY_BENCH_LOG_COUNT` (3) largest.
    static func replay(_ out: BenchOutput, logs all: [(url: URL, bytes: Int)]) {
        let env = ProcessInfo.processInfo.environment
        let picked: [(url: URL, bytes: Int)]
        if let list = env["DASHY_BENCH_LOGS"], !list.isEmpty {
            picked = list.split(separator: ",").map { p in
                let u = URL(fileURLWithPath: (String(p) as NSString).expandingTildeInPath)
                return (u, BenchData.size(u))
            }
        } else {
            picked = Array(all.prefix(env["DASHY_BENCH_LOG_COUNT"].flatMap(Int.init) ?? 3))
        }
        var logParse = 0.0, decodeParse = 0.0, decodeTyped = 0.0, handle = 0.0
        var updates = 0, wireBytes = 0, entries = 0
        for log in picked {
            let sid = log.url.deletingPathExtension().lastPathComponent
            let cwd = cwd(ofLog: log.url) ?? NSHomeDirectory()
            out.comment("replay log: \(log.url.path) (\(log.bytes) bytes)")
            let t = now()
            guard let p = SessionLog.preview(sessionId: sid, cwd: cwd, maxLines: Int.max) else {
                out.comment("replay: could not read \(log.url.path)")
                continue
            }
            logParse += ms(since: t)
            updates += p.updates.count

            // Decode: JSONValue.parse of each line (the connection), then the re-decode into typed updates
            // (SessionNotification/SessionUpdate, which encodes and decodes content and tool calls again).
            let lines = p.updates.compactMap { wireLine($0, sessionId: sid) }
            wireBytes += lines.reduce(0) { $0 + $1.count }
            var values: [JSONValue] = []
            values.reserveCapacity(lines.count)
            let t1 = now()
            for l in lines { if let v = try? JSONValue.parse(l) { values.append(v) } }
            decodeParse += ms(since: t1)
            var typed = 0
            let t2 = now()
            for v in values where SessionNotification(json: v["params"] ?? .null) != nil { typed += 1 }
            decodeTyped += ms(since: t2)
            if typed != lines.count { out.comment("replay: \(lines.count - typed) lines did not decode") }

            let s = AgentSession(record: AgentRecord(title: "replay", cwd: cwd, projectPath: cwd))
            let t3 = now()
            s.applyPreview(p)
            handle += ms(since: t3)
            entries += s.entries.count
        }
        out.count("replay.logs", picked.count)
        out.count("replay.log_bytes", picked.reduce(0) { $0 + $1.bytes }, "bytes")
        out.count("replay.updates", updates)
        out.count("replay.entries", entries)
        out.metric("replay.log_parse_ms", logParse, "ms")
        out.count("replay.wire_bytes", wireBytes, "bytes")
        out.metric("replay.decode_parse_ms", decodeParse, "ms")
        out.metric("replay.decode_typed_ms", decodeTyped, "ms")
        out.metric("replay.decode_ms", decodeParse + decodeTyped, "ms")
        out.metric("replay.decode_rate", rate(updates, decodeParse + decodeTyped), "updates/s", decimals: 0)
        out.metric("replay.handle_ms", handle, "ms")
        out.metric("replay.handle_rate", rate(updates, handle), "updates/s", decimals: 0)
    }

    private static func rate(_ n: Int, _ ms: Double) -> Double { ms > 0 ? Double(n) / (ms / 1000) : 0 }

    // MARK: Streaming

    /// Feeds every session one agent-message chunk per 20 ms tick, and a tool call (then its result five ticks
    /// later) every ten ticks: 60 updates a second per session, the way `RuntimeBridge.drainUpdates` hands them
    /// to `handle()` while agents work.
    @MainActor
    final class StreamDriver {
        let sessions: [AgentSession]
        var tick = 0
        var sent = 0
        private var message = UUID().uuidString
        private static let words = ["The", "change", "keeps", "`Persistence.save`", "off", "the", "main", "thread,", "so",
                                    "**typing**", "stays", "smooth.", "\n\n-", "Next", "it", "reads", "the", "log", "and",
                                    "renders", "a", "`diff`", "for", "review.", "\n\n"]

        /// Ticks (20 ms each) before the stream starts a new message; 10 by default, long values stream one growing reply.
        static let messageTicks = ProcessInfo.processInfo.environment["DASHY_BENCH_STREAM_MSGTICKS"].flatMap(Int.init) ?? 10
        static let noTools = ProcessInfo.processInfo.environment["DASHY_BENCH_STREAM_NOTOOLS"] != nil
        init(sessions: [AgentSession]) { self.sessions = sessions }

        func step() {
            tick += 1
            let w = Self.words
            let text = (0..<6).map { w[(tick * 6 + $0) % w.count] }.joined(separator: " ") + " "
            for (i, s) in sessions.enumerated() {
                s.handle(.agentMessageChunk(.text(text), messageId: message))
                sent += 1
                if tick % 10 == 0, !Self.noTools {
                    var f = ToolCallFields(toolCallId: "bench-\(i)-\(tick)", title: "go test ./internal/...", kind: .execute,
                                           status: .inProgress, rawInput: ["command": "go test ./internal/..."])
                    f._meta = ["claudeCode": ["toolName": "Bash"]]
                    s.handle(.toolCall(f))
                    sent += 1
                }
                if tick % 10 == 5, tick > 5, !Self.noTools {
                    let out = (0..<12).map { "ok  \tgithub.com/x/pkg\($0)\t0.\($0)s" }.joined(separator: "\n")
                    let f = ToolCallFields(toolCallId: "bench-\(i)-\(tick - 5)", status: .completed, content: [.content(.text(out))])
                    s.handle(.toolCallUpdate(f))
                    sent += 1
                }
            }
            if tick % Self.messageTicks == 0 { message = UUID().uuidString }
            if ProcessInfo.processInfo.environment["DASHY_BENCH_STREAM_DIFF"] != nil, let s = sessions.first { diff(s) }
        }

        private var last: [String: String] = [:]
        private var changes: [String: Int] = [:]
        private func diff(_ s: AgentSession) {
            var m: Mirror? = Mirror(reflecting: s)
            while let mm = m {
                for c in mm.children { guard let l = c.label else { continue }
                    let d = String(String(describing: c.value).prefix(300))
                    if let o = last[l], o != d { changes[l, default: 0] += 1 }
                    last[l] = d }
                m = mm.superclassMirror
            }
            if tick == 200 { FileHandle.standardError.write(Data(("DIFF " + changes.sorted { $0.value > $1.value }.prefix(25).map { "\($0.key)=\($0.value)" }.joined(separator: " ") + "\n").utf8)) }
        }
    }

    /// A working agent with some history, like the ones that stream.
    private static func streamFixture(_ n: Int) -> AgentSession {
        var updates: [SessionUpdate] = []
        for t in 0..<20 {
            let mid = "seed-\(n)-\(t)"
            updates.append(Fixtures.text("agent_message_chunk", "Looking at step \(t): the handler reads the record, checks the "
                    + "cache and writes the result. **Next** I'll run the tests.\n\n- one\n- two\n", mid))
            var f = ToolCallFields(toolCallId: "seed-\(n)-\(t)", title: "rg -n handle Sources", kind: .search, status: .completed,
                                   content: [.content(.text("Sources/a.swift:12: handle\nSources/b.swift:40: handle"))])
            f._meta = ["claudeCode": ["toolName": "Grep"]]
            updates.append(.toolCall(f))
        }
        let r = Fixtures.record("Streaming agent \(n + 1)", project: "dashy", ago: 30, cost: 0.5)
        return AgentSession.fixture(record: r, updates: updates, prompts: ["Make the stream faster"], working: true)
    }

    /// Main-thread busy time per second of stream into N working agents: engine only (no views), then with
    /// the whole window rendered offscreen (Overview cards and the first agent's transcript in the pane).
    /// `DASHY_BENCH_STREAM_SECONDS` (3) sets the length of each run.
    static func stream(_ out: BenchOutput) {
        let seconds = ProcessInfo.processInfo.environment["DASHY_BENCH_STREAM_SECONDS"].flatMap(Double.init) ?? 3
        // `DASHY_BENCH_STREAM_ONLY=view1` (or engine5, view15, ...) runs a single case, handy for sampling it.
        let only = ProcessInfo.processInfo.environment["DASHY_BENCH_STREAM_ONLY"]
        for withView in [false, true] {
            for n in [1, 5, 15] {
                if let only, only != "\(withView ? "view" : "engine")\(n)" { continue }
                let store = AgentStore(persistence: nil)
                let sessions = (0..<n).map(streamFixture)
                // `DASHY_BENCH_STREAM_SELECT=idle` shows a quiet agent in the pane while the others stream.
                let idle = ProcessInfo.processInfo.environment["DASHY_BENCH_STREAM_SELECT"] == "idle"
                    ? AgentSession.fixture(record: Fixtures.record("Quiet agent", project: "dashy", ago: 30, cost: 0.1), updates: [], prompts: ["Hello"]) : nil
                store.load(fixtures: sessions + (idle.map { [$0] } ?? []))
                var window: OffscreenWindow?
                var model: AppModel?
                if withView {
                    let model0 = AppModel(store: store); model = model0
                    let model = model0
                    model.isActive = false
                    model.select((idle ?? sessions[0]).id)
                    if ProcessInfo.processInfo.environment["DASHY_BENCH_STREAM_TAB"] == "board" { model.overviewMode = .board }
                    let size = NSSize(width: 1440, height: 900)
                    let w = OffscreenWindow(size: size, styleMask: [.titled, .closable, .resizable, .fullSizeContentView])
                    w.contentView = NSHostingView(rootView: RootView().environment(model).font(Typo.ui(size: 13))
                        .frame(width: size.width, height: size.height))
                    w.orderFrontRegardless()
                    window = w
                    settle(1)
                } else {
                    settle(0.2)
                }
                let name = "stream.\(withView ? "view" : "engine").n\(n)"
                let busy = MainBusy()
                // The same agents with nothing streaming (spinners and timers of working agents still run).
                busy.begin()
                let i0 = now()
                settle(1.5)
                out.metric("\(name).idle_busy_ms_per_s", busy.end() / (ms(since: i0) / 1000), "ms/s")

                let driver = StreamDriver(sessions: sessions)
                busy.begin()
                let t0 = now()
                let timer = Timer(timeInterval: 0.02, repeats: true) { _ in MainActor.assumeIsolated { driver.step() } }
                RunLoop.main.add(timer, forMode: .common)
                settle(seconds)
                let wall = ms(since: t0) / 1000
                let ms = busy.end()
                // `DASHY_BENCH_STREAM_SWITCH=1`: with the stream still running, switch the pane between a quiet agent and a
                // streaming one and time select + layout + display (what a click costs while agents work).
                if let window, let model, ProcessInfo.processInfo.environment["DASHY_BENCH_STREAM_SWITCH"] != nil, let quiet = idle {
                    var toStreaming: [Double] = [], toQuiet: [Double] = []
                    for r in 0..<(ProcessInfo.processInfo.environment["DASHY_BENCH_SWITCH_ROUNDS"].flatMap(Int.init) ?? 8) {
                        for (target, isStream) in [(sessions[r % sessions.count].id, true), (quiet.id, false)] {
                            let t = now()
                            model.select(target)
                            (window.contentView as? NSHostingView<AnyView>)?.layoutSubtreeIfNeeded()
                            window.contentView?.layoutSubtreeIfNeeded()
                            window.displayIfNeeded()
                            let took = Self.ms(since: t)
                            if r > 0 { if isStream { toStreaming.append(took) } else { toQuiet.append(took) } }
                            settle(0.4)
                        }
                    }
                    out.metric("\(name).switch_to_streaming_median_ms", median(toStreaming), "ms")
                    out.metric("\(name).switch_to_quiet_median_ms", median(toQuiet), "ms")
                }
                timer.invalidate()
                out.metric("\(name).busy_ms_per_s", ms / wall, "ms/s")
                if n == 1, !withView { out.metric("stream.updates_per_s_per_agent", Double(driver.sent) / wall, "updates/s", decimals: 0) }
                window?.orderOut(nil)
                window?.contentView = nil
                settle(0.3)
            }
        }
    }

    // MARK: Chat

    /// The transcript on its own: opening a chat, a streamed chunk into its last message, and scrolling up through
    /// it, for chats of 100 and 1000 turns (`DASHY_BENCH_CHAT_TURNS` sets one count). Main-thread busy time, with
    /// layout and drawing forced and the run loop left to settle, so rows built or measured later count.
    static func chat(_ out: BenchOutput) {
        let counts = ProcessInfo.processInfo.environment["DASHY_BENCH_CHAT_TURNS"].flatMap(Int.init).map { [$0] } ?? [100, 1000]
        for turns in counts {
            let r = Fixtures.record("Chat bench \(turns)", project: "dashy", ago: 30, cost: 0.1)
            let session = AgentSession.fixture(record: r, updates: [], prompts: [])
            for i in 0..<turns {
                session.appendFixtureTurn(prompt: "Question \(i): how does part \(i) work?", updates: DebugChannel.fillReply(i))
            }
            let store = AgentStore(persistence: nil)
            store.load(fixtures: [session])
            let model = AppModel(store: store)
            model.isActive = false
            model.select(session.id)
            let size = NSSize(width: 520, height: 900)
            let w = OffscreenWindow(size: size, styleMask: [.titled, .closable, .resizable, .fullSizeContentView])
            let name = "chat.t\(turns)"
            out.count("\(name).entries", session.entries.count)

            // `DASHY_BENCH_CHAT_REOPEN=N`: only open and close this chat N times, the cost of switching to an agent
            // (the first open carries one-off start-up costs and is left out of the median).
            if let n = ProcessInfo.processInfo.environment["DASHY_BENCH_CHAT_REOPEN"].flatMap(Int.init) {
                var opens: [Double] = []
                for _ in 0..<n {
                    let b = MainBusy()
                    b.begin()
                    let w2 = OffscreenWindow(size: size, styleMask: [.titled, .closable, .resizable, .fullSizeContentView])
                    let h2 = NSHostingView(rootView: TranscriptView(agent: session, compact: true).environment(model)
                        .font(Typo.ui(size: 13)).frame(width: size.width, height: size.height))
                    w2.contentView = h2
                    w2.orderFrontRegardless()
                    h2.layoutSubtreeIfNeeded()
                    w2.displayIfNeeded()
                    settle(0.3)
                    opens.append(b.end())
                    w2.orderOut(nil)
                    w2.contentView = nil
                    settle(0.1)
                }
                out.metric("\(name).reopen_busy_median_ms", median(Array(opens.dropFirst())), "ms")
                continue
            }

            let busy = MainBusy()
            busy.begin()
            let host = NSHostingView(rootView: TranscriptView(agent: session, compact: true).environment(model)
                .font(Typo.ui(size: 13)).frame(width: size.width, height: size.height))
            w.contentView = host
            w.orderFrontRegardless()
            host.layoutSubtreeIfNeeded()
            w.displayIfNeeded()
            settle(1)
            out.metric("\(name).open_busy_ms", busy.end(), "ms")

            func scrollView() -> NSScrollView? {
                var best: NSScrollView?
                func walk(_ v: NSView) {
                    if let s = v as? NSScrollView, let d = s.documentView, d.frame.height > (best?.documentView?.frame.height ?? 0), s.bounds.width > 300 { best = s }
                    v.subviews.forEach(walk)
                }
                if let root = w.contentView { walk(root) }
                return best
            }

            // A chunk streamed into the last message, ten times a second like a working agent.
            var updates: [Double] = []
            for i in 0..<30 {
                busy.begin()
                session.appendFixtureReply(updates: [Fixtures.text("agent_message_chunk", " streamed words \(i)", "bench-chat-stream")])
                settle(0.12)
                host.layoutSubtreeIfNeeded()
                w.displayIfNeeded()
                updates.append(busy.end())
            }
            out.metric("\(name).stream_update_busy_median_ms", median(updates), "ms")
            out.metric("\(name).stream_update_busy_max_ms", updates.max() ?? 0, "ms")

            // Scrolling up 40 steps of 150 points, a step every 50 ms.
            var steps: [Double] = []
            if let sv = scrollView() {
                for _ in 0..<40 {
                    busy.begin()
                    let clip = sv.contentView
                    clip.scroll(to: NSPoint(x: 0, y: max(0, clip.bounds.origin.y - 150)))
                    sv.reflectScrolledClipView(clip)
                    settle(0.05)
                    host.layoutSubtreeIfNeeded()
                    w.displayIfNeeded()
                    steps.append(busy.end())
                }
            }
            out.metric("\(name).scroll_step_busy_median_ms", median(steps), "ms")
            out.metric("\(name).scroll_step_busy_max_ms", steps.max() ?? 0, "ms")
            w.orderOut(nil)
            w.contentView = nil
            settle(0.3)
        }
    }

    // MARK: Review

    /// Loads the review model for a fixture repo whose working copy changes ~3,500 lines over 50 files, and
    /// runs the tree and file-count computations a render of the rail does.
    static func review(_ out: BenchOutput) {
        let repo = DemoRepo.makeLarge()
        let raw = (try? Shell.runSync("jj", ["diff", "--git", "-r", "@"], cwd: repo)) ?? ""
        let changed = raw.split(separator: "\n").filter {
            ($0.hasPrefix("+") && !$0.hasPrefix("+++")) || ($0.hasPrefix("-") && !$0.hasPrefix("---"))
        }.count
        var parses: [Double] = []
        var parsed: [FileDiff] = []
        for _ in 0..<5 {
            let t = now()
            parsed = DiffParser.parse(raw)
            parses.append(ms(since: t))
        }
        out.count("review.diff_files", parsed.count)
        out.count("review.diff_lines", changed)
        out.metric("review.diff_parse_ms", median(parses), "ms")

        var reloads: [Double] = []
        var state: ReviewState?
        for _ in 0..<3 {
            let store = AgentStore(persistence: nil)
            let a = AgentSession(record: AgentRecord(title: "Large change", cwd: repo, projectPath: repo))
            store.load(fixtures: [a])
            let s = ReviewState(agent: a, store: store, primaryRoot: repo)
            let t = now()
            runAsync { await s.reload() }
            reloads.append(ms(since: t))
            state = s
        }
        out.metric("review.reload_ms", median(reloads), "ms")
        guard let state else { return }
        out.count("review.tree_files", state.flatFiles.count)

        func pass() -> Int {
            let groups = state.tree
            let files = groups.flatMap(\.files)
            let done = files.filter { state.status(of: $0.entries) == .reviewed }.count
            let entries = state.scopeEntries
            let flat = state.flatFiles
            let p = state.progress
            var found = 0
            for f in files where state.treeFile(f.ref) != nil { found += 1 }
            return done + entries.count + flat.count + p.files + found
        }
        var passes: [Double] = []
        for _ in 0..<5 {
            let t = now()
            _ = pass()
            passes.append(ms(since: t))
        }
        out.metric("review.tree_pass_ms", median(passes), "ms")
    }
}

extension DemoRepo {
    /// A jj repo whose working copy changes 70 lines in each of 50 files (35 rewritten, 35 added at the end),
    /// for the review bench. Same content every time.
    static func makeLarge() -> String {
        let dir = "/tmp/dashy-bench-repo"
        let fm = FileManager.default
        try? fm.removeItem(atPath: dir)
        func path(_ i: Int) -> String { "pkg/mod\(i / 10)/file\(i).go" }
        for m in 0..<5 { try? fm.createDirectory(atPath: "\(dir)/pkg/mod\(m)", withIntermediateDirectories: true) }
        func w(_ p: String, _ s: String) { try? s.write(toFile: dir + "/" + p, atomically: true, encoding: .utf8) }
        func jj(_ a: [String]) { _ = try? Shell.runSync("jj", a, cwd: dir) }
        func line(_ i: Int, _ j: Int, _ v: Int) -> String { "\tvalue\(j) := compute(\(i), \(j), \(v)) // step \(j) of file \(i)" }
        jj(["git", "init"])
        for i in 0..<50 {
            w(path(i), "package mod\(i / 10)\n\nfunc run\(i)() {\n" + (0..<120).map { line(i, $0, $0 * i) }.joined(separator: "\n") + "\n}\n")
        }
        jj(["describe", "-m", "base: generated packages"])
        jj(["bookmark", "create", "main", "-r", "@"])
        jj(["new", "-m", "Large change"])
        for i in 0..<50 {
            let body = (0..<120).map { $0 < 70 && $0 % 2 == 0 ? line(i, $0, $0 * i + 1) : line(i, $0, $0 * i) }
            let extra = (120..<155).map { line(i, $0, $0) }
            w(path(i), "package mod\(i / 10)\n\nfunc run\(i)() {\n" + (body + extra).joined(separator: "\n") + "\n}\n")
        }
        return dir
    }
}
