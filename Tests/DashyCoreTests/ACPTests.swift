import Foundation
import Testing
@testable import DashyCore

// MARK: - JSONValue

@Test func jsonValueRoundTrip() throws {
    let v: JSONValue = ["a": 1, "b": [true, nil, 2.5, "x"], "c": ["d": "e"]]
    let back = try JSONValue.parse(v.jsonData())
    #expect(back == v)
    #expect(back["a"]?.intValue == 1)
    #expect(back["b"]?[0]?.boolValue == true)
    #expect(back["b"]?[1]?.isNull == true)
    #expect(back["c"]?["d"]?.stringValue == "e")
}

@Test func lineSplitterHandlesPartialFrames() {
    var s = LineSplitter()
    #expect(s.append(Data("{\"a\":1}\n{\"b\"".utf8)).count == 1)
    let rest = s.append(Data(":2}\n\n".utf8))
    #expect(rest.count == 1)
    #expect(String(decoding: rest[0], as: UTF8.self) == "{\"b\":2}")
}

// MARK: - Decoding

@Test func decodesSessionUpdates() throws {
    let chunk = SessionUpdate(json: ["sessionUpdate": "agent_message_chunk", "messageId": "m1",
                                     "content": ["type": "text", "text": "hi"]])
    guard case .agentMessageChunk(let b, let mid) = chunk else { Issue.record("wrong case"); return }
    #expect(b.text == "hi")
    #expect(mid == "m1")

    let tool = SessionUpdate(json: ["sessionUpdate": "tool_call", "toolCallId": "t1", "title": "Edit a.go",
                                    "kind": "edit", "status": "pending",
                                    "content": [["type": "diff", "path": "/a.go", "oldText": nil, "newText": "x"]],
                                    "locations": [["path": "/a.go", "line": 3]]])
    guard case .toolCall(let f) = tool else { Issue.record("wrong case"); return }
    #expect(f.kind == .edit)
    #expect(f.locations?.first?.line == 3)
    if case .diff(let p, let o, let n)? = f.content?.first {
        #expect(p == "/a.go")
        #expect(o == nil)
        #expect(n == "x")
    } else { Issue.record("expected diff") }

    // Unknown enum values must not drop the update.
    let odd = SessionUpdate(json: ["sessionUpdate": "tool_call_update", "toolCallId": "t1", "kind": "teleport",
                                   "status": "weird"])
    guard case .toolCallUpdate(let u) = odd else { Issue.record("wrong case"); return }
    #expect(u.kind == nil)

    let usage = SessionUpdate(json: ["sessionUpdate": "usage_update", "used": 10, "size": 100,
                                     "cost": ["amount": 0.5, "currency": "USD"]])
    guard case .usage(let us) = usage else { Issue.record("wrong case"); return }
    #expect(us.fraction == 0.1)
    #expect(us.cost?.amount == 0.5)

    if case .unknown(let k, _) = SessionUpdate(json: ["sessionUpdate": "future_thing"]) {
        #expect(k == "future_thing")
    } else { Issue.record("expected unknown") }
}

@Test func decodesGroupedConfigOptions() throws {
    let json: JSONValue = [
        "id": "model", "name": "Model", "category": "model", "type": "select", "currentValue": "b",
        "options": [["group": "g", "name": "Group", "options": [["value": "a", "name": "A"], ["value": "b", "name": "B"]]]],
    ]
    let o = try json.decode(SessionConfigOption.self)
    #expect(o.options.map(\.value) == ["a", "b"])
    #expect(o.currentOptionName == "B")
}

@Test func permissionOutcomeShape() {
    #expect(PermissionOutcome.selected("x").json == ["outcome": ["outcome": "selected", "optionId": "x"]])
    #expect(PermissionOutcome.cancelled.json == ["outcome": ["outcome": "cancelled"]])
}

// MARK: - AskUserQuestion forms

func askRequest(multi: Bool = false, two: Bool = false) -> ElicitationRequest {
    var props: [String: JSONValue] = [:]
    let opts: JSONValue = [
        ["const": "Red", "title": "Red", "description": "warm",
         "_meta": ["_claude/askUserQuestionOption": ["preview": "#f00"]]],
        ["const": "Blue", "title": "Blue"],
    ]
    props["question_0"] = multi
        ? ["type": "array", "title": "Color", "items": ["anyOf": opts]]
        : ["type": "string", "title": "Color", "oneOf": opts]
    props["question_0_custom"] = ["type": "string", "title": "Other"]
    if two {
        props["question_0"] = props["question_0"]!.setting("description", "Which color?")
        props["question_1"] = ["type": "string", "description": "Which size?", "oneOf": [["const": "S", "title": "S"]]]
        props["question_1_custom"] = ["type": "string"]
    }
    return ElicitationRequest(json: ["mode": "form", "sessionId": "s", "message": two ? "Please answer" : "Which color?",
                                     "requestedSchema": ["type": "object", "properties": .object(props)]])
}

