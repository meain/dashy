import Foundation

// Remote control for the running app: one JSON request per connection over a Unix socket.
//
//   → {"cmd":"agents","args":{...}}\n
//   ← {"ok":true,"result":...}\n   or   {"ok":false,"error":"..."}\n

public extension DashyPaths {
    /// `DASHY_CONTROL_SOCKET` overrides it (tests, a second instance).
    static var controlSocket: String {
        if let p = ProcessInfo.processInfo.environment["DASHY_CONTROL_SOCKET"], !p.isEmpty { return p }
        // A debug instance gets its own socket so it doesn't take over the primary's.
        return appSupport.appendingPathComponent(isDebugInstance ? "control-debug.sock" : "control.sock").path
    }
}

public struct ControlError: Error, CustomStringConvertible, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

private let maxMessage = 4 << 20

private func makeAddress(_ path: String) throws -> sockaddr_un {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8CString)
    guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { throw ControlError("Socket path is too long: \(path)") }
    withUnsafeMutablePointer(to: &addr.sun_path) {
        $0.withMemoryRebound(to: CChar.self, capacity: bytes.count) { p in
            for (i, b) in bytes.enumerated() { p[i] = b }
        }
    }
    return addr
}

/// Read until a newline or EOF.
private func readLine(_ fd: Int32) -> Data? {
    var data = Data()
    var buf = [UInt8](repeating: 0, count: 64 * 1024)
    while data.count < maxMessage {
        let n = read(fd, &buf, buf.count)
        if n < 0 { if errno == EINTR { continue }; return nil }
        if n == 0 { break }
        if let nl = buf[0..<n].firstIndex(of: 10) {
            data.append(contentsOf: buf[0..<nl])
            return data
        }
        data.append(contentsOf: buf[0..<n])
    }
    return data.isEmpty ? nil : data
}

