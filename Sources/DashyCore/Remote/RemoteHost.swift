import Foundation
import Observation

/// Settings → Remote: the web/WebSocket server, paired phones and the live connections.
/// Commands go through the same `ControlHandler` as the CLI, but only an allowlist of them.
@MainActor
@Observable
public final class RemoteHost {
    /// A debug instance defaults to 7879 so it can run next to the primary one (7878).
    public static var defaultPort: Int { DashyPaths.isDebugInstance ? 7879 : 7878 }

    public let store: AgentStore
    public let devices: RemoteDevices
    let handler: ControlHandler
    let review: RemoteReview
    public private(set) var isRunning = false
    public private(set) var error: String?
    public private(set) var port = RemoteHost.defaultPort
    /// Names of the phones connected right now.
    public private(set) var connected: [String] = []
    public private(set) var pairCode: (code: String, expires: Date)?
    /// Reach over iroh (off the local network): the sidecar's state and this Mac's endpoint id.
    public private(set) var irohOnline = false
    public private(set) var irohStarting = false
    public private(set) var irohError: String?
    public private(set) var irohId: String?

    @ObservationIgnored private var irohSidecar: RemoteIroh?
    @ObservationIgnored private var server: RemoteServer?
    @ObservationIgnored private var sessions: [UUID: RemoteSession] = [:]
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var lastAgents: JSONValue = .null
    @ObservationIgnored private var projectCache: (at: Date, paths: [String])?

    public init(store: AgentStore, devices: RemoteDevices = RemoteDevices()) {
        self.store = store
        self.devices = devices
        handler = ControlHandler(store: store)
        review = RemoteReview(store: store)
    }

    public var hostName: String { Host.current().localizedName ?? ProcessInfo.processInfo.hostName }

