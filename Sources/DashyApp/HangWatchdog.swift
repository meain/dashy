import Foundation
import DashyCore

/// Records what the main thread was doing when the UI stalls (Settings → Debugging).
///
/// A background thread pings the main queue four times a second. A ping that stays unanswered for 0.4 s starts
/// a stall: from then on the thread reads the main thread's call stack every 0.25 s (`ThreadStack`, in
/// microseconds, so even a one-second stall is caught while it happens). A stall of at least `threshold`
/// is written to `hangs/hang-<time>.txt` when the main thread answers again, with one tab-separated line in
/// `hangs.log`. Stalls over 2 s also get a `sample` of every thread in `hang-<time>.sample.txt`, run on its own
/// thread so it never lengthens the measured stall. Costs one tiny main-queue block per 0.25 s.
///
/// `DASHY_HANG_WATCHDOG=0` keeps it off whatever the setting says; `=test` freezes the main thread for 4 s
/// shortly after launch, to check the capture.
final class HangWatchdog: @unchecked Sendable {
    static let shared = HangWatchdog()
    /// A stall this long (seconds) is recorded; shorter ones are dropped.
    static let threshold: TimeInterval = 0.75
    static let firstSnapshot: TimeInterval = 0.4
    static let snapshotEvery: TimeInterval = 0.25
    static let sampleAfter: TimeInterval = 2.0
    private static let maxSnapshots = 48
    private static let keepFiles = 30
    /// Posted on the main queue after a stall has been written.
    static let didRecord = Notification.Name("dashy.hangWatchdog.didRecord")
    static let forcedOff = ProcessInfo.processInfo.environment["DASHY_HANG_WATCHDOG"] == "0"

    private let lock = NSLock()
    private var enabled = true
    private var outstandingSince: TimeInterval?   // uptime when the oldest unanswered ping was sent
    private var lastAnswer: TimeInterval = 0      // uptime when the main thread last answered
    private var started = false
    private var target: ThreadStackTarget?
    private let buffer = UnsafeMutablePointer<UInt>.allocate(capacity: ThreadStack.capacity)

    static var directory: URL { DashyPaths.logs.appendingPathComponent("hangs") }
    private static var logURL: URL { DashyPaths.logs.appendingPathComponent("hangs.log") }

