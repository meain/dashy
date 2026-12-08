import Foundation
import Testing
@testable import DashyCore

@Test func bangCommandNeedsALeadingBangAndSomethingAfterIt() {
    #expect(BangShell.command(in: "!git status") == "git status")
    #expect(BangShell.command(in: "!  ls -la ") == "ls -la")
    #expect(BangShell.command(in: "!") == nil)
    #expect(BangShell.command(in: "\\!literal") == nil)
    #expect(BangShell.command(in: "hello !x") == nil)
}

@Test func bangRunKeepsExitCodeAndMergesStderr() async {
    let run = await BangShell.run("echo out; echo err >&2; exit 3", cwd: "/tmp")
    #expect(run.exitCode == 3)
    #expect(run.output.contains("out") && run.output.contains("err"))
    #expect(!run.truncated)
    #expect(run.contextText.contains("exit code: 3"))
    #expect(run.contextText.contains("$ echo out; echo err >&2; exit 3"))
    #expect(!run.contextText.contains("full output is in"))
}

@Test func bangRunTruncatesTheAgentsCopyButKeepsTheWholeFile() async throws {
    let run = await BangShell.run("seq 1 1000", cwd: "/tmp")
    #expect(run.exitCode == 0)
    #expect(run.totalLines == 1000)
    // The user's card has everything.
    #expect(run.output.hasSuffix("1000\n") && run.output.contains("\n500\n"))
    // The agent's copy is capped, starts with the head, ends with the tail, and says where the rest is.
    #expect(run.truncated)
    #expect(run.contextText.contains("full output is in \(run.path)"))
    #expect(run.contextText.contains("\n1\n") && run.contextText.contains("\n1000\n"))
    #expect(!run.contextText.contains("\n500\n"))
    #expect(run.contextText.contains("lines omitted"))
    let onDisk = try String(contentsOfFile: run.path, encoding: .utf8)
    #expect(onDisk.contains("\n500\n"))
}

@Test func bangRunStripsColourCodesAndReportsNoOutput() async {
    let coloured = await BangShell.run("printf '\\033[31mred\\033[0m\\n'", cwd: "/tmp")
    #expect(coloured.output == "red\n")
    let quiet = await BangShell.run("true", cwd: "/tmp")
    #expect(quiet.contextText.contains("(no output)"))
}

@Test func bangRunInAMissingDirectoryFailsWithoutThrowing() async {
    let run = await BangShell.run("ls", cwd: "/tmp/dashy-no-such-dir-\(UUID().uuidString)")
    #expect(run.exitCode == 127)
    #expect(!run.output.isEmpty)
}

@Test func bangRunStopsAfterTheTimeout() async {
    let run = await BangShell.run("sleep 5", cwd: "/tmp", timeout: 0.3)
    #expect(run.timedOut)
    #expect(run.exitCode == Shell.timedOutStatus)
}

@MainActor
@Test func contextOnlyShellOutputGoesInFrontOfTheNextPromptOnce() async {
    let s = AgentSession.fixture(record: AgentRecord(title: "t", cwd: "/tmp", projectPath: "/tmp"), updates: [])
    let run = await BangShell.run("echo hi", cwd: "/tmp")
    s.addShellContext(run)
    // It shows as a card right away, with no turn.
    #expect(s.entries.last?.shell?.command == "echo hi")
    #expect(s.turn == 0)
    let first = s.takePromptBlocks([.text("what now?")])
    #expect(first.count == 2)
    #expect(first[0].text?.contains("exit code: 0") == true)
    #expect(first[1].text == "what now?")
    #expect(s.takePromptBlocks([.text("again")]).count == 1)
}

@MainActor @Test func liveShellShowsOutputWhileRunningAndCancelStopsIt() async throws {
    let live = LiveShell(command: "echo first; sleep 30")
    let task = Task { await BangShell.run("echo first; sleep 30", cwd: "/tmp", live: live) }
    // The first line arrives while the command is still running.
    var waited = 0.0
    while !live.output.contains("first"), waited < 5 { try await Task.sleep(nanoseconds: 100_000_000); waited += 0.1 }
    #expect(live.output.contains("first"))
    #expect(live.lines == 1)
    live.cancel()
    let run = await task.value
    #expect(run.cancelled)
    #expect(!run.timedOut)
    #expect(run.seconds < 10)
    #expect(run.output.contains("first") && run.output.contains("[cancelled]"))
    #expect(run.contextText.contains("the user cancelled it"))
}

@MainActor @Test func cancellingTwiceAndAfterTheEndDoesNothing() async {
    let live = LiveShell(command: "true")
    let run = await BangShell.run("true", cwd: "/tmp", live: live)
    live.cancel()
    live.cancel()
    #expect(!run.cancelled)
    #expect(run.exitCode == 0)
}