private func writeAll(_ fd: Int32, _ data: Data) {
    var bytes = Array(data)
    bytes.append(10)
    var sent = 0
    while sent < bytes.count {
        let n = bytes[sent...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        if n < 0 { if errno == EINTR { continue }; return }
        sent += n
    }
}

public final class ControlServer: @unchecked Sendable {
    public typealias Handler = @Sendable (_ cmd: String, _ args: JSONValue) async throws -> JSONValue

    public let path: String
    private let handler: Handler
    private var listenFd: Int32 = -1
    private var inode: ino_t = 0
    private let lock = NSLock()

    public init(path: String = DashyPaths.controlSocket, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    /// Bind the socket. A socket left by another (or a dead) instance is replaced, so the newest instance wins.
    public func start() throws {
        let addr = try makeAddress(path)
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ControlError("socket: \(String(cString: strerror(errno)))") }
        var a = addr
        let rc = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard rc == 0 else {
            let e = String(cString: strerror(errno))
            close(fd)
            throw ControlError("bind \(path): \(e)")
        }
        chmod(path, 0o600)
        guard listen(fd, 16) == 0 else {
            close(fd)
            throw ControlError("listen: \(String(cString: strerror(errno)))")
        }
        var st = stat()
        if stat(path, &st) == 0 { inode = st.st_ino }
        lock.withLock { listenFd = fd }
        let t = Thread { [weak self] in self?.acceptLoop(fd) }
        t.name = "dashy.control.accept"
        t.start()
    }

    public func stop() {
        let fd = lock.withLock { () -> Int32 in
            let f = listenFd
            listenFd = -1
            return f
        }
        guard fd >= 0 else { return }
        close(fd)
        var st = stat()
        // Only remove the socket if a newer instance hasn't replaced it.
        if stat(path, &st) == 0, st.st_ino == inode { unlink(path) }
    }

    private func acceptLoop(_ fd: Int32) {
        while true {
            let c = accept(fd, nil, nil)
            if c < 0 {
                if errno == EINTR { continue }
                return
            }
            var one: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            let t = Thread { [handler] in
                guard let line = readLine(c) else { close(c); return }
                let conn = ControlConnection(fd: c)
                let task = Task {
                    let reply = await ControlServer.respond(line, handler)
                    conn.finish(reply)
                }
                // A client that goes away (a killed `dashy-cli wait`) cancels its command instead of
                // leaving it running until the turn ends or times out.
                conn.watchPeer { task.cancel() }
            }
            t.start()
        }
    }

    static func respond(_ line: Data, _ handler: Handler) async -> Data {
        var out: JSONValue
        do {
            let req = try JSONValue.parse(line)
            guard let cmd = req["cmd"]?.stringValue else { throw ControlError("Missing \"cmd\"") }
            let result = try await handler(cmd, req["args"] ?? [:])
            out = ["ok": true, "result": result]
        } catch {
            let msg = (error as? ControlError)?.message ?? "\(error)"
            out = ["ok": false, "error": .string(msg)]
        }
        return (try? out.jsonData()) ?? Data(#"{"ok":false,"error":"encoding failed"}"#.utf8)
    }
}

/// One accepted connection after its request line: watches for the peer hanging up while the command runs,
/// and closes the descriptor exactly once, after both the reply is written and the watcher is gone.
final class ControlConnection: @unchecked Sendable {
    let fd: Int32
    private let lock = NSLock()
    private var source: DispatchSourceRead?
    private var done = false
    private var watcherGone = false
    private var closed = false

    init(fd: Int32) { self.fd = fd }

    /// Calls `onHangUp` once if the peer closes (EOF or an error) before `finish`.
    func watchPeer(_ onHangUp: @escaping @Sendable () -> Void) {
        lock.lock()
        if done { lock.unlock(); return }
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global(qos: .utility))
        source = src
        lock.unlock()
        let fd = self.fd
        src.setEventHandler { [weak src] in
            var buf = [UInt8](repeating: 0, count: 512)
            let n = recv(fd, &buf, buf.count, MSG_DONTWAIT)
            if n > 0 { return }  // stray bytes after the request: ignore
            if n < 0, errno == EAGAIN || errno == EINTR { return }
            onHangUp()
            src?.cancel()
        }
        // Strong on purpose: keeps this alive until the descriptor is closed; dispatch drops the handler after it runs.
        src.setCancelHandler { self.watcherEnded() }
        src.resume()
    }

    /// Write the reply, then close (now, or when the watcher has wound down).
    func finish(_ reply: Data) {
        writeAll(fd, reply)
        let (src, gone): (DispatchSourceRead?, Bool) = lock.withLock {
            done = true
            return (source, watcherGone)
        }
        if let src, !gone { src.cancel() } else { closeOnce() }
    }

    private func watcherEnded() {
        let finished: Bool = lock.withLock {
            watcherGone = true
            return done
        }
        if finished { closeOnce() }
    }

    private func closeOnce() {
        let first: Bool = lock.withLock {
            defer { closed = true }
            return !closed
        }
        if first { close(fd) }
    }
}

public enum ControlClient {
    /// Send one command to the running app and return its result.
    public static func call(_ cmd: String, _ args: JSONValue = [:], socket: String = DashyPaths.controlSocket) async throws -> JSONValue {
        let envelope: JSONValue = ["cmd": .string(cmd), "args": args]
        let request = try envelope.jsonData()
        return try await withCheckedThrowingContinuation { cont in
            let t = Thread {
                cont.resume(with: Result { try roundTrip(request, socket: socket) })
            }
            t.start()
        }
    }

    private static func roundTrip(_ request: Data, socket path: String) throws -> JSONValue {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ControlError("socket: \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = try makeAddress(path)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard rc == 0 else { throw ControlError("Dashy isn't running (no control socket at \(path))") }
        writeAll(fd, request)
        guard let line = readLine(fd) else { throw ControlError("Dashy closed the connection without replying") }
        let reply = try JSONValue.parse(line)
        if reply["ok"]?.boolValue == true { return reply["result"] ?? .null }
        throw ControlError(reply["error"]?.stringValue ?? "Unknown error")
    }
}

/// Runs `debug.*` commands on the main thread through the handler the app attached (debug instance only).
@MainActor
final class DebugBox: @unchecked Sendable {
    var handler: (@MainActor (String, JSONValue) async throws -> JSONValue)?

    func run(_ cmd: String, _ args: JSONValue) async throws -> JSONValue {
        guard DashyPaths.isDebugInstance, let handler else {
            throw ControlError("The debug channel only exists in the Dashy Debug instance (start it with `make debug-open`)")
        }
        return try await handler(cmd, args)
    }
}

/// The handler plus the socket, owned by the app (or a headless test).
@MainActor
public final class ControlService {
    public let server: ControlServer
    public let handler: ControlHandler

    public init(store: AgentStore, path: String = DashyPaths.controlSocket) {
        let h = ControlHandler(store: store)
        handler = h
        let box = RemoteBox()
        remoteBox = box
        let dbg = debugBox
        server = ControlServer(path: path) { cmd, args in
            if cmd == "remote-status" || cmd == "remote-pair" { return try await box.run(cmd) }
            if cmd.hasPrefix("debug.") { return try await dbg.run(cmd, args) }
            return try await h.handle(cmd, args)
        }
    }

    private let debugBox = DebugBox()
    /// The in-app debug channel (`dashy-cli debug ...`: screenshots and synthetic input). Only a debug instance
    /// accepts it; the primary answers every `debug.*` command with an error whatever is attached.
    public func attach(debug handler: @escaping @MainActor (_ cmd: String, _ args: JSONValue) async throws -> JSONValue) {
        guard DashyPaths.isDebugInstance else { return }
        debugBox.handler = handler
    }

    private let remoteBox: RemoteBox
    /// Lets `dashy-cli remote` reach the phone server.
    public func attach(remote host: RemoteHost) { remoteBox.host = host }

    public func start() throws { try server.start() }
    public func stop() { server.stop() }
}
