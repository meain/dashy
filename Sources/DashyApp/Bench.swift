import AppKit
import DashyCore
import SwiftUI

/// `dashy --bench` times the slow interactions against your real agents, read-only: it loads `state.json`
/// and the session logs into a store with no persistence and no adapter, so nothing is saved or started.
/// Each step forces SwiftUI's update, layout and draw synchronously and reports the time it took.
@MainActor
enum BenchRunner {
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let state = Persistence().load()
        FontSettings.shared.load(state.settings)
        FontSettings.shared.loadFamilies()
        let store = AgentStore(persistence: nil)
        // `--bench all` also loads archived agents as active ones, for a bigger grid.
        let all = CommandLine.arguments.contains("all")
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
        print("agents: \(sessions.count), entries: \(sessions.map(\.entries.count).reduce(0, +))")

        let size = NSSize(width: 1440, height: 900)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: RootView().environment(model).font(Typo.ui(size: 13)).frame(width: size.width, height: size.height))
        window.contentView = host
        window.orderFrontRegardless()
        settle(1)

        func time(_ label: String, _ body: () -> Void) -> Double {
            let t0 = CFAbsoluteTimeGetCurrent()
            body()
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            settle(0.15)
            return ms
        }
        func report(_ label: String, _ xs: [Double]) {
            guard !xs.isEmpty else { return }
            let s = xs.sorted()
            print(String(format: "%-16@ n=%2d  median %7.1f ms  max %7.1f ms", label as NSString, xs.count, s[s.count / 2], s.last!))
        }

        // Card switching: click through every agent twice.
        let ids = store.agents.map(\.id)
        var selects: [Double] = []
        let rounds = ProcessInfo.processInfo.environment["DASHY_BENCH_ROUNDS"].flatMap(Int.init) ?? 2
        for _ in 0..<rounds { for id in ids { selects.append(time("select") { model.select(id) }) } }
        report("select", selects)

        // Settings: build a fresh window's worth of the Appearance section (the font pickers) each time.
        var settings: [Double] = []
        for _ in 0..<3 {
            let w = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 580, height: 680), styleMask: [.titled], backing: .buffered, defer: false)
            let t0 = CFAbsoluteTimeGetCurrent()
            let h = NSHostingView(rootView: Form { AppearanceSection() }.formStyle(.grouped).environment(model).frame(width: 580, height: 680))
            w.contentView = h
            w.orderFrontRegardless()
            h.layoutSubtreeIfNeeded()
            w.displayIfNeeded()
            settings.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            w.orderOut(nil)
            settle(0.15)
        }
        report("settings", settings)

        // New Agent sheet.
        var sheets: [Double] = []
        for _ in 0..<3 {
            sheets.append(time("new agent") { model.showNewAgent = true })
            _ = time("close") { model.showNewAgent = false }
        }
        report("new agent", sheets)

        // Archiving: the highlighted card, a few times (nothing is saved).
        var archives: [Double] = []
        for _ in 0..<min(5, max(0, store.agents.count - 1)) {
            guard let a = store.selected else { break }
            archives.append(time("archive") {
                model.archive(a, removeWorkspace: false)
                // AppModel.archive finishes in a Task; let it run inside the measurement.
                RunLoop.main.run(until: Date().addingTimeInterval(0.001))
            })
        }
        report("archive", archives)
        exit(0)
    }

    private static func settle(_ seconds: TimeInterval) {
        let until = Date().addingTimeInterval(seconds)
        while Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }
}
