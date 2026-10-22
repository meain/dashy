import Foundation

public struct ACPError: Error, Sendable, CustomStringConvertible {
    public var code: Int
    public var message: String
    public var data: JSONValue?

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    public static let methodNotFound = -32601
    public static let invalidParams = -32602
    public static let internalError = -32603

    public static func connectionClosed() -> ACPError { ACPError(code: -1, message: "connection closed") }

    public var description: String { "ACP error \(code): \(message)" }
}

/// Handles messages the agent sends to us. Notifications are delivered in order;
/// each inbound request runs in its own task so a pending permission doesn't block updates.
public protocol ConnectionHandler: AnyObject, Sendable {
    func handleNotification(method: String, params: JSONValue) async
    func handleRequest(method: String, params: JSONValue) async throws -> JSONValue
    func connectionClosed(error: Error?) async
}

/// Splits a byte stream into newline-delimited frames.
struct LineSplitter {
    private var buffer = Data()

    mutating func append(_ data: Data) -> [Data] {
        buffer.append(data)
        var lines: [Data] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            if !line.isEmpty { lines.append(Data(line)) }
        }
        return lines
    }

    var remainder: Data { buffer }
}

/// JSON-RPC 2.0 over newline-delimited JSON (ACP's stdio transport).
public actor Connection {
    private let output: FileHandle
    private let input: FileHandle
    private weak var handler: (any ConnectionHandler)?
    private var nextId = 1
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var closed = false
    private var readTask: Task<Void, Never>?
    private let log: (@Sendable (String) -> Void)?

    /// - Parameters:
    ///   - input: where the agent's messages arrive (its stdout).
    ///   - output: where we write (its stdin).
    public init(input: FileHandle, output: FileHandle, log: (@Sendable (String) -> Void)? = nil) {
        self.input = input
        self.output = output
        self.log = log
    }

    public func start(handler: any ConnectionHandler) {
        // A write to an adapter that just died must throw, not kill the app.
        signal(SIGPIPE, SIG_IGN)
        self.handler = handler
        let lines = Connection.lineStream(from: input)
        readTask = Task { [weak self] in
            for await line in lines {
                guard let self else { return }
                await self.receive(line)
            }
            await self?.finish(error: nil)
        }
    }

    /// Reads with `readabilityHandler` (much faster than byte-wise async iteration for large frames).
    static func lineStream(from handle: FileHandle) -> AsyncStream<Data> {
        AsyncStream { continuation in
            let splitter = LockedSplitter()
            handle.readabilityHandler = { h in
                let chunk = h.availableData
                if chunk.isEmpty {
                    h.readabilityHandler = nil
                    continuation.finish()
                    return
                }
                for line in splitter.append(chunk) { continuation.yield(line) }
            }
            continuation.onTermination = { _ in handle.readabilityHandler = nil }
        }
    }

    // MARK: Outgoing

    public func request(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        if closed { throw ACPError.connectionClosed() }
        let id = nextId
        nextId += 1
        return try await withCheckedThrowingContinuation { cont in
            pending[id] = cont
            do {
                try send(["jsonrpc": "2.0", "id": .int(id), "method": .string(method), "params": params])
            } catch {
                pending[id] = nil
                cont.resume(throwing: error)
            }
        }
    }

    public func request<P: Encodable, R: Decodable>(_ method: String, _ params: P, as: R.Type = R.self) async throws -> R {
        let result = try await request(method, try JSONValue(encoding: params))
        return try result.decode(R.self)
    }

    public func notify(_ method: String, _ params: JSONValue) throws {
        if closed { throw ACPError.connectionClosed() }
        try send(["jsonrpc": "2.0", "method": .string(method), "params": params])
    }

    private func send(_ message: JSONValue) throws {
        var data = try message.jsonData()
        log?("→ \(String(decoding: data.prefix(2000), as: UTF8.self))")
        data.append(0x0A)
        try output.write(contentsOf: data)
    }

    // MARK: Incoming

    private func receive(_ line: Data) async {
        log?("← \(String(decoding: line.prefix(2000), as: UTF8.self))")
        guard let msg = try? JSONValue.parse(line) else {
            log?("dropping non-JSON line")
            return
        }
        let method = msg["method"]?.stringValue
        let id = msg["id"]

        if let method {
            let params = msg["params"] ?? .null
            if let id, !id.isNull {
                // Inbound request: answer asynchronously so long waits (permissions) don't block the stream.
                Task { [weak self] in
                    guard let self else { return }
                    await self.answer(id: id, method: method, params: params)
                }
            } else {
                await handler?.handleNotification(method: method, params: params)
            }
            return
        }

        guard let intId = id?.intValue, let cont = pending.removeValue(forKey: intId) else { return }
        if let err = msg["error"] {
            cont.resume(throwing: ACPError(code: err["code"]?.intValue ?? ACPError.internalError,
                                           message: err["message"]?.stringValue ?? "unknown error",
                                           data: err["data"]))
        } else {
            cont.resume(returning: msg["result"] ?? .null)
        }
    }

    private func answer(id: JSONValue, method: String, params: JSONValue) async {
        guard let handler else { return }
        let reply: JSONValue
        do {
            let result = try await handler.handleRequest(method: method, params: params)
            reply = ["jsonrpc": "2.0", "id": id, "result": result]
        } catch let e as ACPError {
            var err: JSONValue = ["code": .int(e.code), "message": .string(e.message)]
            if let d = e.data { err = err.setting("data", d) }
            reply = ["jsonrpc": "2.0", "id": id, "error": err]
        } catch {
            reply = ["jsonrpc": "2.0", "id": id,
                     "error": ["code": .int(ACPError.internalError), "message": .string("\(error)")]]
        }
        if !closed { try? send(reply) }
    }

    // MARK: Lifecycle

    public func close() {
        readTask?.cancel()
        input.readabilityHandler = nil
        try? output.close()
        finishPending(error: ACPError.connectionClosed())
    }

    private func finish(error: Error?) async {
        guard !closed else { return }
        finishPending(error: error ?? ACPError.connectionClosed())
        await handler?.connectionClosed(error: error)
    }

    private func finishPending(error: Error) {
        closed = true
        let conts = pending
        pending.removeAll()
        for (_, c) in conts { c.resume(throwing: error) }
    }

    public var isClosed: Bool { closed }
}

/// LineSplitter guarded for use from the FileHandle callback thread.
final class LockedSplitter: @unchecked Sendable {
    private var splitter = LineSplitter()
    private let lock = NSLock()

    func append(_ data: Data) -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        return splitter.append(data)
    }
}
