import Compression
import CryptoKit
import Foundation

/// A project's direnv environment, as `direnv export json` reports it.
public struct ProjectEnvSnapshot: Sendable, Equatable {
    /// Directory that holds the `.envrc`.
    public var root: String
    /// Variables to add on top of the login environment (PATH is already merged).
    public var env: [String: String]
    /// Files direnv watches, with the mtime they had when the env was loaded (0 = didn't exist).
    public var watched: [String: Int]
    /// SHA-256 of each watched file that existed at load. An mtime change alone (jj rewriting a file,
    /// nix-direnv regenerating a profile with the same content) isn't a change unless the hash differs.
    public var hashes: [String: String]
    public var loadedAt: Date

    public init(root: String, env: [String: String], watched: [String: Int], hashes: [String: String] = [:], loadedAt: Date) {
        self.root = root
        self.env = env
        self.watched = watched
        self.hashes = hashes
        self.loadedAt = loadedAt
    }
}

public enum ProjectEnvOutcome: Sendable, Equatable {
    /// No `.envrc`, direnv missing, or the feature is off.
    case none
    case loaded(ProjectEnvSnapshot, cached: Bool)
    /// direnv refused the `.envrc` until it's allowed.
    case blocked(root: String)
    case failed(root: String, message: String)

    public var snapshot: ProjectEnvSnapshot? {
        if case .loaded(let s, _) = self { return s }
        return nil
    }
}

/// Loads each project's direnv environment, so an agent's Bash sees the same tools as the user's shell
/// (nix flakes, `use nix`, anything an `.envrc` does). The result goes to the adapter as the session's
/// `_meta.claudeCode.options.env`; the adapter merges it over its own environment per session.
public final class ProjectEnv: @unchecked Sendable {
    public static let shared = ProjectEnv()

    private let lock = NSLock()
    private var cache: [String: ProjectEnvSnapshot] = [:]
    private var rootMemo: [String: (root: String?, at: Date)] = [:]
    private var inflight: [String: Task<ProjectEnvOutcome, Never>] = [:]

    /// A cold `use flake` / `use nix` can build for minutes.
    public static let defaultTimeout: Double = 300

    public init() {}

    // MARK: Lookup

    /// The directory with the `.envrc` for `cwd`: the nearest one at or above it (direnv does the same).
    public static func envrcRoot(for cwd: String) -> String? {
        var dir = URL(fileURLWithPath: cwd).standardizedFileURL
        let fm = FileManager.default
        while true {
            if fm.fileExists(atPath: dir.appendingPathComponent(".envrc").path) { return dir.path }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { return nil }
            dir = parent
        }
    }

    /// How long a lookup is kept. Short, because an `.envrc` can be added, moved or removed while the app runs
    /// (a "no .envrc" answer kept for good would never pick up a new one); long enough to spare `Shell.run`,
    /// which asks on every command, the walk up the tree.
    static let rootMemoTTL: TimeInterval = 10

    func memoRoot(_ cwd: String, now: Date = Date()) -> String? {
        let hit = lock.withLock { rootMemo[cwd] }
        if let hit, now.timeIntervalSince(hit.at) >= 0, now.timeIntervalSince(hit.at) < ProjectEnv.rootMemoTTL { return hit.root }
        let r = ProjectEnv.envrcRoot(for: cwd)
        lock.withLock { rootMemo[cwd] = (r, now) }
        return r
    }

    /// What's already loaded for `cwd`, without running anything. For callers that can't wait
    /// (`Shell.run`): they get the env once an agent in that project has loaded it.
    public func cachedEnv(forCwd cwd: String) -> [String: String]? {
        guard let root = memoRoot(cwd) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return cache[root]?.env
    }

    /// True when a watched file changed since `snapshot` was taken. A different mtime is only a candidate:
    /// the file counts as changed when it appeared, vanished or its content hash differs.
    public static func isStale(_ snapshot: ProjectEnvSnapshot) -> Bool {
        for (path, mtime) in snapshot.watched {
            let now = mtimeOf(path)
            if now == mtime { continue }
            if now == 0 || mtime == 0 { return true }
            guard let was = snapshot.hashes[path], let h = hashOf(path), h == was else { return true }
        }
        return false
    }

    /// Stop a load in progress for `cwd`'s project (the agent then starts without the env).
    public func cancel(cwd: String) {
        guard let root = memoRoot(cwd) else { return }
        let t = lock.withLock { inflight[root] }
        t?.cancel()
    }

    public func forget(root: String) {
        lock.lock()
        cache[root] = nil
        lock.unlock()
    }

    // MARK: Resolve

