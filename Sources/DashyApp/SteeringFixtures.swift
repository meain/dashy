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