@Test func parsesQuestionForm() throws {
    let form = try #require(QuestionForm(request: askRequest()))
    #expect(form.questions.count == 1)
    let q = form.questions[0]
    #expect(q.question == "Which color?")
    #expect(q.header == "Color")
    #expect(q.options.first?.preview == "#f00")
    #expect(q.options.first?.description == "warm")

    var a = QuestionAnswers()
    a.select(q, "Blue")
    a.custom[q.key] = "  navy  "
    #expect(form.content(for: a) == ["question_0": "Blue", "question_0_custom": "navy"])
}

@Test func parsesMultiQuestionAndMultiSelect() throws {
    let form = try #require(QuestionForm(request: askRequest(multi: true, two: true)))
    #expect(form.questions.map(\.key) == ["question_0", "question_1"])
    #expect(form.questions[0].question == "Which color?")
    #expect(form.questions[0].multiSelect)
    var a = QuestionAnswers()
    a.select(form.questions[0], "Red")
    a.select(form.questions[0], "Blue")
    a.select(form.questions[0], "Red") // toggles off
    #expect(form.content(for: a) == ["question_0": ["Blue"]])
}

@Test func nonQuestionElicitationIsGeneric() {
    let r = ElicitationRequest(json: ["mode": "form", "message": "Login", "requestedSchema": [
        "type": "object", "required": ["user"],
        "properties": ["user": ["type": "string", "title": "User"], "remember": ["type": "boolean"]],
    ]])
    #expect(QuestionForm(request: r) == nil)
    let g = GenericForm(request: r)
    #expect(g.fields.map(\.key) == ["remember", "user"])
    #expect(g.fields.first { $0.key == "user" }?.required == true)
}

// MARK: - Connection with a fake agent

final class Recorder: ConnectionHandler, @unchecked Sendable {
    let lock = NSLock()
    var notifications: [String] = []
    var closed = false
    func handleNotification(method: String, params: JSONValue) async {
        lock.withLock { notifications.append(params["n"]?.stringValue ?? method) }
    }
    func handleRequest(method: String, params: JSONValue) async throws -> JSONValue {
        if method == "slow" { try await Task.sleep(for: .milliseconds(200)); return "slow-done" }
        if method == "fail" { throw ACPError(code: 42, message: "nope") }
        return ["echo": params]
    }
    func connectionClosed(error: Error?) async { lock.withLock { closed = true } }
}

/// The "agent" end of a pair of pipes, scripted from the test.
struct FakeAgent {
    let toClient = Pipe()
    let fromClient = Pipe()

    func send(_ v: JSONValue) throws {
        var d = try v.jsonData()
        d.append(0x0A)
        try toClient.fileHandleForWriting.write(contentsOf: d)
    }

    func readLine() throws -> JSONValue {
        var buf = Data()
        while true {
            let byte = fromClient.fileHandleForReading.readData(ofLength: 1)
            if byte.isEmpty || byte[0] == 0x0A { break }
            buf.append(byte)
        }
        return try JSONValue.parse(buf)
    }
}