    /// Load the env for `cwd`. A cached snapshot is reused while nothing it watches has changed.
    /// Concurrent calls for the same project share one direnv run. Cancelling the caller kills direnv.
    public func resolve(cwd: String, timeout: Double = ProjectEnv.defaultTimeout, force: Bool = false) async -> ProjectEnvOutcome {
        guard let root = memoRoot(cwd) else { return .none }
        guard let direnv = ShellEnvironment.shared.which("direnv") else { return .none }

        let step = begin(root: root, force: force) { [self] in
            Task<ProjectEnvOutcome, Never> {
                let outcome = await ProjectEnv.run(direnv: direnv, root: root, cwd: cwd, timeout: timeout)
                finish(root: root, outcome)
                return outcome
            }
        }
        switch step {
        case .hit(let snap): return .loaded(snap, cached: true)
        case .join(let task): return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        }
    }

    private enum Step {
        case hit(ProjectEnvSnapshot)
        case join(Task<ProjectEnvOutcome, Never>)
    }

    /// Synchronous so the lock never spans an await: a fresh cache hit, the run already in flight, or a new run.
    private func begin(root: String, force: Bool, make: () -> Task<ProjectEnvOutcome, Never>) -> Step {
        lock.withLock {
            if !force, let hit = cache[root], !ProjectEnv.isStale(hit) { return .hit(hit) }
            if let t = inflight[root] { return .join(t) }
            let t = make()
            inflight[root] = t
            return .join(t)
        }
    }

    private func finish(root: String, _ outcome: ProjectEnvOutcome) {
        lock.withLock {
            if case .loaded(let s, _) = outcome { cache[root] = s }
            inflight[root] = nil
        }
    }

    private static func run(direnv: String, root: String, cwd: String, timeout: Double) async -> ProjectEnvOutcome {
        var env = ShellEnvironment.shared.base
        // A leaked DIRENV_DIFF would make direnv report only the delta from some other shell's state.
        for k in env.keys where k.hasPrefix("DIRENV_") { env.removeValue(forKey: k) }
        env["DIRENV_LOG_FORMAT"] = "direnv: %s"
        let result = await runProcess(direnv, ["export", "json"], cwd: cwd, env: env, timeout: timeout)
        switch result {
        case .timedOut: return .failed(root: root, message: "direnv took longer than \(Int(timeout))s")
        case .cancelled: return .failed(root: root, message: "cancelled")
        case .launchFailed(let e): return .failed(root: root, message: e)
        case .done(let status, let out, let err):
            if err.contains("is blocked") { return .blocked(root: root) }
            if status != 0 {
                return .failed(root: root, message: lastLine(err) ?? "direnv exited \(status)")
            }
            let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
            // Empty output with a successful exit: an .envrc that changes nothing.
            let vars = trimmed.isEmpty ? [:] : (parse(json: Data(trimmed.utf8)) ?? [:])
            if !trimmed.isEmpty, parse(json: Data(trimmed.utf8)) == nil {
                return .failed(root: root, message: "direnv returned unreadable output")
            }
            // `direnv export` also prints a failing .envrc's error to stderr but still exits 0.
            if vars.isEmpty, err.contains("error") { return .failed(root: root, message: lastLine(err) ?? "direnv error") }
            let watched = watchedFiles(from: vars["DIRENV_WATCHES"]) ?? fallbackWatched(root: root)
            // A denied .envrc is silent: no stderr, only direnv's own variables, and its deny marker file exists.
            if isDenied(watched: watched) { return .blocked(root: root) }
            let filtered = filter(vars, base: ShellEnvironment.shared.base)
            let snap = ProjectEnvSnapshot(root: root, env: filtered, watched: watched, hashes: hashes(of: watched), loadedAt: Date())
            return .loaded(snap, cached: false)
        }
    }

    // MARK: Pure helpers (unit tested)

    /// Variables that must not travel from direnv's shell to the agent's.
    static let dropped: Set<String> = ["SHELL", "TMPDIR", "HOME", "PWD", "OLDPWD", "TERM", "SHLVL", "NIX_BUILD_TOP",
                                       "TEMP", "TEMPDIR", "TMP", "_", "USER", "LOGNAME"]

    /// `direnv deny` leaves a marker under `direnv/deny/`; direnv lists it in the watches (mtime 0 = absent).
    static func isDenied(watched: [String: Int]) -> Bool {
        watched.contains { $0.key.contains("/direnv/deny/") && $0.value != 0 }
    }

    /// `direnv export json`: `{"VAR": "value" | null}`. Nulls are unsets, which we ignore.
    static func parse(json: Data) -> [String: String]? {
        guard let obj = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
        var out: [String: String] = [:]
        for (k, v) in obj { if let s = v as? String { out[k] = s } }
        return out
    }

    /// Drops direnv's own bookkeeping and shell-specific variables, and puts the project's PATH in front
    /// of the login PATH so `claude`, `jj` and `gh` still resolve.
    static func filter(_ vars: [String: String], base: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (k, v) in vars where !k.hasPrefix("DIRENV_") && !dropped.contains(k) { out[k] = v }
        if let p = out["PATH"] { out["PATH"] = mergePath(project: p, login: base["PATH"] ?? "") }
        return out
    }

