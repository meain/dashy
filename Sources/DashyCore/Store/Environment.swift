import Foundation

/// The process environment for everything dashy spawns. GUI apps launched from Finder
/// don't inherit the login shell's PATH (nix, homebrew, ~/.local/bin), so resolve it once.
public final class ShellEnvironment: @unchecked Sendable {
    public static let shared = ShellEnvironment()

    private let lock = NSLock()
    private var cachedPath: String?

    /// The login shell's PATH. The first read runs the shell (up to 5 s): call `warm()` at launch so it is
    /// ready before anything needs it, and avoid the first read on the main thread.
    public var path: String {
        lock.lock()
        defer { lock.unlock() }
        if let cachedPath { return cachedPath }
        let p = ShellEnvironment.resolveLoginPath() ?? ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        cachedPath = p
        return p
    }

    /// Resolve `path` on a background thread now, so later reads (often on the main thread) find it cached.
    public func warm() {
        Thread.detachNewThread { _ = ShellEnvironment.shared.path }
    }

    /// True once `path` is resolved (tests).
    public var isResolved: Bool { lock.withLock { cachedPath != nil } }

    /// Base environment for child processes: our own environment with the login PATH.
    public var base: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = path
        // Don't leak an API key that would silently switch billing away from the user's login.
        env.removeValue(forKey: "ANTHROPIC_API_KEY")
        // Nested Claude Code sessions refuse to start if they think they're inside another one.
        env.removeValue(forKey: "CLAUDECODE")
        env.removeValue(forKey: "CLAUDE_CODE_ENTRYPOINT")
        return env
    }

    /// The environment for a provider that isn't Claude: ours with the login PATH, nothing removed.
    public var plainBase: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = path
        return env
    }

    public func which(_ name: String) -> String? {
        if name.contains("/") { return ShellEnvironment.isExecutable(name) ? name : nil }
        for dir in path.split(separator: ":") {
            let candidate = "\(dir)/\(name)"
            if ShellEnvironment.isExecutable(candidate) { return candidate }
        }
        return nil
    }

    /// Executable regular file (directories have the x bit too, e.g. ~/.local/bin/git/ script folders).
    public static func isExecutable(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }

    static func resolveLoginPath() -> String? {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = ["-l", "-c", "printf '%s' \"$PATH\""]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        // Woken by the exit itself instead of polling, which added up to 20 ms to a ~10 ms probe.
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        do { try p.run() } catch { return nil }
        if exited.wait(timeout: .now() + 5) == .timedOut { p.terminate(); return nil }
        let s = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }
}

public enum DashyPaths {
    /// The primary instance's data folder. The adapter install always lives here, even for a debug instance.
    public static var primaryAppSupport: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("dashy", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A debug instance keeps its own folder (`dashy-debug`): its own `state.json`, remote devices and socket.
    public static var appSupport: URL {
        guard isDebugInstance else { return primaryAppSupport }
        let dir = primaryAppSupport.deletingLastPathComponent().appendingPathComponent("dashy-debug", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A second instance (`make debug-open`): `DASHY_DEBUG=1`, or the "Dashy Debug" bundle (id ends in `.debug`).
    /// It has its own data (`appSupport`) and logs, and only shares the adapter install and Claude's session logs.
    public static var isDebugInstance: Bool {
        ProcessInfo.processInfo.environment["DASHY_DEBUG"] == "1" || (Bundle.main.bundleIdentifier ?? "").hasSuffix(".debug")
    }

    public static var logs: URL {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent(isDebugInstance ? "Logs/dashy-debug" : "Logs/dashy", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static var bundledAdapter: String {
        primaryAppSupport.appendingPathComponent("adapter/node_modules/.bin/claude-agent-acp").path
    }
}

public enum ToolDiscovery {
    /// Adapter lookup order: explicit override → DASHY_ADAPTER → installed by scripts/install-adapter.sh → PATH.
    public static func adapter(override: String? = nil) -> String? {
        let env = ProcessInfo.processInfo.environment
        for candidate in [override, env["DASHY_ADAPTER"], DashyPaths.bundledAdapter].compactMap({ $0 })
        where !candidate.isEmpty {
            let expanded = (candidate as NSString).expandingTildeInPath
            if ShellEnvironment.isExecutable(expanded) { return expanded }
        }
        return ShellEnvironment.shared.which("claude-agent-acp")
    }

    public static func claude(override: String? = nil) -> String? { tool("claude", override: override) }
    public static func opencode(override: String? = nil) -> String? { tool("opencode", override: override) }
    public static func gh(override: String? = nil) -> String? { tool("gh", override: override) }
    public static func jira(override: String? = nil) -> String? { tool("jira", override: override) }
    public static func confluence(override: String? = nil) -> String? { tool("confluence", override: override) }

    /// An explicit path if it's executable, else `name` on the login PATH.
    public static func tool(_ name: String, override: String? = nil) -> String? {
        if let o = override, !o.isEmpty {
            let expanded = (o as NSString).expandingTildeInPath
            if ShellEnvironment.isExecutable(expanded) { return expanded }
        }
        return ShellEnvironment.shared.which(name)
    }
}
