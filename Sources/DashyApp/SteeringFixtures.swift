import DashyCore
import Foundation

/// Fixtures for the `queued` and `retry` snapshot scenes.
@MainActor
extension Fixtures {
    /// Working on a long, silent test run: quiet for 6 minutes, with two messages queued behind the turn.
    static func queuedAndQuiet() -> AgentSession {
        let r = record("Run the suite and fix failures", project: "api-server", ago: 360, cost: 1.12)
        let s = AgentSession.fixture(record: r, updates: [
            config(model: "opus", mode: "acceptEdits"),
            text("agent_message_chunk", "Running the whole suite first so I can see everything that fails."),
            tool("t1", "make test", kind: .execute, status: .inProgress, command: "make test", toolName: "Bash",
                 output: "go test ./...\nok   internal/auth     2.1s\nok   internal/audit    4.8s\n"),
            usage(48_000, 1.12),
        ], prompts: ["Run the full test suite and fix whatever fails."], working: true)
        let a = TranscriptEntry(kind: .user, text: "Skip the integration tests, they need Docker.", turn: 2)
        let b = TranscriptEntry(kind: .user, text: "And keep the fixes in separate commits.", turn: 3)
        s.addFixtureEntry(a)
        s.addFixtureEntry(b)
        s.addFixtureQueued([a.id, b.id])
        s.setFixtureQuiet(minutes: 6)
        return s
    }

    /// `!command`s: a build that failed with a long scrolling output (sent to the agent), and a quick one added to the
    /// context only (⌘↩).
    static func shellRuns() -> AgentSession {
        let r = record("Fix the failing composer test", project: "api-server", ago: 90, cost: 0.31)
        let s = AgentSession.fixture(record: r, updates: [config(model: "opus", mode: "acceptEdits")], prompts: [])
        let long = (1...60).map { "Compiling Module\($0) (\($0) of 60)" }.joined(separator: "\n") + "\n✗ ComposerTests.testBang\nExecuted 41 tests, 1 failure\n"
        let failed = ShellRun(id: "a1", command: "make test", cwd: r.cwd, exitCode: 2, seconds: 14.2, output: long, totalLines: 63,
                              path: "/tmp/dashy-bang/a1/out.txt", truncated: true, timedOut: false, contextText: "")
        s.addFixtureEntry(TranscriptEntry(kind: .user, text: "$ make test", turn: 1, shell: failed))
        s.addFixtureEntry(TranscriptEntry(kind: .agent, text: "`testBang` expects the exit code in the card header. I'll fix `Composer.swift`.", turn: 1))
        let quick = ShellRun(id: "b1", command: "git status -sb", cwd: r.cwd, exitCode: 0, seconds: 0.1,
                             output: "## main...origin/main\n M Sources/DashyApp/Composer.swift\n", totalLines: 2,
                             path: "/tmp/dashy-bang/b1/out.txt", truncated: false, timedOut: false, contextText: "")
        s.addFixtureEntry(TranscriptEntry(kind: .notice(severity: "shell"), text: "$ git status -sb", turn: 1, shell: quick))
        return s
    }

    /// A sent review (two comments) and a message from another agent: the chat shows cards, not the raw prompt.
    static func chatCards() -> AgentSession {
        let r = record("Add retry to the client", project: "api-server", ago: 20, cost: 0.2)
        let s = AgentSession.fixture(record: r, updates: [config(model: "opus", mode: "acceptEdits")], prompts: [])
        let review = """
        Please address these 2 review comments:

        1. [comment 7f3a2c11] In \(r.cwd), commit kqxy "Add retry", svc/retry.go:48-52
        ```
        func retry(ctx context.Context) error {
            for i := 0; i < 3; i++ {
                // wait
        ```
        Would the fix be to make this work with a context deadline?

        2. [comment 91bb04aa] svc/retry.go:68
        why is this a pointer and not a value?

        Paths are relative to the repository named in each comment.
        """
        s.addFixtureEntry(TranscriptEntry(kind: .user, text: review, turn: 1))
        s.addFixtureEntry(TranscriptEntry(kind: .agent, text: "On it.", turn: 1))
        s.addFixtureEntry(TranscriptEntry(kind: .user, text: """
        Please address this review comment:

        1. [comment 7f3a2c11] svc/retry.go:48
        Earlier comment: Would the fix be to make this work with a context deadline?
        Claude: Yes, done in kqxy: the deadline comes from ctx.
        Follow-up: ok but what about the 3rd retry?
        It still sleeps the full backoff.

        Paths are relative to the repository root.
        """, turn: 2))
        s.addFixtureEntry(TranscriptEntry(kind: .user, text: "[Message from another Dashy agent, id 4be91c20. Answer with send_agent_message to 4be91c20 if a reply is needed.]\n\nCan you check the schema for the retry table?", turn: 2))
        return s
    }

    /// A turn cut short by an adapter crash (the Continue chip), then a message that failed because the API
    /// was overloaded (Retry on the banner).
    static func retryAndContinue() -> AgentSession {
        let r = record("Paginate the list endpoint", project: "api-server", ago: 40, cost: 0.64)
        let s = AgentSession.fixture(record: r, updates: [
            config(model: "sonnet", mode: "acceptEdits"),
            text("agent_message_chunk", "I'll add cursor pagination to `GET /items`: an opaque cursor over `(created_at, id)` and a `limit` capped at 200."),
            tool("t1", "Edit internal/api/items.go", kind: .edit, locations: ["\(home)/dev/work/api-server/internal/api/items.go"]),
            usage(31_000, 0.64),
        ], prompts: ["Add pagination to the list endpoint."])
        s.addFixtureEntry(TranscriptEntry(kind: .error, text: "Adapter exited: signal 9. The running turn was interrupted.", turn: 1))
        s.setFixtureRetry(error: "API Error: 529 {\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"Overloaded\"}}",
                          display: "Also add a test for the last page.")
        return s
    }
}
