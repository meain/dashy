import CryptoKit
import Foundation
import Network

// A tiny HTTP + WebSocket server on one TCP port. GET / serves the web client, GET /ws upgrades to a
// WebSocket that carries the remote protocol (see docs/agents/remote-protocol.md). Written by hand on
// Network.framework's plain TCP so one port serves both and we control the handshake.

// MARK: WebSocket framing

enum WS {
    static let guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    static func acceptKey(_ key: String) -> String {
        Data(Insecure.SHA1.hash(data: Data((key + guid).utf8))).base64EncodedString()
    }

    /// A server frame: FIN set, never masked.
    static func encode(_ payload: Data, opcode: UInt8 = 1) -> Data {
        var out = Data([0x80 | opcode])
        let n = payload.count
        if n < 126 {
            out.append(UInt8(n))
        } else if n < 65536 {
            out.append(126)
            out.append(UInt8(n >> 8)); out.append(UInt8(n & 0xff))
        } else {
            out.append(127)
            for shift in stride(from: 56, through: 0, by: -8) { out.append(UInt8((UInt64(n) >> UInt64(shift)) & 0xff)) }
        }
        out.append(payload)
        return out
    }

    struct Frame { var fin: Bool; var opcode: UInt8; var payload: Data }

    /// Removes one complete frame from the front of `buf`, or returns nil if more bytes are needed.
    /// Throws on a frame that is too large.
    static func decode(_ buf: inout Data, maxSize: Int) throws -> Frame? {
        let b = [UInt8](buf.prefix(14))
        guard b.count >= 2 else { return nil }
        let fin = b[0] & 0x80 != 0
        let opcode = b[0] & 0x0f
        let masked = b[1] & 0x80 != 0
        var len = Int(b[1] & 0x7f)
        var offset = 2
        if len == 126 {
            guard b.count >= 4 else { return nil }
            len = Int(b[2]) << 8 | Int(b[3])
            offset = 4
        } else if len == 127 {
            guard b.count >= 10 else { return nil }
            var v: UInt64 = 0
            for i in 2..<10 { v = v << 8 | UInt64(b[i]) }
            guard v <= UInt64(maxSize) else { throw ControlError("frame too large") }
            len = Int(v)
            offset = 10
        }
        guard len <= maxSize else { throw ControlError("frame too large") }
        var mask: [UInt8] = []
        if masked {
            guard b.count >= offset + 4 else { return nil }
            mask = Array(b[offset..<offset + 4])
            offset += 4
        }
        guard buf.count >= offset + len else { return nil }
        var payload = [UInt8](buf.dropFirst(offset).prefix(len))
        if masked { for i in 0..<payload.count { payload[i] ^= mask[i % 4] } }
        buf.removeFirst(offset + len)
        return Frame(fin: fin, opcode: opcode, payload: Data(payload))
    }
}

// MARK: Address check

/// Only phones on a private network may connect: RFC 1918, Tailscale's CGNAT range, link-local, ULA and loopback.
enum PrivateNetwork {
    static func allows(_ host: NWEndpoint.Host) -> Bool {
        switch host {
        case .ipv4(let a): return v4(Array(a.rawValue))
        case .ipv6(let a):
            let b = Array(a.rawValue)
            guard b.count == 16 else { return false }
            if b[0..<15].allSatisfy({ $0 == 0 }), b[15] == 1 { return true } // ::1
            if b[0] == 0xfe, b[1] & 0xc0 == 0x80 { return true } // fe80::/10
            if b[0] & 0xfe == 0xfc { return true } // fc00::/7 (includes Tailscale's fd7a:115c:a1e0::/48)
            if b[0..<10].allSatisfy({ $0 == 0 }), b[10] == 0xff, b[11] == 0xff { return v4(Array(b[12..<16])) } // ::ffff:a.b.c.d
            return false
        case .name(let n, _): return n == "localhost"
        @unknown default: return false
        }
    }

    static func v4(_ b: [UInt8]) -> Bool {
        guard b.count == 4 else { return false }
        switch (b[0], b[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        case (100, 64...127): return true
        default: return false
        }
    }
}

// MARK: Channel

/// One accepted WebSocket. Messages arrive as text frames; `send` queues a text frame.
public final class RemoteChannel: @unchecked Sendable {
    public let peer: String
    public let messages: AsyncStream<String>
    private let continuation: AsyncStream<String>.Continuation
    private let connection: NWConnection?
    /// Tests: frames go here instead of a socket.
    private let sink: (@Sendable (String) -> Void)?
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var closed = false
    private var pending = 0
    private var limit = 64 * 1024
    private static let maxPending = 32 << 20

    /// Largest message accepted from this peer. Small until it has authenticated.
    var maxMessage: Int {
        get { lock.withLock { limit } }
        set { lock.withLock { limit = newValue } }
    }

