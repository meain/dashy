import Foundation

public struct ShellError: Error, CustomStringConvertible, Sendable {
    public var command: String
    public var status: Int32
    public var stderr: String
    public var description: String { "\(command) exited \(status): \(stderr.trimmingCharacters(in: .whitespacesAndNewlines))" }

    /// The line of stderr worth showing: the last `error:`/`fatal:` line, else the last one that isn't a hint,
    /// else "<tool> exited N".
    public var summary: String {
        let lines = stderr.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        func isError(_ s: String) -> Bool { let l = s.lowercased(); return l.hasPrefix("error:") || l.hasPrefix("fatal:") }
        if let e = lines.last(where: isError) { return e }
        if let l = lines.last(where: { !$0.lowercased().hasPrefix("hint:") }) { return l }
        return "\(command.split(separator: " ").first.map(String.init) ?? command) exited \(status)"
    }

    /// A short message for any error: a `ShellError`'s summary, otherwise its description.
    public static func brief(_ error: Error) -> String {
        (error as? ShellError)?.summary ?? "\(error)"
    }
}

public enum Shell {
    /// How long `run` waits before it stops a tool, in seconds.
    public static let defaultTimeout: Double = 120

    /// Exit status reported for a tool stopped by `run`'s timeout (as `timeout(1)` does).
    public static let timedOutStatus: Int32 = 124

    /// Run a tool from the login PATH and return stdout. Never blocks a thread: output is
    /// collected with readability handlers and the result arrives from the termination handler.
    /// The child is terminated after `timeout` seconds (throwing a `ShellError` with `timedOutStatus`, even with
    /// `allowFailure`) or when the calling task is cancelled (throwing `CancellationError`).
    public static func run(_ tool: String, _ args: [String], cwd: String, env: [String: String] = [:],
                           allowFailure: Bool = false, timeout: Double = Shell.defaultTimeout) async throws -> String
    {
        try Task.checkCancellation()
        let p = try makeProcess(tool, args, cwd: cwd, env: env)
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let buffers = Buffers()
        out.fileHandleForReading.readabilityHandler = { h in buffers.append(h.availableData, err: false) }
        err.fileHandleForReading.readabilityHandler = { h in buffers.append(h.availableData, err: true) }
        let command = ([tool] + args).joined(separator: " ")
        let stop = StopFlags()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                p.terminationHandler = { proc in
                    out.fileHandleForReading.readabilityHandler = nil
                    err.fileHandleForReading.readabilityHandler = nil
                    // Drain what the handlers haven't delivered yet (the child's write ends are closed now).
                    buffers.append((try? out.fileHandleForReading.readToEnd()) ?? Data(), err: false)
                    buffers.append((try? err.fileHandleForReading.readToEnd()) ?? Data(), err: true)
                    let (o, e) = buffers.strings
                    switch stop.reason {
                    case .cancelled:
                        cont.resume(throwing: CancellationError())
                    case .timedOut:
                        cont.resume(throwing: ShellError(command: command, status: timedOutStatus,
                                                         stderr: e + "\nerror: timed out after \(Int(timeout)) s"))
                    case nil:
                        if proc.terminationStatus != 0 && !allowFailure {
                            cont.resume(throwing: ShellError(command: command, status: proc.terminationStatus, stderr: e))
                        } else {
                            cont.resume(returning: o)
                        }
                    }
                }
                do { try p.run() } catch {
                    p.terminationHandler = nil
                    out.fileHandleForReading.readabilityHandler = nil
                    err.fileHandleForReading.readabilityHandler = nil
                    cont.resume(throwing: error)
                    return
                }
                // Cancelled while it was starting: the handler below found nothing to stop yet.
                if stop.reason == .cancelled { p.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak p] in
                    guard let p, p.isRunning, stop.set(.timedOut) else { return }
                    p.terminate()
                }
            }
        } onCancel: {
            guard stop.set(.cancelled) else { return }
            if p.isRunning { p.terminate() }
        }
    }

    /// Why `run` stopped a child; the first reason set wins.
    final class StopFlags: @unchecked Sendable {
        enum Reason { case cancelled, timedOut }
        private let lock = NSLock()
        private var r: Reason?
        var reason: Reason? { lock.withLock { r } }
        /// Records `reason` unless one is set already; returns whether it was recorded.
        func set(_ reason: Reason) -> Bool {
            lock.withLock {
                guard r == nil else { return false }
                r = reason
                return true
            }
        }
    }

    /// Blocking variant for tests and one-off setup. stderr goes to a temp file, so there's no
    /// second reader that could starve.
    public static func runSync(_ tool: String, _ args: [String], cwd: String, env: [String: String] = [:],
                               allowFailure: Bool = false) throws -> String
    {
        let p = try makeProcess(tool, args, cwd: cwd, env: env)
        let errURL = FileManager.default.temporaryDirectory.appendingPathComponent("dashy-sh-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: errURL) }
        let errHandle = try FileHandle(forWritingTo: errURL)
        defer { try? errHandle.close() }
        let out = Pipe()
        p.standardOutput = out
        p.standardError = errHandle
        try p.run()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let stdout = String(decoding: outData, as: UTF8.self)
        if p.terminationStatus != 0 && !allowFailure {
            let stderr = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
            throw ShellError(command: ([tool] + args).joined(separator: " "), status: p.terminationStatus, stderr: stderr)
        }
        return stdout
    }

    private static func makeProcess(_ tool: String, _ args: [String], cwd: String, env: [String: String]) throws -> Process {
        guard let exe = ShellEnvironment.shared.which(tool) else {
            throw ShellError(command: tool, status: 127, stderr: "\(tool) not found on PATH")
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        var e = ShellEnvironment.shared.base
        // Hooks and scripts the tool runs see the project's direnv env once an agent there has loaded it.
        // The tool itself was resolved on the login PATH above, so its version doesn't change.
        if let project = ProjectEnv.shared.cachedEnv(forCwd: cwd) { for (k, v) in project { e[k] = v } }
        e["NO_COLOR"] = "1"
        e["GIT_PAGER"] = "cat"
        e["JJ_PAGER"] = ""
        for (k, v) in env { e[k] = v }
        p.environment = e
        p.standardInput = FileHandle.nullDevice
        return p
    }

    final class Buffers: @unchecked Sendable {
        private let lock = NSLock()
        private var out = Data()
        private var err = Data()
        func append(_ d: Data, err isErr: Bool) {
            guard !d.isEmpty else { return }
            lock.lock()
            if isErr { err.append(d) } else { out.append(d) }
            lock.unlock()
        }
        var strings: (String, String) {
            lock.lock()
            defer { lock.unlock() }
            return (String(decoding: out, as: UTF8.self), String(decoding: err, as: UTF8.self))
        }
    }
}