@Test func connectionCorrelatesRequestsAndAnswersInbound() async throws {
    let agent = FakeAgent()
    let conn = Connection(input: agent.toClient.fileHandleForReading, output: agent.fromClient.fileHandleForWriting)
    let rec = Recorder()
    await conn.start(handler: rec)

    // Outgoing request answered by the fake agent.
    async let result = conn.request("ping", ["x": 1])
    let req = try agent.readLine()
    #expect(req["method"]?.stringValue == "ping")
    try agent.send(["jsonrpc": "2.0", "id": req["id"]!, "result": "pong"])
    #expect(try await result == "pong")

    // Error responses become ACPError.
    async let failing = conn.request("boom", [:])
    let req2 = try agent.readLine()
    try agent.send(["jsonrpc": "2.0", "id": req2["id"]!, "error": ["code": -32602, "message": "bad"]])
    do { _ = try await failing; Issue.record("expected error") } catch let e as ACPError { #expect(e.code == -32602) }

    // Notifications arrive in order; a slow inbound request doesn't block them.
    try agent.send(["jsonrpc": "2.0", "id": 100, "method": "slow", "params": [:]])
    for i in 0..<5 { try agent.send(["jsonrpc": "2.0", "method": "session/update", "params": ["n": .string("n\(i)")]]) }
    try agent.send(["jsonrpc": "2.0", "id": 101, "method": "fail", "params": [:]])
    try agent.send(["jsonrpc": "2.0", "id": 102, "method": "echo", "params": ["v": 7]])

    var replies: [Int: JSONValue] = [:]
    for _ in 0..<3 {
        let r = try agent.readLine()
        replies[r["id"]!.intValue!] = r
    }
    #expect(replies[101]?["error"]?["code"]?.intValue == 42)
    #expect(replies[102]?["result"]?["echo"]?["v"]?.intValue == 7)
    #expect(replies[100]?["result"]?.stringValue == "slow-done")
    #expect(rec.lock.withLock { rec.notifications } == ["n0", "n1", "n2", "n3", "n4"])

    // EOF fails pending requests and reports closure.
    async let orphan = conn.request("never", [:])
    _ = try agent.readLine()
    try agent.toClient.fileHandleForWriting.close()
    do { _ = try await orphan; Issue.record("expected closed") } catch {}
    try await Task.sleep(for: .milliseconds(50))
    #expect(rec.lock.withLock { rec.closed })
}

// MARK: - Client handlers

@Test func fileSystemReadWithLineAndLimit() throws {
    let path = NSTemporaryDirectory() + "dashy-fs-\(UUID().uuidString).txt"
    try ClientFileSystem.write(path: path, content: "a\nb\nc\nd")
    #expect(try ClientFileSystem.read(path: path, line: nil, limit: nil) == "a\nb\nc\nd")
    #expect(try ClientFileSystem.read(path: path, line: 2, limit: 2) == "b\nc")
    #expect(try ClientFileSystem.read(path: path, line: 9, limit: nil) == "")
    #expect(throws: ACPError.self) { try ClientFileSystem.read(path: "relative.txt", line: nil, limit: nil) }
}

@Test func agentTerminalsRunAndTruncate() async throws {
    let t = AgentTerminals()
    let id = try await t.create(CreateTerminalRequest(sessionId: "s", command: "printf", args: ["0123456789"], env: nil,
                                                      cwd: "/tmp", outputByteLimit: 4), defaultCwd: "/tmp")
    let exit = try await t.waitForExit(id)
    #expect(exit.exitCode == 0)
    let out = try await t.output(id)
    #expect(out.output == "6789")
    #expect(out.truncated)

    let id2 = try await t.create(CreateTerminalRequest(sessionId: "s", command: "echo hi && exit 3", args: nil, env: nil,
                                                       cwd: nil, outputByteLimit: nil), defaultCwd: "/tmp")
    #expect(try await t.waitForExit(id2).exitCode == 3)
    #expect(try await t.output(id2).output == "hi\n")
}

// MARK: - Plan approval detection

@Test func planApprovalSurvivesAIRShape() {
    // An AIR client gets no kind, name or _meta on the tool call; the option ids and plan input remain.
    let air = PendingRequest(kind: .permission(RequestPermissionRequest(
        sessionId: "s", toolCall: ToolCallFields(toolCallId: "p", rawInput: ["plan": "## Plan"]), options: [
            PermissionOption(optionId: "exit-plan-auto", name: "Yes, and use auto mode", kind: .allowAlways),
            PermissionOption(optionId: "exit-plan-default", name: "Yes, and manually approve edits", kind: .allowOnce),
            PermissionOption(optionId: "reject", name: "No, keep planning", kind: .rejectOnce),
        ])), toolCallId: "p")
    #expect(air.isPlanApproval)

    let bash = PendingRequest(kind: .permission(RequestPermissionRequest(
        sessionId: "s", toolCall: ToolCallFields(toolCallId: "b", kind: .execute, rawInput: ["command": "ls"]), options: [
            PermissionOption(optionId: "allow-once", name: "Yes", kind: .allowOnce),
            PermissionOption(optionId: "reject", name: "No", kind: .rejectOnce),
        ])), toolCallId: "b")
    #expect(!bash.isPlanApproval)
}
