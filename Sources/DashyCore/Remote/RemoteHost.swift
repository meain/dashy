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
    @ObservationIgnored lazy var quickAsks = RemoteQuickAsks(host: self)
    /// /btw side chats a phone is waiting on (see RemoteBtw.swift), by chat id.
    @ObservationIgnored var btwRuns: [UUID: SideChat] = [:]
    /// Where `audit` appends (a test points it elsewhere).
    @ObservationIgnored var auditURL = DashyPaths.appSupport.appendingPathComponent("remote-audit.log")
    public private(set) var isRunning = false
    public private(set) var error: String?
    public private(set) var port = RemoteHost.defaultPort
    /// The listener is bound to 127.0.0.1 ("iroh only"), so there is no LAN or Tailscale address to offer.
    public private(set) var loopbackOnly = false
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
    @ObservationIgnored private var resyncTimer: Task<Void, Never>?
    @ObservationIgnored private var pairExpiry: Task<Void, Never>?
    @ObservationIgnored private var projectCache: (at: Date, roots: [String], paths: [String])?

    // Publishing is change-driven: Observation sets a flag when something a card (or an open thread) was
    // built from changes, the flag kicks the publisher, and only flagged cards are rebuilt. An idle Mac
    // does no work while a phone is connected. A slow full resync covers anything Observation can't see.
    @ObservationIgnored private var kick: AsyncStream<Void>.Continuation?
    @ObservationIgnored private var resyncDue = false
    /// Card per top-level agent, with the flag of what it was built from.
    @ObservationIgnored private var cards: [UUID: (flag: ChangeFlag, card: JSONValue)] = [:]
    @ObservationIgnored private var cardOrder: [UUID] = []
    @ObservationIgnored private var listFlag = ChangeFlag()
    @ObservationIgnored private var listCache: [AgentSession] = []
    /// At most this many publishes a second (the old fixed tick).
    nonisolated static let publishGap: Duration = .milliseconds(250)
    /// Full rebuild and compare, as a backstop for anything Observation doesn't track.
    nonisolated static let resyncEvery: Duration = .seconds(15)
    /// Work counters for tests and the timing harness.
    @ObservationIgnored var stats = PublishStats()

    struct PublishStats {
        var ticks = 0
        var cardBuilds = 0
        var listFrames = 0
        var threadBuilds = 0
        var threadFrames = 0
    }

    public init(store: AgentStore, devices: RemoteDevices = RemoteDevices()) {
        self.store = store
        self.devices = devices
        handler = ControlHandler(store: store)
        review = RemoteReview(store: store)
    }

    public var hostName: String { Host.current().localizedName ?? ProcessInfo.processInfo.hostName }

    /// `loopbackOnly` nil follows the "iroh only" setting.
    public func start(port: Int, iroh: Bool = true, loopbackOnly: Bool? = nil) {
        stop()
        self.port = port
        let loopback = loopbackOnly ?? store.settings.remoteLoopbackOnly
        self.loopbackOnly = loopback
        if iroh {
            let side = RemoteIroh { [weak self] in self?.irohChanged() }
            irohSidecar = side
            side.start(port: port)
        }
        error = nil
        guard let p = UInt16(exactly: port) else { error = "Bad port \(port)"; return }
        let srv = RemoteServer(port: p, loopbackOnly: loopback, pages: { path in RemoteHost.page(path) }, onChannel: { [weak self] ch in
            Task { @MainActor in self?.attach(ch) }
        })
        server = srv
        srv.start { [weak self] err in
            Task { @MainActor in
                guard let self, self.server === srv else { return }
                if let err { self.error = "Remote is off: \(err)"; self.isRunning = false } else { self.isRunning = true }
            }
        }
        startPublisher()
    }

    /// The publish loop: waits for a kick (a change flag, a resync), publishes, then waits at least
    /// `publishGap` so a streaming agent is sent at most four times a second, as before.
    private func startPublisher() {
        let (stream, cont) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        kick = cont
        listFlag = makeFlag()
        cards = [:]
        cardOrder = []
        ticker = Task { [weak self] in
            for await _ in stream {
                self?.tick()
                try? await Task.sleep(for: Self.publishGap)
            }
        }
        resyncTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.resyncEvery)
                guard let self, !Task.isCancelled else { return }
                self.resyncDue = true
                self.kick?.yield()
            }
        }
    }

    /// A change flag that wakes the publisher when it is set.
    func makeFlag() -> ChangeFlag {
        let k = kick
        return ChangeFlag(onSet: { k?.yield() })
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
        resyncTimer?.cancel()
        resyncTimer = nil
        kick?.finish()
        kick = nil
        server?.stop()
        server = nil
        for s in sessions.values { s.channel.close() }
        sessions = [:]
        connected = []
        isRunning = false
        cards = [:]
        cardOrder = []
    }

    public func newPairCode() {
        _ = devices.newPairCode()
        pairCode = devices.activeCode
        // Clear the code when it expires (the publish loop no longer ticks while nothing changes).
        pairExpiry?.cancel()
        guard let expires = pairCode?.expires else { return }
        pairExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, expires.timeIntervalSinceNow) + 0.05))
            guard !Task.isCancelled, let self, let c = self.pairCode, c.expires <= Date() else { return }
            self.pairCode = nil
        }
    }
    public func clearPairCode() { devices.cancelPairing(); pairCode = nil }
    /// Settings → Remote: allow or refuse `!` shell commands from one phone.
    public func setShell(_ id: String, enabled: Bool) {
        devices.setShell(id: id, enabled: enabled)
        audit("Mac", "shell commands \(enabled ? "enabled" : "disabled") for \(devices.all.first { $0.id == id }?.name ?? id)")
        shellVersion += 1
    }
    /// Bumped when a device's shell switch changes or one is revoked, so Settings redraws.
    public private(set) var shellVersion = 0
    public func revoke(_ id: String) {
        devices.revoke(id: id)
        shellVersion += 1  // the list in Settings redraws without the phone
        for s in sessions.values where s.device?.id == id { s.channel.close() }
    }

    /// Where a phone can reach the web client: every local IPv4 address, Tailscale first. None while the
    /// listener is loopback only ("iroh only"), so no QR, link or status advertises an address that won't answer.
    public func urls() -> [String] {
        guard !loopbackOnly else { return [] }
        return Self.localAddresses().map { "http://\($0.ip):\(port)" }
    }

    /// Every up, non-loopback IPv4 address of this Mac, Tailscale (100.64/10) first, link-local last.
    nonisolated public static func localAddresses() -> [(ip: String, tailscale: Bool)] {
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
            out.append((rank, ip))
        }
        return out.sorted { $0.0 < $1.0 }.map { ($0.1, $0.0 == 0) }
    }

    /// For `dashy-cli remote [pair]`.
    func controlStatus(newCode: Bool) -> JSONValue {
        if newCode, isRunning { newPairCode() }
        var o: [String: JSONValue] = [
            "running": .bool(isRunning), "port": .int(port), "urls": .array(urls().map { .string($0) }), "irohOnly": .bool(loopbackOnly),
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

    @discardableResult
    func attach(_ ch: RemoteChannel) -> RemoteSession {
        let s = RemoteSession(channel: ch, host: self)
        let id = UUID()
        sessions[id] = s
        Task { @MainActor [weak self] in
            await s.run()
            self?.sessions[id] = nil
            self?.refreshConnected()
        }
        return s
    }

    func refreshConnected() {
        connected = sessions.values.compactMap { $0.device?.name }.sorted()
    }

    /// Recent projects and the scan of the Project roots setting, cached for a minute (or until the roots change).
    func projectPaths() -> [String] {
        let roots = store.settings.projectRootPaths
        if let c = projectCache, c.roots == roots, Date().timeIntervalSince(c.at) < 60 { return c.paths }
        var seen = Set<String>()
        let paths = (store.recentProjects + ProjectIndex.scan(roots: roots)).filter { seen.insert($0).inserted }
        projectCache = (Date(), roots, paths)
        return paths
    }

    func audit(_ device: String, _ line: String, limit: Int = 300) {
        let url = auditURL
        let stamp = ISO8601DateFormatter().string(from: Date())
        // One line per event: no newline or other control character from a name or a prompt can forge another.
        func clean(_ s: String) -> String {
            String(String.UnicodeScalarView(s.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || $0 == "\u{2028}" || $0 == "\u{2029}" || $0 == "\u{85}" ? " " : $0 }))
        }
        let text = "\(stamp) [\(clean(device).prefix(60))] \(clean(line).prefix(limit))\n"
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

    /// One publish: the agent list if any card changed, then each phone's open thread.
    func tick() {
        let live = sessions.values.filter(\.isAuthed)
        guard !live.isEmpty else { return }
        stats.ticks += 1
        let full = resyncDue
        resyncDue = false
        if let list = changedAgentList(full: full) {
            let frame = RemoteSession.event("agents", ["agents": list])
            stats.listFrames += 1
            for s in live { s.channel.send(frame) }
        }
        for s in live { s.publishThread(full: full) }
    }

    /// The whole list when a card was added, removed, moved or changed since the last publish, else nil.
    /// Only cards whose inputs changed are rebuilt; `full` rebuilds every card (the resync backstop).
    private func changedAgentList(full: Bool) -> JSONValue? {
        if listFlag.take() {
            listCache = listFlag.track { store.agents.filter { !$0.isSubagent } }
        } else if full {
            listCache = store.agents.filter { !$0.isSubagent }
        }
        var changed = false
        var next: [UUID: (flag: ChangeFlag, card: JSONValue)] = [:]
        for s in listCache {
            if let old = cards[s.id] {
                var card = old.card
                if old.flag.take() {
                    card = old.flag.track { RemoteJSON.card(s, handler: handler) }
                    stats.cardBuilds += 1
                } else if full {
                    card = RemoteJSON.card(s, handler: handler)
                    stats.cardBuilds += 1
                }
                if card != old.card { changed = true }
                next[s.id] = (old.flag, card)
            } else {
                let flag = makeFlag()
                _ = flag.take()
                let card = flag.track { RemoteJSON.card(s, handler: handler) }
                stats.cardBuilds += 1
                next[s.id] = (flag, card)
                changed = true
            }
        }
        let order = listCache.map(\.id)
        if order != cardOrder { changed = true }
        cards = next
        cardOrder = order
        guard changed else { return nil }
        return .array(order.compactMap { next[$0]?.card })
    }

    /// The list for a phone that just authenticated. Brings the card cache up to date first (and arms its
    /// change tracking); if that changed the list, every phone gets it.
    func sendAgentsTo(_ s: RemoteSession) {
        if let list = changedAgentList(full: false) {
            let frame = RemoteSession.event("agents", ["agents": list])
            stats.listFrames += 1
            for other in sessions.values where other.isAuthed && other !== s { other.channel.send(frame) }
            s.channel.send(frame)
        } else {
            s.channel.send(RemoteSession.event("agents", ["agents": .array(cardOrder.compactMap { cards[$0]?.card })]))
        }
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
