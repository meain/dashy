import Foundation
import DashyCore

/// Catches freezes while they happen. A background thread pings the main queue twice a second; when a ping
/// stays unanswered for `threshold` seconds, it runs `/usr/bin/sample` on this process (which works while the
/// main thread is stuck) and writes the stacks to `~/Library/Logs/dashy/hangs/hang-<time>.txt`. When the main
/// thread answers again, `hangs.log` gets one line with the total stall. Costs one tiny main-queue block per
/// 0.5 s; `DASHY_HANG_WATCHDOG=0` turns it off; `=test` freezes the main thread for 4 s after launch.
final class HangWatchdog: @unchecked Sendable {
    static let shared = HangWatchdog()
    static let threshold: TimeInterval = 0.75
    private static let keep = 30

    private let lock = NSLock()
    private var outstandingSince: TimeInterval?   // uptime of the oldest unanswered ping
    private var started = false

    private var dir: URL { DashyPaths.logs.appendingPathComponent("hangs") }

    func start() {
        guard ProcessInfo.processInfo.environment["DASHY_HANG_WATCHDOG"] != "0" else { return }
        lock.lock(); defer { lock.unlock() }
        guard !started else { return }
        started = true
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if ProcessInfo.processInfo.environment["DASHY_HANG_WATCHDOG"] == "test" {   // freeze the main thread once, to check the capture
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { Thread.sleep(forTimeInterval: 4) }
        }
        let t = Thread { [self] in loop() }
        t.name = "dashy.hang-watchdog"
        t.qualityOfService = .utility
        t.start()
    }

    private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func loop() {
        var sampledThisHang = false
        var hangStart: TimeInterval?
        while true {
            lock.lock()
            if outstandingSince == nil {
                outstandingSince = now()
                lock.unlock()
                DispatchQueue.main.async { [self] in
                    lock.lock(); outstandingSince = nil; lock.unlock()
                }
            } else { lock.unlock() }

            Thread.sleep(forTimeInterval: 0.5)

            lock.lock(); let since = outstandingSince; lock.unlock()
            if let since {
                let stalled = now() - since
                if stalled >= Self.threshold {
                    if hangStart == nil { hangStart = since }
                    if !sampledThisHang {
                        sampledThisHang = true
                        capture(stalledFor: stalled)
                    }
                }
            } else if let start = hangStart {
                // Recovered. The ping that just got answered was sent at the end of the stall.
                log(String(format: "main thread blocked for about %.1f s", now() - start))
                hangStart = nil
                sampledThisHang = false
            }
        }
    }

    private func capture(stalledFor: TimeInterval) {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let file = dir.appendingPathComponent("hang-\(stamp).txt")
        log(String(format: "main thread unresponsive for %.1f s, sampling to %@", stalledFor, file.lastPathComponent))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        p.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "5", "10", "-file", file.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run(); p.waitUntilExit() } catch { log("sample failed: \(error)") }
        prune()
    }

    private func prune() {
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("hang-") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for f in files.dropLast(Self.keep) { try? FileManager.default.removeItem(at: f) }
    }

    private func log(_ line: String) {
        let url = DashyPaths.logs.appendingPathComponent("hangs.log")
        let data = Data("\(ISO8601DateFormatter().string(from: Date())) \(line)\n".utf8)
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: url)
        }
    }
}
