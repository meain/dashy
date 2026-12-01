import Foundation

/// One `!command` run from the composer: what the user sees (the whole output) and what the agent gets
/// (`contextText`: the command, cwd, exit code and a capped head and tail of the output).
public struct ShellRun: Sendable, Hashable, Identifiable {
    public var id: String
    public var command: String
    public var cwd: String
    public var exitCode: Int32
    public var seconds: Double
    /// The output as the user reads it: complete (up to `BangShell.displayBytes`, the end of it past that).
    public var output: String
    public var totalLines: Int
    /// The whole output on disk, under /tmp.
    public var path: String
    /// The agent got a cut version and a pointer to `path`.
    public var truncated: Bool
    public var timedOut: Bool
    public var contextText: String

    public var succeeded: Bool { exitCode == 0 }

    public init(id: String, command: String, cwd: String, exitCode: Int32, seconds: Double, output: String, totalLines: Int,
                path: String, truncated: Bool, timedOut: Bool, contextText: String)
    {
        self.id = id
        self.command = command
        self.cwd = cwd
        self.exitCode = exitCode
        self.seconds = seconds
        self.output = output
        self.totalLines = totalLines
        self.path = path
        self.truncated = truncated
        self.timedOut = timedOut
        self.contextText = contextText
    }
}

public enum BangShell {
    /// Lines (and bytes) of output that go to the agent; past either, only the first `headLines` and the end remain.
    public static let contextLines = 200
    public static let headLines = 20
    public static let contextBytes = 20_000
    /// How much of the output the transcript card keeps in memory; the file has all of it.
    public static let displayBytes = 300_000
    public static let timeout: Double = 120
    public static let root = "/tmp/dashy-bang"

    /// The command in a prompt that starts with `!`, nil for anything else (including `\!`, which is a literal bang,
    /// and a bare `!`).
    public static func command(in prompt: String) -> String? {
        guard prompt.hasPrefix("!") else { return nil }
        let rest = prompt.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? nil : rest
    }

    /// Run `command` with zsh in `cwd` (stdout and stderr merged, in order), keep the full output in a file and
    /// build both views of it. Never throws: a failure to start is a run with exit code 127.
    public static func run(_ command: String, cwd: String, timeout: Double = BangShell.timeout) async -> ShellRun {
        sweepOld()
        let id = String(UUID().uuidString.prefix(8)).lowercased()
        let dir = "\(root)/\(id)"
        let path = "\(dir)/out.txt"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: path, contents: nil)
        let started = Date()
        var exit: Int32 = 127
        var timedOut = false
        var startError: String?
        if let file = FileHandle(forWritingAtPath: path) {
            let result = await execute(command, cwd: cwd, file: file, timeout: timeout)
            try? file.close()
            exit = result.exit
            timedOut = result.timedOut
            startError = result.error
        }
        if let e = startError { try? e.write(toFile: path, atomically: true, encoding: .utf8) }
        let data = (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()
        var text = clean(String(decoding: data.suffix(displayBytes), as: UTF8.self))
        if timedOut { text += (text.hasSuffix("\n") || text.isEmpty ? "" : "\n") + "[stopped after \(Int(timeout)) s]\n" }
        let total = lineCount(text)
        let (shown, omitted) = cut(text)
        let run = ShellRun(id: id, command: command, cwd: cwd, exitCode: exit, seconds: Date().timeIntervalSince(started),
                           output: text, totalLines: total, path: path, truncated: omitted > 0, timedOut: timedOut,
                           contextText: "")
        var out = run
        out.contextText = context(run, shown: shown, omitted: omitted)
        return out
    }

    // MARK: Output shaping

    /// Colour and cursor sequences some tools print regardless of NO_COLOR.
    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r\n", with: "\n")
    }

    static func lineCount(_ s: String) -> Int {
        s.isEmpty ? 0 : s.split(separator: "\n", omittingEmptySubsequences: false).count - (s.hasSuffix("\n") ? 1 : 0)
    }

    /// The output as the agent gets it and how many lines were left out: all of it when it fits, else the
    /// first `headLines` and the newest lines up to the line and byte caps.
    static func cut(_ s: String) -> (text: String, omitted: Int) {
        var lines = s.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        guard lines.count > contextLines || s.utf8.count > contextBytes else { return (s, 0) }
        let head = Array(lines.prefix(headLines))
        var tail = Array(lines.dropFirst(headLines).suffix(contextLines - headLines))
        var bytes = (head + tail).reduce(0) { $0 + $1.utf8.count + 1 }
        while bytes > contextBytes, tail.count > 1 {
            bytes -= tail.removeFirst().utf8.count + 1
        }
        let omitted = lines.count - head.count - tail.count
        guard omitted > 0 else { return (s, 0) }
        return ((head + ["… \(omitted) lines omitted …"] + tail).joined(separator: "\n") + "\n", omitted)
    }

    static func context(_ run: ShellRun, shown: String, omitted: Int) -> String {
        var s = "User ran a shell command themselves (not through you):\n$ \(run.command)\ncwd: \(run.cwd)\n"
        s += run.timedOut ? "exit code: \(run.exitCode) (stopped after \(Int(timeout)) s)\n" : "exit code: \(run.exitCode)\n"
        if omitted > 0 {
            s += "output truncated (\(omitted) of \(run.totalLines) lines omitted); the full output is in \(run.path), read it if you need more.\n"
        }
        s += "---\n"
        s += shown.isEmpty ? "(no output)\n" : (shown.hasSuffix("\n") ? shown : shown + "\n")
        return s
    }

    // MARK: Process

    private struct Outcome { var exit: Int32; var timedOut: Bool; var error: String? }

    private static func execute(_ command: String, cwd: String, file: FileHandle, timeout: Double) async -> Outcome {
        let p: Process
        do { p = try Shell.makeProcess("zsh", ["-c", command], cwd: cwd, env: [:]) } catch {
            return Outcome(exit: 127, timedOut: false, error: "\(error)\n")
        }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        let stop = Shell.StopFlags()
        let lock = NSLock()
        let write: @Sendable (Data) -> Void = { d in
            guard !d.isEmpty else { return }
            lock.withLock { try? file.write(contentsOf: d) }
        }
        pipe.fileHandleForReading.readabilityHandler = { h in write(h.availableData) }
        return await withCheckedContinuation { (cont: CheckedContinuation<Outcome, Never>) in
            p.terminationHandler = { proc in
                pipe.fileHandleForReading.readabilityHandler = nil
                write((try? pipe.fileHandleForReading.readToEnd()) ?? Data())
                let timedOut = stop.reason == .timedOut
                cont.resume(returning: Outcome(exit: timedOut ? Shell.timedOutStatus : proc.terminationStatus,
                                               timedOut: timedOut, error: nil))
            }
            do { try p.run() } catch {
                p.terminationHandler = nil
                pipe.fileHandleForReading.readabilityHandler = nil
                cont.resume(returning: Outcome(exit: 127, timedOut: false, error: "\(error)\n"))
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak p] in
                guard let p, p.isRunning, stop.set(.timedOut) else { return }
                p.terminate()
            }
        }
    }

    // MARK: Cleanup

    private static let swept = SweepOnce()
    private final class SweepOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool { lock.withLock { let was = done; done = true; return !was } }
    }

    /// Output folders older than a day go, once per launch.
    private static func sweepOld() {
        guard swept.claim() else { return }
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-86_400)
        for name in (try? fm.contentsOfDirectory(atPath: root)) ?? [] {
            let p = "\(root)/\(name)"
            if let d = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date, d < cutoff {
                try? fm.removeItem(atPath: p)
            }
        }
    }
}
