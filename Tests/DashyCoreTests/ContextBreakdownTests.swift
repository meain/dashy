import Foundation
import Testing
@testable import DashyCore

private func text(_ n: Int) -> [ToolCallContent] { [.content(.text(String(repeating: "x", count: n)))] }

private func tool(_ id: String, _ title: String, _ kind: ToolKind, chars: Int = 0, path: String? = nil, command: String? = nil,
                  output: String? = nil, toolName: String? = nil) -> ToolCallState
{
    var t = ToolCallState(id: id, title: title, kind: kind, status: .completed, turn: 1)
    t.content = text(chars)
    if let path { t.locations = [ToolCallLocation(path: path)] }
    if let command { t.rawInput = ["command": .string(command)] }
    t.terminalOutput = output
    t.toolName = toolName
    return t
}

private func breakdown(_ entries: [TranscriptEntry], _ tools: [ToolCallState], used: Int, size: Int = 200_000,
                       replies: [String: String] = [:]) -> ContextBreakdown
{
    ContextBreakdown.make(entries: entries, tools: Dictionary(uniqueKeysWithValues: tools.map { ($0.id, $0) }), used: used,
                          size: size, subagentReplies: replies)
}

private func row(_ b: ContextBreakdown, _ kind: ContextBreakdown.Kind) -> ContextBreakdown.Row? { b.rows.first { $0.kind == kind } }

@Test
func rowsAddUpToTheRealTotalAndTheRemainderIsTheRest() {
    let b = breakdown([
        TranscriptEntry(kind: .user, text: String(repeating: "a", count: 700)),
        TranscriptEntry(kind: .tool("r1")), TranscriptEntry(kind: .tool("r2")), TranscriptEntry(kind: .tool("c1")),
        TranscriptEntry(kind: .agent, text: String(repeating: "b", count: 700), messageId: "m1"),
    ], [
        tool("r1", "Read A.swift", .read, chars: 7000, path: "/p/A.swift"),
        tool("r2", "Read A.swift", .read, chars: 3500, path: "/p/A.swift"),
        tool("c1", "make test", .execute, command: "make test", output: String(repeating: "o", count: 3491)),
    ], used: 20000)
    #expect(b.rows.map(\.kind) == [.rest, .files, .commands, .chat])
    #expect(b.rows.reduce(0) { $0 + $1.tokens } == 20000)
    #expect(row(b, .files)?.tokens == 3000)
    #expect(row(b, .files)?.count == 2)
    #expect(row(b, .files)?.top?.label == "A.swift")
    #expect(row(b, .files)?.top?.tokens == 3000)
    #expect(row(b, .files)?.top?.count == 2)
    #expect(row(b, .commands)?.tokens == 1000)
    #expect(row(b, .chat)?.tokens == 400)
    #expect(row(b, .rest)?.tokens == 15600)
}

@Test
func anEstimateOverTheTotalIsScaledDownWithNoRest() {
    let b = breakdown([TranscriptEntry(kind: .tool("r1")), TranscriptEntry(kind: .tool("c1"))], [
        tool("r1", "Read A.swift", .read, chars: 30002, path: "/p/A.swift"), // as much as the command: its output and its two characters
        tool("c1", "ls", .execute, chars: 30000, command: "ls"),
    ], used: 10000)
    #expect(row(b, .rest) == nil)
    #expect(b.rows.reduce(0) { $0 + $1.tokens } == 10000)
    #expect(row(b, .files)?.tokens == 5000)
}

@Test
func onlyWhatCameAfterTheLastCompactionCounts() {
    let b = breakdown([
        TranscriptEntry(kind: .tool("old")),
        TranscriptEntry(kind: .compaction, text: "Compacted"),
        TranscriptEntry(kind: .tool("new")),
    ], [
        tool("old", "Read Old.swift", .read, chars: 35000, path: "/p/Old.swift"),
        tool("new", "Read New.swift", .read, chars: 3500, path: "/p/New.swift"),
    ], used: 12000)
    #expect(row(b, .files)?.tokens == 1000)
    #expect(row(b, .files)?.top?.label == "New.swift")
    #expect(row(b, .rest)?.tokens == 11000)
}

@Test
func aLongCommandOutputCountsOnlyUpToWhatTheModelSaw() {
    let b = breakdown([TranscriptEntry(kind: .tool("c1"))],
                      [tool("c1", "make", .execute, command: "make", output: String(repeating: "o", count: 500_000))], used: 100_000)
    #expect(row(b, .commands)?.tokens == Int((Double(ContextBreakdown.commandOutputPreview + 4) / 3.5).rounded()))
}

@Test
func aSubagentRowWithoutContentTakesItsReply() {
    let b = breakdown([TranscriptEntry(kind: .tool("subagent-s1"))],
                      [tool("subagent-s1", "Find callers", .think, toolName: "Agent")], used: 5000,
                      replies: ["subagent-s1": String(repeating: "r", count: 7000)])
    #expect(row(b, .subagents)?.tokens == 2000)
    #expect(row(b, .subagents)?.top?.label == "Find callers")
}

@Test
func theSuggestionIsTheReplyBeforeTheLargestGroupStarts() {
    let anchor = TranscriptEntry(kind: .agent, text: "Plan made.", messageId: "m1")
    let entries = [
        TranscriptEntry(kind: .user, text: "go"), TranscriptEntry(kind: .tool("r1")), anchor,
        TranscriptEntry(kind: .user, text: "test it"), TranscriptEntry(kind: .tool("c1")), TranscriptEntry(kind: .tool("c2")),
        TranscriptEntry(kind: .agent, text: "Done.", messageId: "m2"),
    ]
    let tools = [
        tool("r1", "Read A.swift", .read, chars: 7000, path: "/p/A.swift"),
        tool("c1", "make test", .execute, command: "make test", output: String(repeating: "o", count: 29000)),
        tool("c2", "make test", .execute, command: "make test", output: String(repeating: "o", count: 29000)),
    ]
    let b = breakdown(entries, tools, used: 60000)
    #expect(b.suggestion == ContextBreakdown.Suggestion(entryId: anchor.id, label: "make test"))
    // Too small a share of the window to be worth a summary.
    #expect(breakdown(entries, tools, used: 60000, size: 1_000_000).suggestion == nil)
    // Nothing of the agent's before it to summarize from.
    #expect(breakdown(Array(entries.dropFirst(3)), tools, used: 60000).suggestion == nil)
}

@Test
func aReadWithoutTextIsSizedFromTheFileAndItsRange() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = dir.appendingPathComponent("a.txt").path
    try (1...10).map { _ in "0123456789" }.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
    // Ten lines of ten characters, each behind a line number.
    #expect(ContextBreakdown.readChars(path: path, input: nil) == 10 * (10 + ContextBreakdown.readLinePrefix))
    #expect(ContextBreakdown.readChars(path: path, input: ["offset": 9, "limit": 5]) == 2 * (10 + ContextBreakdown.readLinePrefix))
    #expect(ContextBreakdown.readChars(path: dir.appendingPathComponent("gone.txt").path, input: nil) == nil)

    let b = ContextBreakdown.make(entries: [TranscriptEntry(kind: .tool("r1"))],
                                  tools: ["r1": tool("r1", "Read a.txt", .read, path: path)], used: 1000, size: 200_000) { _ in 350 }
    #expect(b.rows.first { $0.kind == .files }?.tokens == 100)
}