    public func start(port: Int, iroh: Bool = true) {
        stop()
        self.port = port
        if iroh {
            let side = RemoteIroh { [weak self] in self?.irohChanged() }
            irohSidecar = side
            side.start(port: port)
        }
        error = nil
        guard let p = UInt16(exactly: port) else { error = "Bad port \(port)"; return }
        let srv = RemoteServer(port: p, pages: { path in RemoteHost.page(path) }, onChannel: { [weak self] ch in
            Task { @MainActor in self?.attach(ch) }
        })
        server = srv
        srv.start { [weak self] err in
            Task { @MainActor in
                guard let self, self.server === srv else { return }
                if let err { self.error = "Remote is off: \(err)"; self.isRunning = false } else { self.isRunning = true }
            }
        }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                self?.tick()
            }
        }
    }

    private func irohChanged() {
        guard let s = irohSidecar else { return }
        irohId = s.endpointId
        irohOnline = s.state == .online
        irohStarting = s.state == .starting
        if case .failed(let m) = s.state { irohError = m } else { irohError = nil }
    }

    /// The link a phone opens to pair over iroh: the Mac's endpoint id and the one-time code, plus the LAN
    /// address so the phone can prefer it when it is on the same network.
    public func irohLink() -> String? {
        guard irohOnline, let id = irohId, let c = pairCode else { return nil }
        var comps = URLComponents()
        comps.scheme = "dashy"
        comps.host = "pair"
        comps.queryItems = [URLQueryItem(name: "node", value: id), URLQueryItem(name: "code", value: c.code)]
            + (urls().first.map { [URLQueryItem(name: "lan", value: $0)] } ?? [])
            + [URLQueryItem(name: "name", value: hostName)]
            + (DashyPaths.isDebugInstance ? [URLQueryItem(name: "debug", value: "1")] : [])
        return comps.string
    }

    public func stop() {
        irohSidecar?.stop()
        irohSidecar = nil
        irohChanged()
        irohOnline = false; irohStarting = false; irohError = nil; irohId = nil
        ticker?.cancel()
        ticker = nil
        server?.stop()
        server = nil
        for s in sessions.values { s.channel.close() }
        sessions = [:]
        connected = []
        isRunning = false
        lastAgents = .null
    }

    public func newPairCode() {
        _ = devices.newPairCode()
        pairCode = devices.activeCode
    }
    public func clearPairCode() { devices.cancelPairing(); pairCode = nil }
    public func revoke(_ id: String) {
        devices.revoke(id: id)
        for s in sessions.values where s.device?.id == id { s.channel.close() }
    }

    /// Where a phone can reach the web client: every local IPv4 address, Tailscale first.
    public func urls() -> [String] {
        var out: [(Int, String)] = []
        var ifa: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifa) == 0 else { return [] }
        defer { freeifaddrs(ifa) }
        var p = ifa
        while let cur = p {
            defer { p = cur.pointee.ifa_next }
            guard let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  cur.pointee.ifa_flags & UInt32(IFF_UP) != 0, cur.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            let ip = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let parts = ip.split(separator: ".").compactMap { Int($0) }
            guard parts.count == 4 else { continue }
            let rank = (parts[0] == 100 && (64...127).contains(parts[1])) ? 0 : (ip.hasPrefix("169.254.") ? 9 : 1)
            out.append((rank, "http://\(ip):\(port)"))
        }
        return out.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// For `dashy-cli remote [pair]`.
    func controlStatus(newCode: Bool) -> JSONValue {
        if newCode, isRunning { newPairCode() }
        var o: [String: JSONValue] = [
            "running": .bool(isRunning), "port": .int(port), "urls": .array(urls().map { .string($0) }),
            "devices": .array(devices.all.map { ["id": .string($0.id), "name": .string($0.name), "connected": .bool(connected.contains($0.name))] }),
        ]
        if let e = error { o["error"] = .string(e) }
        o["iroh"] = .object(["online": .bool(irohOnline), "id": irohId.map { .string($0) } ?? .null, "error": irohError.map { .string($0) } ?? .null])
        if newCode, let c = pairCode {
            o["code"] = .string(c.code)
            if let u = urls().first { o["link"] = .string("\(u)/#pair=\(c.code)") }
            if let l = irohLink() { o["irohLink"] = .string(l) }
        }
        return .object(o)
    }

    nonisolated static func page(_ path: String) -> (body: Data, type: String)? {
        switch path {
        case "/", "/index.html": return (Data(WebClient.html.utf8), "text/html")
        case "/manifest.json":
            let m = ##"{"name":"Dashy","short_name":"Dashy","start_url":"/","display":"standalone","background_color":"#f6f6f8","theme_color":"#f6f6f8","icons":[{"src":"/icon.svg","sizes":"any","type":"image/svg+xml"}]}"##
            return (Data(m.utf8), "application/manifest+json")
        case "/icon.svg":
            let svg = ##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 96 96"><rect width="96" height="96" rx="22" fill="#0a66e6"/><text x="48" y="66" font-size="56" font-family="sans-serif" font-weight="700" text-anchor="middle" fill="#fff">D</text></svg>"##
            return (Data(svg.utf8), "image/svg+xml")
        default: return nil
        }
    }

    // MARK: Connections

    private func attach(_ ch: RemoteChannel) {
        let s = RemoteSession(channel: ch, host: self)
        let id = UUID()
        sessions[id] = s
        Task { @MainActor [weak self] in
            await s.run()
            self?.sessions[id] = nil
            self?.refreshConnected()
        }
    }

    func refreshConnected() {
        connected = sessions.values.compactMap { $0.device?.name }.sorted()
    }

    /// Recent projects and the scan of ~/dev, cached for a minute.
    func projectPaths() -> [String] {
        if let c = projectCache, Date().timeIntervalSince(c.at) < 60 { return c.paths }
        var seen = Set<String>()
        let paths = (store.recentProjects + ProjectIndex.scan()).filter { seen.insert($0).inserted }
        projectCache = (Date(), paths)
        return paths
    }

    func audit(_ device: String, _ line: String) {
        let url = DashyPaths.appSupport.appendingPathComponent("remote-audit.log")
        let stamp = ISO8601DateFormatter().string(from: Date())
        // One line per event: no newline or other control character from a name or a prompt can forge another.
        func clean(_ s: String) -> String {
            String(String.UnicodeScalarView(s.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || $0 == "\u{2028}" || $0 == "\u{2029}" || $0 == "\u{85}" ? " " : $0 }))
        }
        let text = "\(stamp) [\(clean(device).prefix(60))] \(clean(line).prefix(300))\n"
        // Keep it from growing without end: one older file is enough.
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 1 << 20 {
            let old = url.appendingPathExtension("1")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: url, to: old)
        }
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Data(text.utf8))
        } else {
            try? Data(text.utf8).write(to: url)
        }
    }

    // MARK: Publishing

    private func tick() {
        if let c = pairCode, c.expires < Date() { pairCode = nil }
        let live = sessions.values.filter(\.isAuthed)
        guard !live.isEmpty else { return }
        let list = JSONValue.array(store.agents.filter { !$0.isSubagent }.map { RemoteJSON.card($0, handler: handler) })
        if list != lastAgents {
            lastAgents = list
            let frame = RemoteSession.event("agents", ["agents": list])
            for s in live { s.channel.send(frame) }
        }
        for s in live { s.publishThread() }
    }

    func sendAgentsTo(_ s: RemoteSession) {
        let list = JSONValue.array(store.agents.filter { !$0.isSubagent }.map { RemoteJSON.card($0, handler: handler) })
        s.channel.send(RemoteSession.event("agents", ["agents": list]))
    }
}

/// Lets the Unix-socket handler (off the main actor) reach the host.
final class RemoteBox: @unchecked Sendable {
    weak var host: RemoteHost?

    func run(_ cmd: String) async throws -> JSONValue {
        try await MainActor.run {
            guard let h = host else { throw ControlError("Remote control isn't available") }
            return h.controlStatus(newCode: cmd == "remote-pair")
        }
    }
}
