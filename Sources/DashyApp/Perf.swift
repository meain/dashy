import AppKit
import DashyCore

/// With `DASHY_PERF=1`, `Perf.mark("select")` logs how long the main thread stays busy after an action:
/// from the call until the run loop next goes idle, so SwiftUI's update, layout and draw are included.
/// Lines go to stderr and `~/Library/Logs/dashy/perf.log`.
@MainActor
enum Perf {
    static let enabled = ProcessInfo.processInfo.environment["DASHY_PERF"] == "1"

    static func mark(_ label: String) {
        guard enabled else { return }
        let t0 = CFAbsoluteTimeGetCurrent()
        // The action itself may queue more main-thread work (tasks, animations), so wait for the first idle
        // after this turn of the run loop.
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 0) { obs, _ in
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), obs, .commonModes)
            write(String(format: "%@: %.1f ms", label, (CFAbsoluteTimeGetCurrent() - t0) * 1000))
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    private static func write(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
        let url = DashyPaths.logs.appendingPathComponent("perf.log")
        let data = Data("\(ISO8601DateFormatter().string(from: Date())) \(line)\n".utf8)
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(data)
            try? h.close()
        } else {
            try? data.write(to: url)
        }
    }
}
