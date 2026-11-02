import Foundation

/// fs/read_text_file and fs/write_text_file. `line` is 1-based; `limit` is a line count.
public enum ClientFileSystem {
    public static func read(path: String, line: Int?, limit: Int?) throws -> String {
        guard path.hasPrefix("/") else { throw ACPError(code: ACPError.invalidParams, message: "path must be absolute") }
        let text: String
        do { text = try String(contentsOfFile: path, encoding: .utf8) } catch {
            throw ACPError(code: -32002, message: "cannot read \(path): \(error.localizedDescription)")
        }
        guard line != nil || limit != nil else { return text }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let start = max(0, (line ?? 1) - 1)
        guard start < lines.count else { return "" }
        let end = limit.map { min(lines.count, start + max(0, $0)) } ?? lines.count
        return lines[start..<end].joined(separator: "\n")
    }

    public static func write(path: String, content: String) throws {
        guard path.hasPrefix("/") else { throw ACPError(code: ACPError.invalidParams, message: "path must be absolute") }
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// Snapshot of a command run for the agent, used by the UI's read-only agent tabs.
public struct TerminalSnapshot: Sendable, Identifiable, Hashable {
    public var id: String
    public var command: String
    public var cwd: String
    public var output: String
    public var exit: TerminalExitStatus?
    public var startedAt: Date
}

/// ACP terminal/* support: runs commands for the agent and buffers their output.
/// (claude-agent-acp runs Bash itself, but other ACP agents use this.)
public actor AgentTerminals {
    final class Entry: @unchecked Sendable {
        let process = Process()
        let pipe = Pipe()
        // Written from the pipe callback thread, so output stays in order.
        private let lock = NSLock()
        private var buffer = Data()
        private var wasTruncated = false
        var limit: Int?

        func append(_ d: Data) {
            lock.lock()
            defer { lock.unlock() }
            buffer.append(d)
            if let limit, buffer.count > limit {
                var cut = buffer.count - limit
                // Don't split a UTF-8 sequence.
                while cut < buffer.count, (buffer[buffer.startIndex + cut] & 0xC0) == 0x80 { cut += 1 }
                buffer.removeFirst(cut)
                wasTruncated = true
            }
        }

        var output: Data { lock.withLock { buffer } }
        var truncated: Bool { lock.withLock { wasTruncated } }
        var exit: TerminalExitStatus?
        var waiters: [CheckedContinuation<TerminalExitStatus, Never>] = []
        var snapshot: TerminalSnapshot
        init(snapshot: TerminalSnapshot) { self.snapshot = snapshot }
    }

    private var entries: [String: Entry] = [:]
    private var counter = 0
    private let onChange: (@Sendable (TerminalSnapshot) -> Void)?

    public init(onChange: (@Sendable (TerminalSnapshot) -> Void)? = nil) {
        self.onChange = onChange
    }

    public func create(_ r: CreateTerminalRequest, defaultCwd: String) throws -> String {
        counter += 1
        let id = "term-\(counter)"
        let cwd = r.cwd ?? defaultCwd
        let display = ([r.command] + (r.args ?? [])).joined(separator: " ")
        let e = Entry(snapshot: TerminalSnapshot(id: id, command: display, cwd: cwd, output: "", exit: nil, startedAt: Date()))
        e.limit = r.outputByteLimit
        var env = ShellEnvironment.shared.base
        if let project = ProjectEnv.shared.cachedEnv(forCwd: cwd) { for (k, v) in project { env[k] = v } }
        for v in r.env ?? [] { env[v.name] = v.value }
        if let args = r.args, !args.isEmpty {
            if r.command.contains("/") {
                e.process.executableURL = URL(fileURLWithPath: r.command)
                e.process.arguments = args
            } else {
                e.process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                e.process.arguments = [r.command] + args
            }
        } else {
            // A bare command string: let the shell parse it.
            e.process.executableURL = URL(fileURLWithPath: "/bin/sh")
            e.process.arguments = ["-c", r.command]
        }
        e.process.environment = env
        e.process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        e.process.standardOutput = e.pipe
        e.process.standardError = e.pipe
        e.process.standardInput = FileHandle.nullDevice
        e.pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            e.append(d)
            Task { await self?.changed(id) }
        }
        e.process.terminationHandler = { [weak self] p in
            let status = TerminalExitStatus(exitCode: p.terminationReason == .exit ? Int(p.terminationStatus) : nil,
                                            signal: p.terminationReason == .uncaughtSignal ? "SIG\(p.terminationStatus)" : nil)
            Task { await self?.exited(id, status) }
        }
        try e.process.run()
        entries[id] = e
        onChange?(e.snapshot)
        return id
    }

    private func changed(_ id: String) {
        guard let e = entries[id] else { return }
        e.snapshot.output = String(decoding: e.output, as: UTF8.self)
        onChange?(e.snapshot)
    }

    private func exited(_ id: String, _ status: TerminalExitStatus) {
        guard let e = entries[id] else { return }
        // Drain whatever the callback hasn't delivered yet, in order.
        let reader = e.pipe.fileHandleForReading
        reader.readabilityHandler = nil
        if let rest = try? reader.readToEnd(), !rest.isEmpty { e.append(rest) }
        e.snapshot.output = String(decoding: e.output, as: UTF8.self)
        e.exit = status
        e.snapshot.exit = status
        onChange?(e.snapshot)
        for w in e.waiters { w.resume(returning: status) }
        e.waiters.removeAll()
    }

    private func entry(_ id: String) throws -> Entry {
        guard let e = entries[id] else { throw ACPError(code: ACPError.invalidParams, message: "unknown terminal \(id)") }
        return e
    }

    public func output(_ id: String) throws -> (output: String, truncated: Bool, exit: TerminalExitStatus?) {
        let e = try entry(id)
        return (String(decoding: e.output, as: UTF8.self), e.truncated, e.exit)
    }

    public func waitForExit(_ id: String) async throws -> TerminalExitStatus {
        let e = try entry(id)
        if let exit = e.exit { return exit }
        return await withCheckedContinuation { e.waiters.append($0) }
    }

    public func kill(_ id: String) throws {
        let e = try entry(id)
        if e.process.isRunning { e.process.terminate() }
    }

    public func release(_ id: String) throws {
        let e = try entry(id)
        if e.process.isRunning { e.process.terminate() }
        entries[id] = nil
    }

    public func killAll() {
        for e in entries.values where e.process.isRunning { e.process.terminate() }
    }
}
