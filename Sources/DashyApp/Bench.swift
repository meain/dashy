import AppKit
import DashyCore
import SwiftUI

/// `dashy --bench` times the slow paths against your real data, read-only: `state.json` and the `board` folder
/// are copied to /tmp and every load, restore and save works on that copy, with no adapter and no control
/// socket, so nothing live is saved or started. Session logs are only read.
///
/// Steps (all by default; `--bench-only launch,save,replay,stream,review,ui` picks some):
/// - launch, save, replay, stream, review: the engine paths, in BenchEngine.swift;
/// - ui: card select, the Settings Appearance section, the New Agent sheet and archive, each forcing SwiftUI's
///   update, layout and draw synchronously.
///
/// Every metric is one `name: value unit` line; `--bench-out <path>` also writes them to a file, and
/// `scripts/bench.sh` runs it several times and compares runs. `all` loads archived agents too for the ui step.
@MainActor
enum BenchRunner {
    static let steps = ["launch", "save", "replay", "stream", "chat", "review", "ui"]

    static func run() {
        let args = CommandLine.arguments
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        let only = value("--bench-only").map { Set($0.split(separator: ",").map(String.init)) } ?? Set(steps)
        let outPath = value("--bench-out")

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let out = BenchOutput()
        let data = BenchData.copy()
        defer { data.cleanup() }
        let state = Persistence(url: data.stateURL).load()
        FontSettings.shared.load(state.settings)
        FontSettings.shared.loadFamilies()

        let logs = BenchEngine.sessionLogs()
        out.comment("dashy --bench \(ISO8601DateFormatter().string(from: Date()))")
        out.comment("machine: \(cpuName()), \(ProcessInfo.processInfo.activeProcessorCount) cores")
        out.comment("steps: \(steps.filter(only.contains).joined(separator: ","))")
        out.count("data.agents", state.agents.filter { !$0.archived }.count)
        out.count("data.archived", state.agents.filter(\.archived).count)
        out.count("data.state_bytes", BenchData.size(data.stateURL), "bytes")
        out.count("data.session_logs", logs.count)
        out.count("data.largest_log_bytes", logs.first?.bytes ?? 0, "bytes")

        if only.contains("launch") { BenchEngine.launch(out, data: data, state: state) }
        if only.contains("save") { BenchEngine.save(out, data: data, state: state) }
        if only.contains("replay") { BenchEngine.replay(out, logs: logs) }
        if only.contains("stream") { BenchEngine.stream(out) }
        if only.contains("chat") { BenchEngine.chat(out) }
        if only.contains("review") { BenchEngine.review(out) }
        if only.contains("ui") { ui(out, state: state, all: args.contains("all")) }

        if let outPath { out.write(to: outPath) }
        data.cleanup()
        exit(0)
    }

    private static func cpuName() -> String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        guard size > 0 else { return "unknown" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
        return String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The interaction timings: a store with no persistence holding the real agents and their log previews.
    private static func ui(_ out: BenchOutput, state: PersistedState, all: Bool) {
        let store = AgentStore(persistence: nil)
        let sessions = state.agents.filter { all || !$0.archived }.map { r -> AgentSession in
            var r = r
            r.archived = false
            let s = AgentSession(record: r)
            if let sid = r.sessionId, let p = SessionLog.preview(sessionId: sid, cwd: r.cwd) { s.applyPreview(p) }
            return s
        }
        store.load(fixtures: sessions)
        store.settings = state.settings
        let model = AppModel(store: store)
        model.isActive = false
        model.select(store.agents.first?.id)
        out.count("ui.agents", sessions.count)
        out.count("ui.entries", sessions.map(\.entries.count).reduce(0, +))

        let size = NSSize(width: 1440, height: 900)
        let window = OffscreenWindow(size: size, styleMask: [.titled, .closable, .resizable, .fullSizeContentView])
        let host = NSHostingView(rootView: RootView().environment(model).font(Typo.ui(size: 13)).frame(width: size.width, height: size.height))
        window.contentView = host
        window.orderFrontRegardless()
        BenchEngine.settle(1)

        func time(_ body: () -> Void) -> Double {
            let t0 = CFAbsoluteTimeGetCurrent()
            body()
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            BenchEngine.settle(0.15)
            return ms
        }
        func report(_ name: String, _ xs: [Double]) {
            guard !xs.isEmpty else { return }
            out.metric("ui.\(name).median_ms", BenchEngine.median(xs), "ms")
            out.metric("ui.\(name).max_ms", xs.max()!, "ms")
        }

        // Card switching: click through every agent twice.
        let ids = store.agents.map(\.id)
        var selects: [Double] = []
        let rounds = ProcessInfo.processInfo.environment["DASHY_BENCH_ROUNDS"].flatMap(Int.init) ?? 2
        for _ in 0..<rounds { for id in ids { selects.append(time { model.select(id) }) } }
        report("select", selects)

        // Settings: build a fresh window's worth of the Appearance page (the font pickers) each time.
        var settings: [Double] = []
        for _ in 0..<3 {
            let w = OffscreenWindow(size: NSSize(width: 580, height: 680), styleMask: [.titled])
            let t0 = CFAbsoluteTimeGetCurrent()
            let h = NSHostingView(rootView: AppearancePage(target: .constant(nil)).environment(model).frame(width: 580, height: 680))
            w.contentView = h
            w.orderFrontRegardless()
            h.layoutSubtreeIfNeeded()
            w.displayIfNeeded()
            settings.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            w.orderOut(nil)
            BenchEngine.settle(0.15)
        }
        report("settings", settings)

        // New Agent sheet.
        var sheets: [Double] = []
        for _ in 0..<3 {
            sheets.append(time { model.showNewAgent = true })
            _ = time { model.showNewAgent = false }
        }
        report("new_agent", sheets)

        // Archiving: the highlighted card, a few times (nothing is saved).
        var archives: [Double] = []
        for _ in 0..<min(5, max(0, store.agents.count - 1)) {
            guard let a = store.selected else { break }
            archives.append(time {
                model.archive(a, removeWorkspace: false)
                // AppModel.archive finishes in a Task; let it run inside the measurement.
                RunLoop.main.run(until: Date().addingTimeInterval(0.001))
            })
        }
        report("archive", archives)
        window.orderOut(nil)
    }
}