    init(connection: NWConnection, queue: DispatchQueue, peer: String) {
        self.connection = connection
        self.queue = queue
        self.peer = peer
        sink = nil
        var c: AsyncStream<String>.Continuation!
        messages = AsyncStream(bufferingPolicy: .unbounded) { c = $0 }
        continuation = c
    }

    /// A channel with no socket behind it (tests, timing): `deliver` feeds it, `sink` gets every frame sent.
    init(peer: String = "test", sink: @escaping @Sendable (String) -> Void) {
        connection = nil
        queue = DispatchQueue(label: "dashy.remote.test")
        self.peer = peer
        self.sink = sink
        var c: AsyncStream<String>.Continuation!
        messages = AsyncStream(bufferingPolicy: .unbounded) { c = $0 }
        continuation = c
    }

    public func send(_ text: String) {
        if let sink {
            if !lock.withLock({ closed }) { sink(text) }
            return
        }
        guard let connection else { return }
        let frame = WS.encode(Data(text.utf8))
        // A phone that stops reading must not grow the Mac's memory without end.
        let overflow: Bool? = lock.withLock {
            if closed { return nil }
            pending += frame.count
            return pending > Self.maxPending
        }
        guard let overflow else { return }
        if overflow { close(); return }
        connection.send(content: frame, completion: .contentProcessed { [weak self] err in
            self?.lock.withLock { self?.pending -= frame.count }
            if err != nil { self?.close() }
        })
    }

    public func close() {
        lock.lock()
        let was = closed
        closed = true
        lock.unlock()
        guard !was else { return }
        if let connection {
            connection.send(content: WS.encode(Data(), opcode: 8), completion: .contentProcessed { [connection] _ in connection.cancel() })
        }
        continuation.finish()
    }

    func deliver(_ text: String) { continuation.yield(text) }
    func finish() {
        lock.lock(); closed = true; lock.unlock()
        continuation.finish()
    }
    func pong(_ payload: Data) { connection?.send(content: WS.encode(payload, opcode: 10), completion: .idempotent) }
}

// MARK: Server

public final class RemoteServer: @unchecked Sendable {
    public typealias Pages = @Sendable (_ path: String) -> (body: Data, type: String)?

    public let port: UInt16
    /// Listen on 127.0.0.1 only ("iroh only"): the iroh sidecar still connects, nothing on the LAN or Tailscale can.
    public let loopbackOnly: Bool
    private let pages: Pages
    private let onChannel: @Sendable (RemoteChannel) -> Void
    private let queue = DispatchQueue(label: "dashy.remote.server")
    private var listener: NWListener?
    private let maxMessage = 16 << 20

    public init(port: UInt16, loopbackOnly: Bool = false, pages: @escaping Pages, onChannel: @escaping @Sendable (RemoteChannel) -> Void) {
        self.port = port
        self.loopbackOnly = loopbackOnly
        self.pages = pages
        self.onChannel = onChannel
    }

    /// 127.0.0.0/8 or ::1 (a second guard behind the bind).
    static func isLoopback(_ host: NWEndpoint.Host) -> Bool {
        switch host {
        case .ipv4(let a): return a.rawValue.first == 127
        case .ipv6(let a): return a == .loopback || (a.asIPv4.map { $0.rawValue.first == 127 } ?? false)
        case .name(let n, _): return n == "localhost"
        @unknown default: return false
        }
    }

    /// The local address to bind: nil for every interface, or 127.0.0.1 when `loopbackOnly`.
    static func localEndpoint(port: NWEndpoint.Port, loopbackOnly: Bool) -> NWEndpoint? {
        loopbackOnly ? .hostPort(host: .ipv4(.loopback), port: port) : nil
    }