    /// Starts the watcher thread. Call once, on the main thread (it watches the thread it is called from).
    func start(enabled: Bool) {
        precondition(Thread.isMainThread)
        lock.lock(); defer { lock.unlock() }
        self.enabled = enabled
        guard !started else { return }
        started = true
        target = .current()
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        if ProcessInfo.processInfo.environment["DASHY_HANG_WATCHDOG"] == "test" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { Thread.sleep(forTimeInterval: 4) }
        }
        let t = Thread { [self] in loop() }
        t.name = "dashy.hang-watchdog"
        t.qualityOfService = .utility
        t.start()
    }

    func setEnabled(_ on: Bool) {
        lock.lock(); enabled = on; lock.unlock()
    }

    private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: Watching

    private final class Stall {
        let since: TimeInterval
        let stamp: String
        var snapshots: [(age: TimeInterval, frames: [UInt])] = []
        var nextSnapshotAge: TimeInterval = HangWatchdog.firstSnapshot
        var announced = false
        var sampled = false
        init(since: TimeInterval) {
            self.since = since
            stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        }
    }

    private func loop() {
        var stall: Stall?
        while true {
            lock.lock()
            let on = enabled && !Self.forcedOff
            let since = outstandingSince
            let answered = lastAnswer
            if !on { outstandingSince = nil }
            lock.unlock()

            guard on else {
                stall = nil
                Thread.sleep(forTimeInterval: 1)
                continue
            }

            if let since {
                let age = now() - since
                if age >= Self.firstSnapshot {
                    let s = stall ?? Stall(since: since)
                    stall = s
                    watch(s, age: age)
                }
                Thread.sleep(forTimeInterval: 0.05)
            } else {
                if let s = stall {
                    finish(s, answeredAt: answered)
                    stall = nil
                }
                lock.lock(); outstandingSince = now(); lock.unlock()
                DispatchQueue.main.async { [self] in
                    lock.lock(); lastAnswer = now(); outstandingSince = nil; lock.unlock()
                }
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
    }

    private func watch(_ s: Stall, age: TimeInterval) {
        if age >= s.nextSnapshotAge, s.snapshots.count < Self.maxSnapshots, let target {
            s.nextSnapshotAge = age + Self.snapshotEvery
            let n = ThreadStack.capture(target, into: buffer, capacity: ThreadStack.capacity)
            if n > 0 { s.snapshots.append((age, Array(UnsafeBufferPointer(start: buffer, count: n)))) }
        }
        if age >= Self.threshold, !s.announced {
            s.announced = true
            log(String(format: "stalling\t%.1f", age))
        }
        if age >= Self.sampleAfter, !s.sampled {
            s.sampled = true
            let file = Self.directory.appendingPathComponent("hang-\(s.stamp).sample.txt")
            let t = Thread { Self.runSample(into: file) }
            t.qualityOfService = .utility
            t.start()
        }
    }

    private func finish(_ s: Stall, answeredAt: TimeInterval) {
        let duration = answeredAt - s.since
        guard duration >= Self.threshold else { return }
        let name = "hang-\(s.stamp).txt"
        let (text, top) = Self.report(s, duration: duration)
        try? text.write(to: Self.directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
        log(String(format: "frozen\t%.1f\t%@\t%@", duration, name, top))
        Self.prune()
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didRecord, object: nil) }
    }

    /// The file's text and the Dashy function the main thread was most often in.
    private static func report(_ s: Stall, duration: TimeInterval) -> (String, String) {
        var out = "Main thread stalled for about \(String(format: "%.1f", duration)) s (measured by a ping, so give or take 0.25 s).\n"
        out += "Started \(s.stamp). Stacks are the main thread, innermost frame first, taken every 0.25 s; the first one is "
        out += "\(String(format: "%.1f", s.snapshots.first?.age ?? 0)) s into the stall.\n"
        out += "Resolve a line number with: atos -o <path to the dashy binary> -l <base> <address>\n"
        var topCounts: [String: Int] = [:]
        var previous: [String] = []
        for snap in s.snapshots {
            let lines = ThreadStack.symbolicate(snap.frames)
            out += String(format: "\n--- %.2f s\n", snap.age)
            if lines == previous { out += "(same as above)\n" } else { out += lines.enumerated().map { "\($0.offset)  \($0.element)" }.joined(separator: "\n") + "\n" }
            previous = lines
            if let f = lines.first(where: { $0.hasPrefix("dashy  ") }) { topCounts[symbol(of: f), default: 0] += 1 }
        }
        let top = topCounts.max { $0.value < $1.value }?.key ?? "unknown"
        return (out, top)
    }

    /// `symbol` from a "dashy  symbol + offset  [..]" line.
    private static func symbol(of line: String) -> String {
        var t = String(line.dropFirst("dashy  ".count))
        if let r = t.range(of: " + ") { t = String(t[..<r.lowerBound]) }
        return t
    }

    private static func runSample(into file: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        p.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "3", "10", "-file", file.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run(); p.waitUntilExit() } catch {}
    }

    // MARK: Files

    private static func prune() {
        let files = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("hang-") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for f in files.dropLast(keepFiles) { try? FileManager.default.removeItem(at: f) }
    }

    private func log(_ line: String) {
        let data = Data("\(ISO8601DateFormatter().string(from: Date()))\t\(line)\n".utf8)
        let url = Self.logURL
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 200_000,
           let old = try? String(contentsOf: url, encoding: .utf8) {
            try? old.split(separator: "\n").suffix(200).joined(separator: "\n").appending("\n").write(to: url, atomically: true, encoding: .utf8)
        }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: url)
        }
    }

    // MARK: Reading back (Settings → Debugging)

    struct Freeze: Equatable {
        let date: Date
        let seconds: Double
        let file: String
        let top: String
    }

    /// The newest recorded stall, from `hangs.log`.
    static func lastFreeze() -> Freeze? {
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return nil }
        let f = ISO8601DateFormatter()
        for line in text.split(separator: "\n").reversed() {
            let c = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard c.count >= 5, c[1] == "frozen", let d = f.date(from: String(c[0])), let s = Double(c[2]) else { continue }
            return Freeze(date: d, seconds: s, file: String(c[3]), top: String(c[4]))
        }
        return nil
    }

    /// What Settings → Debugging → "Copy agent instructions" puts on the clipboard.
    static func agentInstructions() -> String {
        let logs = Format.tildify(DashyPaths.logs.path)
        let binary = Bundle.main.executablePath.map(Format.tildify) ?? "<the dashy binary>"
        return """
        Dashy has a freeze watchdog. Investigate my latest freeze. Do not change any code until I approve.

        Logs for this Dashy instance, in \(logs):
        - hangs.log: tab-separated lines. "stalling" when the UI has been stuck for 0.75 s, "frozen" when it recovers (time, seconds, file, the Dashy function the main thread was mostly in).
        - hangs/hang-<time>.txt: the main thread's call stack every 0.25 s during the stall, innermost frame first.
        - hangs/hang-<time>.sample.txt: a `sample` of every thread, only for stalls over 2 s.

        How to read them:
        1. Take the newest "frozen" line in hangs.log, or the time I give you.
        2. Open its hang file. Find the Dashy frames (image "dashy") and follow the stack up to the call that blocks: a synchronous XPC or audio call, file or process work, a lock, or heavy layout.
        3. Resolve line numbers with `atos -o \(binary) -l <base> <address>`, using the base and address printed on each line.
        4. If every stack is idle (the run loop waiting for events), the freeze ended before it was captured. Use `log show --start <time> --end <time> --predicate 'process == "dashy"'` around the stall to see what the process was doing.
        5. If the machine itself was stalled, check `uptime`, `memory_pressure` and the top CPU users.

        Report the call chain, the Dashy source line, why it runs on the main thread, and a proposed fix.
        """
    }
}
