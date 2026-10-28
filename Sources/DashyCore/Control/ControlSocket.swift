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
                Task {
                    let reply = await ControlServer.respond(line, handler)
                    writeAll(c, reply)
                    close(c)
                }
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
        server = ControlServer(path: path) { cmd, args in
            if cmd == "remote-status" || cmd == "remote-pair" { return try await box.run(cmd) }
            return try await h.handle(cmd, args)
        }
    }

    private let remoteBox: RemoteBox
    /// Lets `dashy-cli remote` reach the phone server.
    public func attach(remote host: RemoteHost) { remoteBox.host = host }

    public func start() throws { try server.start() }
    public func stop() { server.stop() }
}