    /// Starts listening. Calls `ready` with nil on success, or an error message (port in use, …).
    public func start(ready: @escaping @Sendable (String?) -> Void) {
        do {
            let params = NWParameters.tcp
            if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
                tcp.enableKeepalive = true
                tcp.keepaliveIdle = 30
                tcp.noDelay = true
            }
            params.allowLocalEndpointReuse = true
            guard let p = NWEndpoint.Port(rawValue: port) else { ready("Bad port \(port)"); return }
            let l: NWListener
            if let local = Self.localEndpoint(port: p, loopbackOnly: loopbackOnly) {
                params.requiredLocalEndpoint = local
                l = try NWListener(using: params)
            } else {
                l = try NWListener(using: params, on: p)
            }
            let once = OnceFlag()
            l.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.fire() { ready(nil) }
                case .failed(let e): if once.fire() { ready("\(e)") }
                default: break
                }
            }
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.start(queue: queue)
            listener = l
        } catch {
            ready("\(error)")
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private func accept(_ c: NWConnection) {
        if case .hostPort(let host, _) = c.endpoint, !PrivateNetwork.allows(host) || (loopbackOnly && !Self.isLoopback(host)) {
            c.cancel()
            return
        }
        let peer: String
        if case .hostPort(let host, _) = c.endpoint { peer = "\(host)" } else { peer = "?" }
        c.start(queue: queue)
        // A peer that doesn't finish its request in 10 s is dropped (slowloris), unless it has upgraded by then.
        let upgraded = OnceFlag()
        queue.asyncAfter(deadline: .now() + 10) { if upgraded.fire() { c.cancel() } }
        readHeader(c, peer: peer, buffer: Data(), upgraded: upgraded)
    }

    private func readHeader(_ c: NWConnection, peer: String, buffer: Data, upgraded: OnceFlag) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, err in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if err != nil || (done && data == nil) { c.cancel(); return }
            guard let end = buf.range(of: Data("\r\n\r\n".utf8)) else {
                if buf.count > 16 * 1024 { c.cancel() } else { self.readHeader(c, peer: peer, buffer: buf, upgraded: upgraded) }
                return
            }
            let head = String(decoding: buf[buf.startIndex..<end.lowerBound], as: UTF8.self)
            let rest = Data(buf[end.upperBound...])
            self.route(c, peer: peer, head: head, rest: rest, upgraded: upgraded)
        }
    }

    private func route(_ c: NWConnection, peer: String, head: String, rest: Data, upgraded: OnceFlag) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET" else { respond(c, status: "405 Method Not Allowed", body: Data()); return }
        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            guard let i = l.firstIndex(of: ":") else { continue }
            headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        let path = String(parts[1].split(separator: "?").first ?? "/")

        if path == "/ws", headers["upgrade"]?.lowercased() == "websocket", let key = headers["sec-websocket-key"] {
            // A page in a browser on this Mac (loopback is allowed) must not be able to reach the socket:
            // a browser always sends Origin, and it has to be this server itself. Native clients send none.
            if let origin = headers["origin"], !Self.originAllowed(origin, host: headers["host"]) {
                respond(c, status: "403 Forbidden", body: Data("forbidden".utf8))
                return
            }
            _ = upgraded.fire()
            let reply = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(WS.acceptKey(key))\r\n\r\n"
            c.send(content: Data(reply.utf8), completion: .contentProcessed { [weak self] err in
                guard let self, err == nil else { c.cancel(); return }
                let ch = RemoteChannel(connection: c, queue: self.queue, peer: peer)
                self.onChannel(ch)
                self.readFrames(c, ch, buffer: rest, partial: nil)
            })
            return
        }
        if let page = pages(path) {
            respond(c, status: "200 OK", body: page.body, type: page.type)
        } else {
            respond(c, status: "404 Not Found", body: Data("not found".utf8), type: "text/plain")
        }
    }

    /// The page that opened the socket must have been served by this server, under an address that can't be a
    /// rebound public name: an IP literal, localhost, a `.local` name or a Tailscale name, and equal to the Host header.
    static func originAllowed(_ origin: String, host: String?) -> Bool {
        guard let h = URL(string: origin)?.host?.lowercased(), let host else { return false }
        let hostOnly = host.hasPrefix("[") ? String(host.dropFirst().prefix { $0 != "]" }) : String(host.split(separator: ":").first ?? "")
        guard hostOnly.lowercased() == h else { return false }
        var v4 = in_addr(), v6 = in6_addr()
        let literal = inet_pton(AF_INET, h, &v4) == 1 || inet_pton(AF_INET6, h, &v6) == 1
        return literal || h == "localhost" || h.hasSuffix(".local") || h.hasSuffix(".ts.net")
    }

    private func respond(_ c: NWConnection, status: String, body: Data, type: String = "text/plain") {
        var head = "HTTP/1.1 \(status)\r\nContent-Type: \(type); charset=utf-8\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        if status.hasPrefix("405") { head = head.replacingOccurrences(of: "Content-Type: text/plain; charset=utf-8\r\n", with: "") }
        var out = Data(head.utf8)
        out.append(body)
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }

    private func readFrames(_ c: NWConnection, _ ch: RemoteChannel, buffer: Data, partial: Data?) {
        var buf = buffer
        var assembling = partial
        do {
            while let f = try WS.decode(&buf, maxSize: ch.maxMessage) {
                switch f.opcode {
                case 8:
                    ch.close()
                    return
                case 9: ch.pong(f.payload)
                case 10: break
                case 1, 2, 0:
                    if f.opcode != 0 { assembling = f.payload } else { assembling?.append(f.payload) }
                    // Fragments add up: the whole message obeys the same limit as a single frame.
                    if (assembling?.count ?? 0) > ch.maxMessage { ch.close(); return }
                    if f.fin, let whole = assembling {
                        assembling = nil
                        ch.deliver(String(decoding: whole, as: UTF8.self))
                    }
                default: break
                }
            }
        } catch {
            ch.close()
            return
        }
        let keep = buf, keepPartial = assembling
        c.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, done, err in
            guard let self else { return }
            var next = keep
            if let data { next.append(data) }
            if err != nil || (done && data == nil) { ch.finish(); c.cancel(); return }
            self.readFrames(c, ch, buffer: next, partial: keepPartial)
        }
    }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    func fire() -> Bool { lock.withLock { defer { fired = true }; return !fired } }
}