    static func mergePath(project: String, login: String) -> String {
        var seen = Set<String>()
        var parts: [String] = []
        for dir in (project + ":" + login).split(separator: ":", omittingEmptySubsequences: true) {
            if seen.insert(String(dir)).inserted { parts.append(String(dir)) }
        }
        return parts.joined(separator: ":")
    }

    /// `DIRENV_WATCHES` is base64url of zlib-compressed JSON `[{path, modtime, exists}]`.
    static func watchedFiles(from encoded: String?) -> [String: Int]? {
        guard var s = encoded, !s.isEmpty else { return nil }
        s = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard let zdata = Data(base64Encoded: s), zdata.count > 6 else { return nil }
        // Apple's .zlib algorithm is raw deflate: drop the 2-byte header and the 4-byte adler32.
        let raw = zdata.subdata(in: 2..<(zdata.count - 4))
        guard let json = try? (raw as NSData).decompressed(using: .zlib) as Data,
              let list = try? JSONSerialization.jsonObject(with: json) as? [[String: Any]] else { return nil }
        var out: [String: Int] = [:]
        for item in list {
            guard let path = item["path"] as? String else { continue }
            let exists = item["exists"] as? Bool ?? true
            out[path] = exists ? (item["modtime"] as? Int ?? 0) : 0
        }
        return out
    }

    private static func fallbackWatched(root: String) -> [String: Int] {
        var out: [String: Int] = [:]
        for f in [".envrc", "flake.nix", "flake.lock", "shell.nix", "default.nix"] {
            let p = root + "/" + f
            out[p] = mtimeOf(p)
        }
        return out
    }

    static func mtimeOf(_ path: String) -> Int {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let d = attrs[.modificationDate] as? Date else { return 0 }
        return Int(d.timeIntervalSince1970)
    }

    /// Hex SHA-256 of a file's content, nil when it can't be read.
    static func hashOf(_ path: String) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func hashes(of watched: [String: Int]) -> [String: String] {
        var out: [String: String] = [:]
        for (path, mtime) in watched where mtime != 0 {
            if let h = hashOf(path) { out[path] = h }
        }
        return out
    }

    private static func lastLine(_ s: String) -> String? {
        s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
    }

    // MARK: Process

    enum RunResult: Sendable {
        case done(status: Int32, out: String, err: String)
        case timedOut
        case cancelled
        case launchFailed(String)
    }

    /// Runs a tool to completion without blocking a thread; the child is terminated on timeout or when
    /// the calling task is cancelled. stdin is `/dev/null`, so direnv can't prompt.
    static func runProcess(_ exe: String, _ args: [String], cwd: String, env: [String: String], timeout: Double) async -> RunResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let box = Shell.Buffers()
        out.fileHandleForReading.readabilityHandler = { h in box.append(h.availableData, err: false) }
        err.fileHandleForReading.readabilityHandler = { h in box.append(h.availableData, err: true) }
        let flags = Flags()
        let result: RunResult = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<RunResult, Never>) in
                p.terminationHandler = { proc in
                    out.fileHandleForReading.readabilityHandler = nil
                    err.fileHandleForReading.readabilityHandler = nil
                    box.append((try? out.fileHandleForReading.readToEnd()) ?? Data(), err: false)
                    box.append((try? err.fileHandleForReading.readToEnd()) ?? Data(), err: true)
                    let (o, e) = box.strings
                    if flags.timedOut { cont.resume(returning: .timedOut) }
                    else if flags.cancelled { cont.resume(returning: .cancelled) }
                    else { cont.resume(returning: .done(status: proc.terminationStatus, out: o, err: e)) }
                }
                do { try p.run() } catch {
                    p.terminationHandler = nil
                    cont.resume(returning: .launchFailed("\(error)"))
                    return
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    if p.isRunning { flags.timedOut = true; p.terminate() }
                }
            }
        } onCancel: {
            flags.cancelled = true
            if p.isRunning { p.terminate() }
        }
        return result
    }

    private final class Flags: @unchecked Sendable {
        private let lock = NSLock()
        private var t = false, c = false
        var timedOut: Bool { get { lock.lock(); defer { lock.unlock() }; return t } set { lock.lock(); t = newValue; lock.unlock() } }
        var cancelled: Bool { get { lock.lock(); defer { lock.unlock() }; return c } set { lock.lock(); c = newValue; lock.unlock() } }
    }

    // MARK: Session meta

    /// `tools` with the session env added at `_meta.claudeCode.options.env`.
    public static func apply(_ env: [String: String], to tools: SessionTools) -> SessionTools {
        guard !env.isEmpty else { return tools }
        var meta = tools.meta ?? [:]
        let envValue: JSONValue = .object(env.mapValues { .string($0) })
        let options = (meta["claudeCode"]?["options"] ?? [:]).setting("env", envValue)
        meta = meta.setting("claudeCode", (meta["claudeCode"] ?? [:]).setting("options", options))
        return SessionTools(servers: tools.servers, meta: meta)
    }
}
