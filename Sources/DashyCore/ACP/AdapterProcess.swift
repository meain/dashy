import Foundation

public struct AdapterConfig: Sendable {
    public var adapterPath: String
    public var claudePath: String?
    public var cwd: String
    public var extraEnv: [String: String]
    public var logName: String
    /// Arguments after the executable (`opencode acp`; Claude's adapter takes none).
    public var arguments: [String]
    /// Claude's launch rules: no `ANTHROPIC_API_KEY` or nested-session variables in the child env.
    public var claudeEnv: Bool
    /// Names the agent in errors ("OpenCode not found").
    public var providerName: String

    public init(adapterPath: String, claudePath: String?, cwd: String, extraEnv: [String: String] = [:],
                logName: String, arguments: [String] = [], claudeEnv: Bool = true, providerName: String = "Claude Code")
    {
        self.adapterPath = adapterPath
        self.claudePath = claudePath
        self.cwd = cwd
        self.extraEnv = extraEnv
        self.logName = logName
        self.arguments = arguments
        self.claudeEnv = claudeEnv
        self.providerName = providerName
    }

    /// The launch config for `provider`, or what's missing. `claudeOverride` is the `claude` CLI path (Claude only).
    public static func discover(provider: Provider, cwd: String, logName: String, claudeOverride: String? = nil) throws -> AdapterConfig {
        switch provider.kind {
        case .claude:
            var c = try discover(cwd: cwd, logName: logName, adapterOverride: provider.command, claudeOverride: claudeOverride)
            c.extraEnv = provider.environment
            return c
        case .opencode:
            guard let exe = ToolDiscovery.opencode(override: provider.command) else {
                throw ACPError(code: -1, message: "OpenCode not found. Install it, or set its path in Settings › Providers.")
            }
            // Dashy's permission levels are agents in the process's inline config. A config the user set themselves wins.
            var env = provider.environment
            if env[OpenCodeModes.configEnvKey] == nil { env[OpenCodeModes.configEnvKey] = OpenCodeModes.configContent }
            return AdapterConfig(adapterPath: exe, claudePath: nil, cwd: cwd, extraEnv: env, logName: logName,
                                 arguments: provider.arguments, claudeEnv: false, providerName: provider.name)
        case .custom:
            guard let cmd = provider.command, let exe = ToolDiscovery.tool(cmd, override: cmd) else {
                throw ACPError(code: -1, message: "\(provider.name): command not found. Set it in Settings › Providers.")
            }
            return AdapterConfig(adapterPath: exe, claudePath: nil, cwd: cwd, extraEnv: provider.environment, logName: logName,
                                 arguments: provider.arguments, claudeEnv: false, providerName: provider.name)
        }
    }

    /// Discover the adapter and claude binaries, or explain what's missing.
    public static func discover(cwd: String, logName: String, adapterOverride: String? = nil,
                                claudeOverride: String? = nil) throws -> AdapterConfig
    {
        guard let adapter = ToolDiscovery.adapter(override: adapterOverride) else {
            throw ACPError(code: -1, message: "claude-agent-acp not found. Run scripts/install-adapter.sh or set its path in Settings.")
        }
        return AdapterConfig(adapterPath: adapter, claudePath: ToolDiscovery.claude(override: claudeOverride),
                             cwd: cwd, logName: logName)
    }
}

/// One `claude-agent-acp` subprocess. stdout carries the protocol; stderr goes to a log
/// file and a small ring buffer used to explain crashes in the UI.
public final class AdapterProcess: @unchecked Sendable {
    public let config: AdapterConfig
    public let logURL: URL
    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let lock = NSLock()
    private var stderrTail: [String] = []
    private var logHandle: FileHandle?
    private var onExit: (@Sendable (Int32) -> Void)?

    public init(config: AdapterConfig) {
        self.config = config
        let safe = config.logName.replacingOccurrences(of: "/", with: "_")
        logURL = DashyPaths.logs.appendingPathComponent("\(safe).log")
    }

    public var stdout: FileHandle { stdoutPipe.fileHandleForReading }
    public var stdin: FileHandle { stdinPipe.fileHandleForWriting }
    public var pid: Int32 { process.processIdentifier }
    public var isRunning: Bool { process.isRunning }

    public var recentStderr: String {
        lock.lock()
        defer { lock.unlock() }
        return stderrTail.joined(separator: "\n")
    }

    public func start(onExit: @escaping @Sendable (Int32) -> Void) throws {
        self.onExit = onExit
        var env = config.claudeEnv ? ShellEnvironment.shared.base : ShellEnvironment.shared.plainBase
        if let claude = config.claudePath { env["CLAUDE_CODE_EXECUTABLE"] = claude }
        for (k, v) in config.extraEnv { env[k] = v }

        process.executableURL = URL(fileURLWithPath: config.adapterPath)
        process.arguments = config.arguments
        process.environment = env
        process.currentDirectoryURL = URL(fileURLWithPath: config.cwd)
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        Self.rotateLog(at: logURL)
        Self.removeStaleAgentLogs(in: logURL.deletingLastPathComponent())
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        logHandle = try? FileHandle(forWritingTo: logURL)
        _ = try? logHandle?.seekToEnd()
        writeLog("--- start \(Date()) \(config.adapterPath) cwd=\(config.cwd)\n")

        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            self?.captureStderr(data)
        }
        process.terminationHandler = { [weak self] p in
            self?.writeLog("--- exit status=\(p.terminationStatus)\n")
            self?.onExit?(p.terminationStatus)
        }
        try process.run()
    }

    /// Move a log over `maxBytes` aside to `<name>.1` (replacing the previous one).
    public static func rotateLog(at url: URL, maxBytes: Int = 4_000_000) {
        let fm = FileManager.default
        guard let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > maxBytes else { return }
        let old = url.appendingPathExtension("1")
        try? fm.removeItem(at: old)
        try? fm.moveItem(at: url, to: old)
    }

    /// True for `<UUID>.log`, the per-agent logs from before the shared adapter.
    public static func isStaleAgentLog(_ name: String) -> Bool {
        guard name.hasSuffix(".log") else { return false }
        return UUID(uuidString: String(name.dropLast(4))) != nil
    }

    /// Delete the old per-agent logs in `dir`.
    public static func removeStaleAgentLogs(in dir: URL) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where isStaleAgentLog(name) {
            try? fm.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    public func writeLog(_ s: String) {
        lock.lock()
        defer { lock.unlock() }
        try? logHandle?.write(contentsOf: Data(s.utf8))
    }

    private func captureStderr(_ data: Data) {
        lock.lock()
        try? logHandle?.write(contentsOf: data)
        let text = String(decoding: data, as: UTF8.self)
        stderrTail.append(contentsOf: text.split(separator: "\n").map(String.init))
        if stderrTail.count > 40 { stderrTail.removeFirst(stderrTail.count - 40) }
        lock.unlock()
    }

    public func terminate() {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.process.isRunning == true { kill(pid, SIGKILL) }
        }
    }
}
