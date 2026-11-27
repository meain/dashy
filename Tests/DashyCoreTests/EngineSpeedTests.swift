import Foundation
import Testing
@testable import DashyCore

// The engine's speed work: the JSONSerialization-based parser and the typed updates built from it, the tail
// read of session logs, lazy tool diffs, capped terminal output, throttled `touched`, cost kept out of
// `record`, turn snapshot pruning, the save debounce's max wait and the incremental link index.

private func parse(_ s: String) throws -> JSONValue { try JSONValue.parse(Data(s.utf8)) }

// MARK: JSON

@Test func jsonParserKeepsBoolsIntsAndDoublesApart() throws {
    let v = try parse(#"{"t":true,"f":false,"one":1,"zero":0,"neg":-3,"half":1.5,"whole":2.0,"exp":1e3,"big":12345678901234567890,"n":null}"#)
    #expect(v["t"] == .bool(true))
    #expect(v["f"] == .bool(false))
    #expect(v["one"] == .int(1))
    #expect(v["zero"] == .int(0))
    #expect(v["neg"] == .int(-3))
    #expect(v["half"] == .double(1.5))
    // Written with a fraction or an exponent: a double, still readable as an integer.
    #expect(v["whole"]?.doubleValue == 2 && v["whole"]?.intValue == 2)
    #expect(v["exp"]?.doubleValue == 1000)
    #expect(v["big"]?.intValue == nil && v["big"]?.doubleValue == 12345678901234567890)
    #expect(v["n"] == .null)
    #expect(v["missing"] == nil)
}

@Test func jsonParserHandlesStringsNestingAndFragments() throws {
    let v = try parse(#"{"s":"a\"b\\c\né😀/","a":[1,"x",[true],{"k":null}],"o":{}}"#)
    #expect(v["s"] == .string("a\"b\\c\né😀/"))
    #expect(v["a"] == .array([.int(1), .string("x"), .array([.bool(true)]), .object(["k": .null])]))
    #expect(v["o"] == .object([:]))
    #expect(try parse("true") == .bool(true))
    #expect(try parse("\"hi\"") == .string("hi"))
    #expect(try parse("3") == .int(3))
    #expect(throws: (any Error).self) { try parse("{nope") }
    #expect(throws: (any Error).self) { try parse("") }
}

@Test func jsonParserMatchesTheCodableDecodeAndRoundTrips() throws {
    let text = #"{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s","update":{"sessionUpdate":"tool_call","toolCallId":"t1","title":"Edit a.go","kind":"edit","status":"pending","rawInput":{"file_path":"/a.go","replace_all":false,"n":2},"content":[{"type":"diff","path":"/a.go","oldText":"a","newText":"b"}]}}}"#
    let fast = try parse(text)
    let slow = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    #expect(fast == slow)
    #expect(try JSONValue.parse(fast.jsonData()) == fast)
}

@Test func typedUpdatesComeStraightFromJSON() throws {
    let call = try parse(#"{"sessionUpdate":"tool_call","toolCallId":"t1","title":"Run","kind":"execute","status":"in_progress","locations":[{"path":"/a","line":3}],"rawInput":{"command":"ls"},"rawOutput":null,"_meta":{"claudeCode":{"toolName":"Bash"}},"content":[{"type":"content","content":{"type":"text","text":"out"}},{"type":"terminal","terminalId":"x"}]}"#)
    guard case .toolCall(let f) = SessionUpdate(json: call) else { Issue.record("not a tool call"); return }
    #expect(f.toolCallId == "t1" && f.title == "Run" && f.kind == .execute && f.status == .inProgress)
    #expect(f.locations == [ToolCallLocation(path: "/a", line: 3)])
    #expect(f.rawInput == ["command": "ls"] && f.rawOutput == nil)
    #expect(f._meta?["claudeCode"]?["toolName"] == "Bash")
    #expect(f.content == [.content(.text("out")), .terminal(id: "x")])
    // The same fields as the Codable decode.
    let viaCodable = try call.decode(ToolCallFields.self)
    #expect(viaCodable == f)

    // Unknown kinds and statuses don't drop the update; a missing id does.
    let odd = try parse(#"{"sessionUpdate":"tool_call_update","toolCallId":"t2","kind":"new_kind","status":"weird"}"#)
    guard case .toolCallUpdate(let g) = SessionUpdate(json: odd) else { Issue.record("dropped"); return }
    #expect(g.kind == nil && g.status == nil)
    if case .unknown = SessionUpdate(json: try parse(#"{"sessionUpdate":"tool_call"}"#)) {} else { Issue.record("no id should be unknown") }

    guard case .usage(let u) = SessionUpdate(json: try parse(#"{"sessionUpdate":"usage_update","used":10,"size":100,"cost":{"amount":0.25,"currency":"USD"}}"#))
    else { Issue.record("no usage"); return }
    #expect(u.used == 10 && u.size == 100 && u.cost?.amount == 0.25)
    if case .unknown = SessionUpdate(json: try parse(#"{"sessionUpdate":"usage_update","used":1}"#)) {} else { Issue.record("bad usage should be unknown") }

    guard case .plan(let plan) = SessionUpdate(json: try parse(#"{"sessionUpdate":"plan","entries":[{"content":"a","status":"completed"},{"content":"b","priority":"high","status":"in_progress"}]}"#))
    else { Issue.record("no plan"); return }
    #expect(plan.map(\.content) == ["a", "b"] && plan[1].status == .inProgress && plan[1].priority == "high")

    guard case .configOptions(let opts) = SessionUpdate(json: try parse(#"{"sessionUpdate":"config_option_update","configOptions":[{"id":"model","name":"Model","category":"model","currentValue":"opus","options":[{"value":"opus","name":"Opus"},{"name":"More","options":[{"value":"haiku"}]}]}]}"#))
    else { Issue.record("no options"); return }
    #expect(opts.first?.type == "select" && opts.first?.currentString == "opus")
    #expect(opts.first?.options.map(\.value) == ["opus", "haiku"] && opts.first?.options[1].group == "More")

    guard case .availableCommands(let cmds) = SessionUpdate(json: try parse(#"{"sessionUpdate":"available_commands_update","availableCommands":[{"name":"compact","description":"Compact"}]}"#))
    else { Issue.record("no commands"); return }
    #expect(cmds == [AvailableCommand(name: "compact", description: "Compact")])

    guard case .agentMessageChunk(let b, let mid) = SessionUpdate(json: try parse(#"{"sessionUpdate":"agent_message_chunk","messageId":"m","content":{"type":"image","data":"QQ=="}}"#))
    else { Issue.record("no chunk"); return }
    #expect(b == .image(data: "QQ==", mimeType: "image/png") && mid == "m")
}

// MARK: Tail read

private func file(_ text: String) throws -> URL {
    let url = URL(fileURLWithPath: tempDir("tail")).appendingPathComponent("log.jsonl")
    try Data(text.utf8).write(to: url)
    return url
}

private func strings(_ lines: [Data]?) -> [String]? { lines?.map { String(decoding: $0, as: UTF8.self) } }

@Test func tailReadReturnsTheLastWholeLines() throws {
    let url = try file("one\ntwo\n\nthree\nfour\n")
    #expect(strings(SessionLog.tailLines(of: url, maxLines: 2)) == ["three", "four"])
    #expect(strings(SessionLog.tailLines(of: url, maxLines: 10)) == ["one", "two", "three", "four"])
    #expect(strings(SessionLog.tailLines(of: url, maxLines: .max)) == ["one", "two", "three", "four"])
    #expect(SessionLog.tailLines(of: url, maxLines: 0) == [])
    // Tiny chunks: lines span chunk boundaries, and the line the first read cuts is never returned in part.
    for size in 1...7 {
        #expect(strings(SessionLog.tailLines(of: url, maxLines: 2, chunkSize: size)) == ["three", "four"])
        #expect(strings(SessionLog.tailLines(of: url, maxLines: 4, chunkSize: size)) == ["one", "two", "three", "four"])
    }
    // No newline at the end: the last line still counts.
    let open = try file("a\nb\nc")
    #expect(strings(SessionLog.tailLines(of: open, maxLines: 2, chunkSize: 2)) == ["b", "c"])
    #expect(SessionLog.tailLines(of: URL(fileURLWithPath: "/nonexistent/x.jsonl"), maxLines: 3) == nil)
}

@Test func tailReadCopesWithHugeLines() throws {
    let huge = String(repeating: "x", count: 1_000_000)
    let url = try file("first\n\(huge)\nsmall\nlast\n")
    #expect(strings(SessionLog.tailLines(of: url, maxLines: 2, chunkSize: 4096)) == ["small", "last"])
    let three = try #require(SessionLog.tailLines(of: url, maxLines: 3, chunkSize: 4096))
    #expect(three.count == 3 && three[0].count == huge.utf8.count)
}

@Test func lastReplyTextReadsTheNewestAgentText() throws {
    func line(_ v: JSONValue) -> String { String(decoding: try! v.jsonData(), as: UTF8.self) }
    var lines = [
        line(["type": "assistant", "message": ["content": [["type": "text", "text": "old reply"]]]]),
        line(["type": "assistant", "message": ["content": [["type": "text", "text": "first"], ["type": "tool_use", "id": "t", "name": "Bash"], ["type": "text", "text": "newest"]]]]),
    ]
    // Filler after the reply pushes it out of the first 200-line window.
    for i in 0..<300 { lines.append(line(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": .string("t\(i)")]]]])) }
    lines.append(line(["type": "assistant", "isSidechain": true, "message": ["content": [["type": "text", "text": "subagent"]]]]))
    let url = try file(lines.joined(separator: "\n") + "\n")
    #expect(SessionLog.lastReplyText(in: url) == "newest")
    #expect(SessionLog.lastReplyText(in: try file("{\"type\":\"user\"}\n")) == nil)
}

// MARK: Tool calls

@Test func diffsAreComputedOnFirstReadOnly() {
    var t = ToolCallState(id: "e", kind: .edit)
    t.merge(ToolCallFields(toolCallId: "e", kind: .edit, content: [.diff(path: "/a", oldText: "a\nb", newText: "a\nc")]))
    #expect(t.diffsComputed == 0)
    #expect(t.diffStats.added == 1 && t.diffStats.removed == 1)
    #expect(t.fileDiffs.count == 1 && t.fileDiffs[0].path == "/a")
    #expect(t.diffsComputed == 1)
    // The same content again doesn't reset the cache; new content does.
    t.merge(ToolCallFields(toolCallId: "e", content: [.diff(path: "/a", oldText: "a\nb", newText: "a\nc")]))
    #expect(t.diffsComputed == 1)
    t.merge(ToolCallFields(toolCallId: "e", content: [.diff(path: "/b", oldText: nil, newText: "x\ny")]))
    #expect(t.fileDiffs.first?.path == "/b" && t.diffStats.added == 2)
}

@MainActor
@Test func aReplayDoesNotDiffEdits() {
    var r = AgentRecord(title: "t", cwd: "/tmp", projectPath: "/tmp")
    r.sessionId = "s"
    let edit = ToolCallFields(toolCallId: "e", title: "Edit", kind: .edit, status: .completed,
                              content: [.diff(path: "/a", oldText: "x", newText: "y")])
    let s = AgentSession(record: r)
    s.applyPreview(SessionPreview(sessionId: "s", title: nil, updates: [.toolCall(edit)], lastActivity: nil, turns: 0))
    #expect(s.tools["e"]?.diffsComputed == 0)
    #expect(s.changedFiles.map(\.path) == ["/a"])
}

@Test func liveTerminalOutputIsCapped() {
    var t = ToolCallState(id: "b", kind: .execute)
    let line = String(repeating: "y", count: 99) + "\n"
    for _ in 0..<3000 {
        var f = ToolCallFields(toolCallId: "b")
        f._meta = ["terminal_output_delta": ["data": .string(line)]]
        t.merge(f)
    }
    let out = t.terminalOutput ?? ""
    #expect(out.utf8.count <= ToolCallState.terminalOutputLimit)
    #expect(out.hasPrefix(ToolCallState.trimmedOutputMark))
    // Cut at a line start, and the newest output is all there.
    #expect(out.dropFirst(ToolCallState.trimmedOutputMark.count).hasPrefix("y") && out.hasSuffix(line))
}

@Test func editTextIsNotKeptTwice() {
    let big = String(repeating: "line\n", count: 100)
    var t = ToolCallState(id: "w")
    t.merge(ToolCallFields(toolCallId: "w", kind: .edit, content: [.diff(path: "/a", oldText: nil, newText: big)],
                           rawInput: ["file_path": "/a", "content": .string(big)]))
    #expect(t.rawInput?["file_path"] == "/a")
    #expect(t.rawInput?["content"]?.stringValue == "(101 lines, shown in the diff)")
    #expect(t.diffs.first?.newText == big)
    // Short text, and text the diff doesn't have, stay.
    var small = ToolCallState(id: "s")
    small.merge(ToolCallFields(toolCallId: "s", kind: .edit, content: [.diff(path: "/a", oldText: "a", newText: "b")],
                               rawInput: ["old_string": "a", "new_string": "b"]))
    #expect(small.rawInput?["new_string"] == "b")
}

@MainActor
@Test func touchedStampsMoveAtMostEveryThirtySeconds() {
    let s = AgentSession(record: AgentRecord(title: "t", cwd: "/tmp", projectPath: "/tmp"))
    var t = ToolCallState(id: "r", kind: .read)
    t.locations = [ToolCallLocation(path: "/tmp/a")]
    let start = Date()
    s.touch(t, now: start)
    s.touch(t, now: start.addingTimeInterval(10))
    #expect(s.touched["/tmp/a"] == start)
    t.locations.append(ToolCallLocation(path: "/tmp/b"))
    s.touch(t, now: start.addingTimeInterval(20))
    #expect(s.touched["/tmp/a"] == start && s.touched["/tmp/b"] == start.addingTimeInterval(20))
    s.touch(t, now: start.addingTimeInterval(31))
    #expect(s.touched["/tmp/a"] == start.addingTimeInterval(31))
}

@MainActor
@Test func costStaysOutOfTheRecordUntilSaved() {
    var r = AgentRecord(title: "t", cwd: "/tmp", projectPath: "/tmp")
    r.turnCosts = [1: 0.1]
    let s = AgentSession.fixture(record: r, updates: [], prompts: ["a", "b"])
    let before = s.record
    s.handle(.usage(UsageInfo(used: 5, size: 10, cost: Cost(amount: 0.4, currency: "USD"))))
    #expect(s.record == before)
    #expect(s.cost == 0.4)
    #expect(s.turnCosts == [1: 0.1, 2: 0.4])
    #expect(s.persistedRecord.cost == 0.4 && s.persistedRecord.turnCosts == [1: 0.1, 2: 0.4])
}

// MARK: Store

@Test func turnSnapshotsKeepTheFirstAndTheLastFew() {
    var snaps: [Int: String] = [:]
    for i in 1...50 { snaps[i] = "s\(i)" }
    let kept = AgentRecord.pruned(snaps, keepLast: 5)
    #expect(kept.keys.sorted() == [1, 46, 47, 48, 49, 50])
    #expect(AgentRecord.pruned(snaps, keepLast: 0).keys.sorted() == [1])
    #expect(AgentRecord.pruned([3: "a", 4: "b"], keepLast: 5) == [3: "a", 4: "b"])
    #expect(AgentRecord.pruned([:], keepLast: 0).isEmpty)
}

@MainActor
@Test func archivingKeepsOnlyTheFirstSnapshot() async throws {
    let store = AgentStore(persistence: Persistence(url: URL(fileURLWithPath: tempDir("prune") + "/state.json")))
    var r = AgentRecord(title: "t", cwd: "/tmp", projectPath: "/tmp")
    r.turnSnapshots = [1: "a", 2: "b", 3: "c"]
    let s = AgentSession(record: r)
    store.load(fixtures: [s])
    await store.archive(s, removeWorkspace: false)
    #expect(store.archived.first?.turnSnapshots == [1: "a"])
}

@Test func saveDebounceHasAMaxWait() async throws {
    let url = URL(fileURLWithPath: tempDir("maxwait") + "/state.json")
    let p = Persistence(url: url, debounce: 0.3, maxWait: 0.6)
    var state = PersistedState()
    state.recentProjects = ["/a"]
    // A save every 0.1 s never lets the 0.3 s debounce run out; the max wait still writes.
    let start = Date()
    while Date().timeIntervalSince(start) < 1.2 {
        p.save(state)
        try await Task.sleep(for: .milliseconds(100))
    }
    #expect(FileManager.default.fileExists(atPath: url.path))
    p.flush()
    let text = try String(contentsOf: url, encoding: .utf8)
    // Not pretty-printed.
    #expect(!text.contains("\n  "))
    #expect(p.load().recentProjects == ["/a"])
}

@MainActor
@Test func snoozeWatcherSleepsUntilTheNextSnoozeEnds() {
    let store = AgentStore(persistence: nil)
    let now = Date()
    #expect(store.nextSnoozeWait(now: now) == AgentStore.snoozeRecheck)
    var r = AgentRecord(title: "t", cwd: "/tmp", projectPath: "/tmp")
    r.snoozedUntil = now.addingTimeInterval(40)
    store.load(fixtures: [AgentSession(record: r)])
    #expect(abs(store.nextSnoozeWait(now: now) - 40.5) < 0.01)
    #expect(store.nextSnoozeWait(now: now.addingTimeInterval(100)) == 1)
}

@MainActor
@Test func waitingForAConnectingAgentNeedsNoPolling() async {
    let s = AgentSession(record: AgentRecord(title: "t", cwd: "/tmp", projectPath: "/tmp"))
    await s.waitWhileConnecting() // not connecting: returns at once
    s.setFixtureStatus(.connecting)
    let flag = Flag()
    let waiter = Task { @MainActor in await s.waitWhileConnecting(); flag.on = true }
    for _ in 0..<5 { await Task.yield() }
    #expect(!flag.on)
    s.setFixtureStatus(.ready)
    await waiter.value
    #expect(flag.on)
}

@MainActor private final class Flag { var on = false }

// MARK: Links

@Test func linkIndexOnlyWalksWhatCanStillChange() {
    var entries: [TranscriptEntry] = []
    for i in 0..<200 {
        entries.append(TranscriptEntry(kind: i % 2 == 0 ? .user : .agent, text: "see https://example.com/p\(i % 7) now", turn: i / 2))
    }
    var incremental = LinkIndex()
    incremental.update(entries, stableCount: entries.count - 1, epoch: 1)
    entries.append(TranscriptEntry(kind: .agent, text: "and https://example.com/new", turn: 100))
    incremental.update(entries, stableCount: entries.count - 1, epoch: 1)
    // The kept prefix covers 199 entries: only the one that became stable and the tail are walked.
    #expect(incremental.lastWalked == 2)
    entries[entries.count - 1].text += " plus https://example.com/more"
    incremental.update(entries, stableCount: entries.count - 1, epoch: 1)
    #expect(incremental.lastWalked == 1)
    var full = LinkIndex()
    full.update(entries)
    #expect(incremental.items == full.items && incremental.latestTurn == full.latestTurn)

    // A cut inside the kept prefix is noticed; so is a new epoch.
    entries.removeSubrange(150...)
    entries.append(TranscriptEntry(kind: .user, text: "https://example.com/after", turn: 76))
    incremental.update(entries, stableCount: entries.count - 1, epoch: 1)
    full = LinkIndex()
    full.update(entries)
    #expect(incremental.items == full.items)
    entries[0].text = "https://example.com/rewritten"
    incremental.update(entries, stableCount: entries.count - 1, epoch: 2)
    full = LinkIndex()
    full.update(entries)
    #expect(incremental.items == full.items)
}

@MainActor
@Test func aReplayDoesNotCountAsTouchingFiles() {
    var r = AgentRecord(title: "t", cwd: "/tmp", projectPath: "/tmp")
    r.sessionId = "s"
    let edit = ToolCallFields(toolCallId: "e", title: "Edit", kind: .edit, status: .completed,
                              content: [.diff(path: "/tmp/a.go", oldText: "x", newText: "y")])
    let s = AgentSession(record: r)
    // A forked or resumed session replays its history; none of that is a file being touched now.
    s.applyPreview(SessionPreview(sessionId: "s", title: nil, updates: [.toolCall(edit)], lastActivity: nil, turns: 0))
    #expect(s.touched.isEmpty)
    // A live edit is.
    s.handle(.toolCall(ToolCallFields(toolCallId: "e2", title: "Edit", kind: .edit, status: .inProgress,
                                      content: [.diff(path: "/tmp/b.go", oldText: "x", newText: "y")])))
    s.flushChunks()
    #expect(s.touched.keys.contains("/tmp/b.go"))
}
