import Foundation

/// Runs `dashy-iroh listen`, the sidecar that lets a phone reach the remote server over iroh (QUIC, hole punched
/// or through the public n0 relays) instead of the local network. It only pipes bytes to `127.0.0.1:<port>`, so
/// the WebSocket handshake, pairing and tokens work exactly as on the LAN. See docs/agents/remote-protocol.md.
@MainActor
final class RemoteIroh {
    enum State: Equatable { case off, starting, online, failed(String) }

    private(set) var state: State = .off { didSet { if state != oldValue { onChange() } } }
    /// The Mac's iroh endpoint id (its public key); stable because the secret key is kept in the data folder.
    private(set) var endpointId: String? { didSet { if endpointId != oldValue { onChange() } } }
    private(set) var relay: String?
    private var process: Process?
    private var stdin: Pipe?
    private var wanted = false
    private var restarts = 0
    private let onChange: () -> Void
    private var port = 0

    init(onChange: @escaping () -> Void) { self.onChange = onChange }

    /// Where the binary is: next to the app, `DASHY_IROH_BIN`, or a cargo build in a source checkout.
    nonisolated static func binary() -> URL? {
        var candidates: [String] = []
        if let p = ProcessInfo.processInfo.environment["DASHY_IROH_BIN"] { candidates.append(p) }
        if let exe = Bundle.main.executableURL { candidates.append(exe.deletingLastPathComponent().appendingPathComponent("dashy-iroh").path) }
        if let exe = Bundle.main.executableURL {
            // build/Dashy.app/Contents/MacOS/dashy → the checkout root, for a run from a source tree.
            let root = exe.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            for c in ["release", "debug"] { candidates.append(root.appendingPathComponent("iroh/target/\(c)/dashy-iroh").path) }
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    nonisolated static var keyFile: URL { DashyPaths.appSupport.appendingPathComponent("iroh.key") }

    func start(port: Int) {
        stop()
        self.port = port
        wanted = true
        launch()
    }

    func stop() {
        wanted = false
        restarts = 0
        terminate()
        state = .off
        endpointId = nil
        relay = nil
    }

    private func terminate() {
        // Closing stdin makes the sidecar exit by itself; terminate() covers a stuck one.
        stdin?.fileHandleForWriting.closeFile()
        process?.terminationHandler = nil
        process?.standardOutput = nil
        process?.terminate()
        process = nil
        stdin = nil
    }

    private func launch() {
        guard let bin = Self.binary() else {
            state = .failed("dashy-iroh isn't installed (run make iroh)")
            return
        }
        let p = Process()
        p.executableURL = bin
        p.arguments = ["listen", "--key", Self.keyFile.path, "--target", "127.0.0.1:\(port)"]
        let out = Pipe(), inp = Pipe()
        p.standardOutput = out
        p.standardInput = inp
        p.standardError = FileHandle(forWritingAtPath: "/dev/null")
        let lineBuffer = LineBuffer()
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            let lines = lineBuffer.add(d)
            guard !lines.isEmpty else { return }
            Task { @MainActor in for l in lines { self?.handle(line: l) } }
        }
        p.terminationHandler = { [weak self] proc in
            Task { @MainActor in self?.exited(proc) }
        }
        state = .starting
        do {
            try p.run()
            process = p
            stdin = inp
        } catch {
            state = .failed("\(error.localizedDescription)")
        }
    }

    private func exited(_ proc: Process) {
        guard proc === process else { return }
        process = nil
        stdin = nil
        guard wanted else { return }
        // A crash or a network hiccup: try again a few times, slowly.
        restarts += 1
        if restarts > 5 { state = .failed("dashy-iroh keeps exiting (status \(proc.terminationStatus))"); return }
        state = .starting
        let delay = Double(restarts) * 2
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            if let self, self.wanted, self.process == nil { self.launch() }
        }
    }

    func handle(line: String) {
        guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], let ev = o["event"] as? String else { return }
        switch ev {
        case "starting":
            endpointId = o["id"] as? String
        case "ready":
            endpointId = o["id"] as? String ?? endpointId
            relay = o["relay"] as? String
            restarts = 0
            state = .online
        case "error":
            // Per-connection errors (a target that isn't up yet) aren't fatal; they stay in the log only.
            break
        default: break
        }
    }
}

/// Splits the sidecar's stdout into lines; the read handler runs off the main actor.
private final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func add(_ d: Data) -> [String] {
        lock.withLock {
            data.append(d)
            var lines: [String] = []
            while let nl = data.firstIndex(of: 10) {
                lines.append(String(decoding: data[data.startIndex..<nl], as: UTF8.self))
                data.removeSubrange(data.startIndex...nl)
            }
            return lines
        }
    }
}
