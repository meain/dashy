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

    /// Our own code for a request the adapter never answered (see `Connection.request(_:_:timeout:)`).
    public static let timedOut = -2

    public static func connectionClosed() -> ACPError { ACPError(code: -1, message: "connection closed") }

    public static func timedOut(_ method: String, after timeout: Duration) -> ACPError {
        ACPError(code: timedOut, message: "The adapter didn't answer \(method) within \(timeout.components.seconds)s. Try again.")
    }

    public var isTimeout: Bool { code == ACPError.timedOut }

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

    /// Send a request and wait for its answer.
    ///
    /// With a `timeout`, a request the adapter doesn't answer in time fails with `ACPError.timedOut`, and a
    /// late answer is ignored. `quietSession` turns the timeout into a silence limit, for `session/load`: the
    /// answer comes after the whole history was replayed, which can take a while, so the clock restarts with
    /// every message that arrives for that session. Leave `timeout` nil for `session/prompt`: a turn has no
    /// upper bound.
    public func request(_ method: String, _ params: JSONValue, timeout: Duration? = nil,
                        quietSession: String? = nil) async throws -> JSONValue
    {
        if closed { throw ACPError.connectionClosed() }
        let id = nextId
        nextId += 1
        return try await withCheckedThrowingContinuation { cont in
            pending[id] = cont
            do {
                try send(["jsonrpc": "2.0", "id": .int(id), "method": .string(method), "params": params])
                if let timeout { startTimer(id: id, method: method, timeout: timeout, quietSession: quietSession) }
            } catch {
                pending[id] = nil
                cont.resume(throwing: error)
            }
        }
    }

    public func request<P: Encodable, R: Decodable>(_ method: String, _ params: P, as: R.Type = R.self,
                                                    timeout: Duration? = nil, quietSession: String? = nil) async throws -> R
    {
        let result = try await request(method, try JSONValue(encoding: params), timeout: timeout, quietSession: quietSession)
        return try result.decode(R.self)
    }

    // MARK: Timeouts

    private var timers: [Int: Task<Void, Never>] = [:]
    /// The session each timed request with a silence limit watches, by request id.
    private var watching: [Int: String] = [:]
    /// When a message last arrived for each watched session. Empty unless such a request is in flight, so
    /// `receive` pays nothing for it otherwise.
    private var lastHeard: [String: ContinuousClock.Instant] = [:]

    private func startTimer(id: Int, method: String, timeout: Duration, quietSession: String?) {
        if let quietSession {
            watching[id] = quietSession
            lastHeard[quietSession] = .now
        }
        timers[id] = Task { [weak self] in
            var wait = timeout
            while true {
                try? await Task.sleep(for: wait)
                guard !Task.isCancelled, let self, let next = await self.expire(id, method: method, timeout: timeout) else { return }
                wait = next
            }
        }
    }

    /// Fail request `id` if its time is up. Returns how much longer to wait when it isn't, nil when it is settled.
    private func expire(_ id: Int, method: String, timeout: Duration) -> Duration? {
        guard pending[id] != nil else { return nil }
        if let sid = watching[id], let heard = lastHeard[sid] {
            let quiet = ContinuousClock.now - heard
            if quiet < timeout { return timeout - quiet }
        }
        let cont = pending.removeValue(forKey: id)
        clearTimer(id)
        log?("timed out: \(method) (request \(id))")
        cont?.resume(throwing: ACPError.timedOut(method, after: timeout))
        return nil
    }

    private func clearTimer(_ id: Int) {
        timers.removeValue(forKey: id)?.cancel()
        guard let sid = watching.removeValue(forKey: id) else { return }
        if !watching.values.contains(sid) { lastHeard[sid] = nil }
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
            if !lastHeard.isEmpty, let sid = params["sessionId"]?.stringValue, lastHeard[sid] != nil { lastHeard[sid] = .now }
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
        clearTimer(intId)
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
        for (_, t) in timers { t.cancel() }
        timers.removeAll()
        watching.removeAll()
        lastHeard.removeAll()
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
