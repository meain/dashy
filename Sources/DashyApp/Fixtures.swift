import DashyCore
import Foundation

/// Canned agents that look like the design mockups. Used by `--snapshot` and for previews.
@MainActor
enum Fixtures {
    static let home = NSHomeDirectory()

    static func record(_ title: String, project: String, ws: String? = nil, iso: Isolation = .sameDirectory,
                       ago: TimeInterval, cost: Double) -> AgentRecord
    {
        let projectPath = "\(home)/dev/work/\(project)"
        let cwd = ws.map { "\(home)/workspaces/work/\(project)-\($0)" } ?? projectPath
        var r = AgentRecord(title: title, cwd: cwd, projectPath: projectPath, isolation: iso, workspaceName: ws)
        r.lastActivityAt = Date().addingTimeInterval(-ago)
        r.cost = cost
        return r
    }

    static func text(_ kind: String, _ t: String, _ mid: String = UUID().uuidString) -> SessionUpdate {
        SessionUpdate(json: ["sessionUpdate": .string(kind), "messageId": .string(mid), "content": ["type": "text", "text": .string(t)]])
    }

    static func config(model: String = "opus", mode: String = "acceptEdits", effort: String = "default") -> SessionUpdate {
        SessionUpdate(json: ["sessionUpdate": "config_option_update", "configOptions": [
            ["id": "mode", "name": "Mode", "category": "mode", "type": "select", "currentValue": .string(mode), "options": [
                ["value": "default", "name": "Manual"], ["value": "acceptEdits", "name": "Accept edits"],
                ["value": "plan", "name": "Plan"], ["value": "auto", "name": "Auto"],
            ]],
            ["id": "model", "name": "Model", "category": "model", "type": "select", "currentValue": .string(model), "options": [
                ["value": "opus", "name": "Opus 5.5"], ["value": "sonnet", "name": "Sonnet 5.5"], ["value": "haiku", "name": "Haiku 5.5"],
            ]],
            ["id": "effort", "name": "Effort", "category": "thought_level", "type": "select", "currentValue": .string(effort), "options": [
                ["value": "default", "name": "Default"], ["value": "low", "name": "Low"], ["value": "medium", "name": "Medium"],
                ["value": "high", "name": "High"],
            ]],
        ]])
    }

    static func usage(_ used: Int, _ cost: Double) -> SessionUpdate {
        SessionUpdate(json: ["sessionUpdate": "usage_update", "used": .int(used), "size": 200_000,
                             "cost": ["amount": .double(cost), "currency": "USD"]])
    }

    static func plan(_ items: [(String, String)]) -> SessionUpdate {
        SessionUpdate(json: ["sessionUpdate": "plan", "entries": .array(items.map {
            ["content": .string($0.0), "priority": "medium", "status": .string($0.1)]
        })])
    }

    static func tool(_ id: String, _ title: String, kind: ToolKind, status: ToolCallStatus = .completed,
                     content: [ToolCallContent]? = nil, locations: [String] = [], command: String? = nil,
                     toolName: String? = nil, output: String? = nil, exit: Int? = nil) -> SessionUpdate
    {
        var f = ToolCallFields(toolCallId: id, title: title, kind: kind, status: status, content: content,
                               locations: locations.map { ToolCallLocation(path: $0) },
                               rawInput: command.map { ["command": .string($0)] })
        var meta: [String: JSONValue] = [:]
        if let toolName { meta["claudeCode"] = ["toolName": .string(toolName)] }
        if let output { meta["terminal_output"] = ["terminal_id": .string(id), "data": .string(output)] }
        if let exit { meta["terminal_exit"] = ["terminal_id": .string(id), "exit_code": .int(exit)] }
        if !meta.isEmpty { f._meta = .object(meta) }
        return .toolCall(f)
    }

    static let refreshOld = """
    func (m *Refresher) ensureFresh(ctx context.Context, s Subject) (*Token, error) {
    \ttok, err := m.store.Get(ctx, s.ID)
    \tif err != nil {
    \t\treturn nil, err
    \t}
    \tif tok.Expired() {
    \t\ttok, err = m.issuer.Refresh(ctx, tok)
    \t}
    \treturn tok, err
    }
    """

    static let refreshNew = """
    func (m *Refresher) ensureFresh(ctx context.Context, s Subject) (*Token, error) {
    \ttok, err := m.store.Get(ctx, s.ID)
    \tif err != nil {
    \t\treturn nil, err
    \t}
    \tif tok.ExpiresWithin(m.skew) {
    \t\tv, err, _ := m.sf.Do(s.ID, func() (any, error) {
    \t\t\treturn m.issuer.Refresh(context.Background(), tok)
    \t\t})
    \t\tif err != nil {
    \t\t\treturn nil, err
    \t\t}
    \t\ttok = v.(*Token)
    \t}
    \treturn tok, nil
    }
    """

    /// A session whose window is mostly test output and one file read three times, for the context popover.
    static func contextHeavy() -> AgentSession {
        let r = record("Review rail files", project: "dashy", ago: 4, cost: 3.12)
        let rail = "\(r.cwd)/Sources/DashyApp/Views/ReviewRail.swift"
        func body(_ chars: Int) -> [ToolCallContent] { [.content(.text(String(repeating: "x", count: chars)))] }
        let s = AgentSession.fixture(record: r, updates: [
            config(model: "opus", mode: "acceptEdits"),
            tool("c1", "Read ReviewRail.swift", kind: .read, content: body(24000), locations: [rail], toolName: "Read"),
            tool("c2", "Read ReviewModel.swift", kind: .read, content: body(52000), locations: ["\(r.cwd)/Sources/DashyApp/Views/ReviewModel.swift"], toolName: "Read"),
            tool("c3", "Find callers of railFiles", kind: .think, content: body(38000), toolName: "Agent"),
            text("agent_message_chunk", "The rail lists files per commit now. I'll run the tests next.", "m1"),
            text("user_message_chunk", "Run the tests and fix what fails."),
            tool("c4", "make test", kind: .execute, command: "make test", toolName: "Bash", output: String(repeating: "o", count: 29000), exit: 1),
            tool("c5", "Read ReviewRail.swift", kind: .read, content: body(24000), locations: [rail], toolName: "Read"),
            tool("c6", "Edit ReviewRail.swift", kind: .edit, content: [.diff(path: rail, oldText: String(repeating: "a", count: 6000), newText: String(repeating: "b", count: 8000))], toolName: "Edit"),
            tool("c7", "make test", kind: .execute, command: "make test", toolName: "Bash", output: String(repeating: "o", count: 28000), exit: 1),
            tool("c8", "Read ReviewRail.swift", kind: .read, content: body(19000), locations: [rail], toolName: "Read"),
            tool("c9", "make test", kind: .execute, command: "make test", toolName: "Bash", output: String(repeating: "o", count: 27000), exit: 0),
            tool("c10", "rg railFiles", kind: .search, content: body(9000), toolName: "Grep"),
            text("agent_message_chunk", "All tests pass now.", "m2"),
            usage(148_000, 3.12),
        ], prompts: ["List the files under each commit in the Review rail."], working: false)
        return s
    }

    static func tokenRefresh() -> AgentSession {
        let r = record("Fix token refresh race", project: "api-server", ws: "token-refresh", iso: .jjWorkspace, ago: 2, cost: 1.84)
        let base = r.cwd + "/internal/auth"
        let s = AgentSession.fixture(record: r, updates: [
            config(model: "opus", mode: "acceptEdits"),
            text("agent_message_chunk", "Two goroutines can both see the token as expired before either stores the new one. I'll guard the refresh with a per-subject **singleflight** so only one refresh runs per subject."),
            tool("t1", "Read 4 files", kind: .read, locations: ["\(base)/middleware/refresh.go", "\(base)/token/store.go"], toolName: "Read"),
            tool("t2", "Edit refresh.go", kind: .edit, content: [.diff(path: "\(base)/middleware/refresh.go", oldText: refreshOld, newText: refreshNew)], toolName: "Edit"),
            tool("t3", "Write refresh_race_test.go", kind: .edit, content: [.diff(path: "\(base)/middleware/refresh_race_test.go", oldText: nil, newText: (1...58).map { "// line \($0)" }.joined(separator: "\n"))], toolName: "Write"),
            plan([("Reproduce the double refresh", "completed"), ("Guard refresh with singleflight", "completed"), ("Run race test", "in_progress"), ("Clean up old mutex", "pending")]),
            usage(144_000, 1.84),
        ], prompts: ["The refresh middleware sometimes issues two refreshes for the same token under load. Find the race and fix it, add a test."], working: true)
        s.record.turnCosts = [1: 0.12, 2: 0.31, 3: 0.52, 4: 0.58, 5: 1.12, 6: 1.31, 7: 1.84]
        s.addFixturePending(.permission(RequestPermissionRequest(
            sessionId: "s", toolCall: ToolCallFields(toolCallId: "t4", title: "go test -race ./internal/auth/...", kind: .execute,
                                                     rawInput: ["command": "go test -race ./internal/auth/..."]),
            options: [PermissionOption(optionId: "allow", name: "Allow once", kind: .allowOnce),
                      PermissionOption(optionId: "always", name: "Always allow go test", kind: .allowAlways),
                      PermissionOption(optionId: "reject", name: "Deny", kind: .rejectOnce)])), toolCallId: "t4")
        return s
    }

    static func adxPlan() -> AgentSession {
        let r = record("ADX SKU downsize plan", project: "data-infra", ago: 180, cost: 0.62)
        let s = AgentSession.fixture(record: r, updates: [config(mode: "plan"), usage(62_000, 0.62),
                                                          text("agent_message_chunk", "I've looked at the cluster metrics for the last 30 days.")],
                                     prompts: ["Plan how we can downsize the prod ADX cluster SKU safely."], working: true)
        // The shape an AIR client gets: no kind or _meta, only the adapter's option ids and the plan input.
        let f = ToolCallFields(toolCallId: "p1", title: "Ready to code?",
                               rawInput: ["plan": "## Plan\n- Downsize prod ADX from **E16** to **E8**\n- Move 3 tables to cold cache\n- Add a rollback gate on ingestion latency"])
        s.addFixturePending(.permission(RequestPermissionRequest(sessionId: "s", toolCall: f, options: [
            PermissionOption(optionId: "exit-plan-auto", name: "Yes, and use auto mode", kind: .allowAlways),
            PermissionOption(optionId: "exit-plan-clear-auto", name: "Yes, clear context and use auto mode", kind: .allowAlways),
            PermissionOption(optionId: "exit-plan-bypass", name: "Yes, and bypass permissions", kind: .allowAlways),
            PermissionOption(optionId: "exit-plan-default", name: "Yes, and manually approve edits", kind: .allowOnce),
            PermissionOption(optionId: "reject", name: "No, keep planning", kind: .rejectOnce),
        ])), toolCallId: "p1")
        return s
    }

    static func auditV2() -> AgentSession {
        let r = record("Migrate audit events to v2", project: "pipeline", ws: "audit-v2", iso: .jjWorkspace, ago: 12, cost: 2.10)
        let s = AgentSession.fixture(record: r, updates: [
            config(), usage(96_000, 2.10),
            plan([("Find v1 consumers", "completed"), ("Define schema", "completed"), ("Update schema", "in_progress"), ("Translate shim", "pending"), ("Switch consumers", "pending"), ("Tests", "pending")]),
            tool("g1", "grep AuditV1", kind: .search, toolName: "Grep"),
            tool("e1", "Edit schema.go", kind: .edit, status: .inProgress, locations: ["\(r.cwd)/internal/audit/schema.go"], toolName: "Edit"),
            SessionUpdate(json: ["sessionUpdate": "subagent_update", "sessionId": "c1", "title": "Explore", "description": "find v1 consumers", "state": ["state": "running"]]),
        ], prompts: ["Migrate the audit events pipeline to the v2 schema."], working: true)
        return s
    }

    static func flakyE2E() -> AgentSession {
        let r = record("Flaky e2e: org invite", project: "api-server", ws: "e2e-invite", iso: .jjWorkspace, ago: 40, cost: 0.95)
        return AgentSession.fixture(record: r, updates: [
            config(model: "sonnet"), usage(44_000, 0.95),
            tool("b1", "npm test -- invite.spec.ts", kind: .execute, status: .inProgress, locations: ["\(r.cwd)/internal/auth/token/store.go"],
                 command: "npm test -- invite.spec.ts", toolName: "Bash",
                 output: "  ✓ creates invite (812ms)\n  ✓ accepts invite (1.2s)\n  … retrying expired invite (run 7/20)"),
        ], prompts: ["The org invite e2e test is flaky. Find out why."], working: true)
    }

    static func dashySkeleton() -> AgentSession {
        let r = record("dashy: ACP client skeleton", project: "dashy", ago: 2, cost: 1.32)
        return AgentSession.fixture(record: r, updates: [
            config(), usage(78_000, 1.32),
            tool("w1", "Write Transport.swift", kind: .edit, content: [.diff(path: "\(r.cwd)/Sources/ACP/Transport.swift", oldText: nil, newText: (1...88).map { "// \($0)" }.joined(separator: "\n"))], toolName: "Write"),
            text("agent_thought_chunk", "thinking about request id correlation…"),
        ], prompts: ["Sketch the ACP client transport."], working: true)
    }

    static func goBump() -> AgentSession {
        let r = record("Bump Go to 1.27", project: "user-management", ws: "go127", iso: .jjWorkspace, ago: 3600, cost: 0.58)
        return AgentSession.fixture(record: r, updates: [
            config(model: "sonnet"), usage(36_000, 0.58),
            tool("e", "Edit go.mod", kind: .edit, content: [.diff(path: "\(r.cwd)/go.mod", oldText: "go 1.26\n", newText: "go 1.27\n")], toolName: "Edit"),
            text("agent_message_chunk", "Finished. Bumped go.mod and toolchain, fixed 2 vet warnings, all tests pass. 6 files changed."),
            .unknown(kind: "x", .null),
        ], prompts: ["Bump Go to 1.27 and fix anything that breaks."], unread: true)
    }

    static func saveHook() -> AgentSession {
        var r = AgentRecord(title: "Fix format-on-save hook", cwd: "\(home)/dev/work/editor-config", projectPath: "\(home)/dev/work/editor-config")
        r.lastActivityAt = Date().addingTimeInterval(-7200)
        r.cost = 0.31
        // Idle itself, with a watcher still running in the background (the yellow dot).
        let watcher = SessionUpdate(json: ["sessionUpdate": "async_task_spawned", "asyncTaskId": "w1", "name": "Watch tests",
                                           "taskType": "shell", "description": "Run tests on every save", "canStop": true])
        let s = AgentSession.fixture(record: r, updates: [config(model: "sonnet"),
                                                           text("agent_message_chunk", "The hook now only runs for buffers with an active language server."), watcher],
                                     prompts: ["Fix the save hook so it does not run in non-LSP buffers."])
        return s
    }

    static func telemetryQuestion() -> AgentSession {
        let r = record("Tenant cache telemetry", project: "api-server", ws: "tenant-otel", iso: .jjWorkspace, ago: 1, cost: 0.44)
        let s = AgentSession.fixture(record: r, updates: [config(mode: "plan"), usage(30_000, 0.44),
                                                          tool("r", "Read 6 files", kind: .read, toolName: "Read")],
                                     prompts: ["Add OpenTelemetry spans around the tenant cache lookups and expose hit rate as a metric"], working: true)
        let req = ElicitationRequest(json: ["mode": "form", "sessionId": "s", "message": "Please answer the following questions.",
                                            "requestedSchema": ["type": "object", "properties": [
            "question_0": ["type": "string", "title": "Export", "description": "Where should the cache hit rate be exported?", "oneOf": [
                ["const": "Existing OTel meter", "title": "Existing OTel meter", "description": "Reuse the meter from pkg/telemetry; shows up in the current Grafana board.",
                 "_meta": ["_claude/askUserQuestionOption": ["preview": "meter := telemetry.Meter(\"tenantcache\")\nhits, _ := meter.Int64Counter(\n    \"tenant_cache.lookups\",\n    metric.WithDescription(\"lookups by result\"),\n)\nhits.Add(ctx, 1, metric.WithAttributes(\n    attribute.Bool(\"hit\", ok),\n))"]]],
                ["const": "Prometheus /metrics", "title": "Prometheus /metrics", "description": "Add a promhttp handler; separate from the OTel pipeline."],
                ["const": "Both", "title": "Both", "description": "Bridge OTel → Prometheus exporter."],
            ]],
            "question_0_custom": ["type": "string", "title": "Other"],
            "question_1": ["type": "string", "title": "Span names", "description": "How should spans be named?", "oneOf": [
                ["const": "tenantcache.get", "title": "tenantcache.get"], ["const": "cache.lookup", "title": "cache.lookup"],
            ]],
            "question_1_custom": ["type": "string", "title": "Other"],
        ]]])
        if let form = QuestionForm(request: req) { s.addFixturePending(.question(form)) }
        return s
    }

    /// A finished agent whose review rounds were folded into a summary that hasn't gone to the agent yet.
    static func summarized() -> AgentSession {
        let r = record("Fix token refresh race", project: "api-server", ws: "token-refresh", iso: .jjWorkspace, ago: 3, cost: 2.40)
        let s = AgentSession.fixture(record: r, updates: [
            config(model: "opus", mode: "acceptEdits"),
            text("agent_message_chunk", "Two goroutines can both see the token as expired before either stores the new one. I guarded the refresh with a per-subject **singleflight** so only one refresh runs per subject, and added a race test."),
            usage(61_000, 2.40),
        ], prompts: ["The refresh middleware sometimes issues two refreshes for the same token under load. Find the race and fix it, add a test."])
        s.addFixtureSummary("""
        1. Primary Request and Intent: address two rounds of review comments on the refresh fix in `internal/audit/consumer.go` and its test.
        2. Key Technical Concepts: singleflight per subject; `DecodeStrict` vs `Decode`; wrapping errors with `%w`.
        3. Files and Code Sections:
           - `internal/audit/consumer.go`: kept `DecodeStrict` because it rejects v1 payloads that carry a trailing schema field; wrapped the error with `%w` and added a `decodeErrors` counter.
           - `internal/audit/v2_test.go`: added a table test for unknown schema versions and moved it to package `audit_test`.
        4. Errors and fixes: the first table test passed for the wrong reason (it never reached `DecodeStrict`); fixed by feeding it a v1 payload.
        5. Problem Solving: no open troubleshooting.
        6. Decisions and things not to do: don't switch back to `Decode`; keep the singleflight key on the subject id, not the token id.
        7. Pending Tasks: the v1 shim in `shim.go` still uses `Decode`.
        8. Current Work: the second review round had just been applied and the tests were green.
        9. Optional Next Step: update `shim.go`, if the user asks.

        The user's messages in that part, word for word:
        - Here are 2 review comments on your changes. Respond to each one: answer it if it asks something, change the code if it asks for a change, or both. 1. consumer.go:4 Why DecodeStrict and not Decode? 2. consumer.go:6 Wrap the error and count decode failures.
        - Here are 1 review comments on your changes. 1. v2_test.go:1 Use package audit_test so this only exercises the public API.
        """, pending: true)
        return s
    }

    /// Three agents for the compaction chips: one just compacted while idle (with a summary and Undo), one two
    /// minutes from being compacted, and one whose compaction was just undone (Redo).
    static func compactions() -> [AgentSession] {
        func compacted(_ title: String, ago: TimeInterval, cost: Double, compaction: Bool) -> AgentSession {
            var r = record(title, project: "api-server", ws: "token-refresh", iso: .jjWorkspace, ago: ago, cost: cost)
            r.sessionId = "fixture-\(UUID().uuidString.prefix(6))"
            var updates: [SessionUpdate] = [
                config(model: "opus", mode: "acceptEdits"),
                text("agent_message_chunk", "Two goroutines can both see the token as expired before either stores the new one. I guarded the refresh with a per-subject **singleflight** and added a race test. Tests pass.", "msg_fixture_1"),
                usage(152_300, cost),
            ]
            if compaction {
                let id = "c-\(UUID().uuidString.prefix(6))"
                updates += [
                    SessionUpdate(json: ["sessionUpdate": "compaction_update", "compactionId": .string(id), "status": "in_progress"]),
                    SessionUpdate(json: ["sessionUpdate": "compaction_update", "compactionId": .string(id), "status": "completed",
                                         "summary": [["type": "text", "text": "1. Primary Request and Intent: fix the race in the token refresh middleware.\n2. Key Technical Concepts: per-subject singleflight.\n3. Current Work: the race test passes; nothing is open."]]]),
                    SessionUpdate(json: ["sessionUpdate": "compaction_update", "compactionId": .string(id), "status": "completed",
                                         "_meta": ["jetbrains": ["air": ["contextCompaction": ["trigger": "idle", "preTokens": 152_300, "postTokens": 13_305]]]]]),
                    usage(44_000, cost),
                ]
            }
            let s = AgentSession.fixture(record: r, updates: updates,
                                         prompts: ["The refresh middleware sometimes issues two refreshes for the same token under load. Find the race and fix it, add a test."])
            s.idleCompactionConfig = { IdleCompaction.Config(enabled: true, minTokens: 100_000, countdown: true) }
            // The fixture marks a compaction nobody asked for as automatic; these were idle ones.
            s.record.compactions = s.record.compactions.map { $0.map { var m = $0; m.trigger = .idle; return m } }
            return s
        }
        let done = compacted("Fix token refresh race", ago: 3, cost: 2.40, compaction: true)
        // A silent compaction doesn't move `lastActivityAt`, so it is older than the compaction.
        done.record.lastActivityAt = Date().addingTimeInterval(-3 * 3600)
        let armed = compacted("Tenant cache invalidation", ago: 52 * 60, cost: 1.10, compaction: false)
        armed.setCacheClock(CacheClock(lastRequestAt: Date().addingTimeInterval(-52 * 60), ttl: 3600))
        let restored = compacted("ADX SKU downsize plan", ago: 5 * 3600, cost: 0.86, compaction: true)
        restored.record.compactions = restored.record.compactions.map {
            $0.map { var m = $0; m.restoredSessionId = restored.record.sessionId; m.restoredAtTurn = restored.turn; return m }
        }
        return [done, armed, restored]
    }

    /// Widgets covering every block type, for the `widgets` scenes. They go through the real parser.
    static func widgets() -> [AgentWidget] {
        func make(_ id: String, _ title: String, _ blocks: JSONValue, summary: JSONValue? = nil, pin: Bool? = nil) -> AgentWidget {
            try! AgentWidget.parse(id: id, title: title, blocks: blocks, summary: summary, pin: pin)
        }
        let since = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-192 * 60))
        // Oldest first: the last one is the newest, so it is the one that starts open.
        return [
            make("gallery", "Gallery", [
                ["type": "kv", "items": [["key": "Env", "value": "dev"], ["key": "Image", "value": "9f3a1c"], ["key": "Branch", "value": "fix/e2e"]]],
                ["type": "chips", "items": ["prod", "eu-sw", "DP-1234"]],
                ["type": "log", "lines": ["14:41 stage eu ok", "14:55 stage us 3/5 pods", "15:02 stage us 4/5 pods", "15:08 stage us 5/5 pods"], "max": 3],
                ["type": "code", "text": "go test ./... -run TestQueryReports"],
                ["type": "links", "items": [["text": "PR 7291", "url": "https://example.com/7291", "note": "failing run"], ["text": "No url", "note": "plain"]]],
                ["type": "markdown", "text": "Likely a **slow query**; see `cache.go:48`."],
                ["type": "markdown", "text": "Needs review\n- [ ] [signed report links #7546](https://example.com/1), opened 17 hours ago\n- [x] [front-door reporting blob #3802](https://example.com/2), opened 17 hours ago\n- [ ] plain task, no link\nBlocked\n- [ ] [test-org cache #6684](https://example.com/3), opened 28 days ago"],
                ["type": "progress", "label": "Regions", "value": 0.5, "detail": "2 of 4 on the new image"],
            ]),
            make("review", "Review comments", [
                ["type": "checklist", "items": [["text": "cache.go: TTL from config", "done": true], ["text": "cache.go: drop mutex", "done": true],
                                                ["text": "handler: nil check", "done": true], ["text": "docs: flags", "done": true],
                                                ["text": "store_test: miss path"], ["text": "handler: rename (ask)"]]],
            ]),
            make("fix", "Dev e2e fix", [
                ["type": "metric", "label": "Dev e2e", "value": "4 failing", "tone": "error", "since": .string(since), "trend": [3, 3, 4, 4, 5, 4]],
                ["type": "compare", "columns": ["Test", "Before", "After"], "rows": [["QueryHistory", "fail", "pass"], ["QuerySummary", "fail", "pending"], ["AuthzMock", "n/a", "running"]]],
            ], summary: ["text": "4 failing · 1 fixed", "tone": "warn"]),
            make("alerts", "On-call alerts", [
                ["type": "callout", "text": "Promote stage to prod?", "tone": "warn",
                 "buttons": [["label": "Promote", "action": "promote", "primary": true], ["label": "Hold", "action": "hold"], ["label": "Open PR", "open": "https://example.com/pr"],
                             ["label": "Delete", "action": "delete", "confirm": true]]],
                ["type": "stats", "items": [["text": "Firing", "value": 2, "tone": "error"], ["text": "EARN", "value": 1], ["text": "ATLAS", "value": 1]]],
                ["type": "steps", "items": [["text": "adx-throttled", "state": "running", "note": "looking"], ["text": "eventhub-lag", "state": "done", "note": "fixed"], ["text": "disk-full", "state": "failed"]]],
            ], pin: true),
            make("rollout", "Rollout", [
                ["type": "progress", "label": "Stage regions", "value": 0.5],
                ["type": "steps", "items": [["text": "dev", "state": "done"], ["text": "stage eu", "state": "done"], ["text": "stage us", "state": "3/5 pods"], ["text": "prod", "state": "held", "note": "needs OK"]]],
                ["type": "table", "columns": ["Region", "Pods", "State"], "rows": [["eu", "5/5", "done"], ["us", "3/5", "running"], ["asia", "0/5", "todo"]]],
                ["type": "metric", "label": "5xx", "detail": "last 15 min", "value": "0.2%", "tone": "ok"],
            ]),
        ].reversed()
    }

    /// A wakeup due soon, a cron, and one that fired and one cancelled, for the Wakeups tab.
    static func wakeups() -> [Wakeup] {
        let now = Date()
        return [
            Wakeup(id: "w1", kind: .wakeup, prompt: "Check CI on #482 and re-run lint if it is red", reason: "Check CI on #482",
                   scheduledAt: now.addingTimeInterval(-60), due: now.addingTimeInterval(252)),
            Wakeup(id: "c1", kind: .cron, prompt: "Poll the deploy and report if it changed", scheduleText: "Every 5 minutes", jobId: "0c851f24",
                   recurring: true, scheduledAt: now.addingTimeInterval(-900), due: now.addingTimeInterval(100),
                   expiresAt: now.addingTimeInterval(7 * 86400), firedCount: 3, cancellable: true, interval: 300),
            Wakeup(id: "w0", kind: .wakeup, prompt: "<<autonomous-loop-dynamic>>", reason: "Wait for the migration",
                   scheduledAt: now.addingTimeInterval(-1500), due: now.addingTimeInterval(-1200), state: .fired,
                   firedAt: now.addingTimeInterval(-1195)),
            Wakeup(id: "c0", kind: .cron, prompt: "Summarize overnight alerts", scheduleText: "Every hour", jobId: "77aa10be",
                   recurring: true, scheduledAt: now.addingTimeInterval(-7200), state: .cancelled),
        ]
    }

    /// An agent with everything the tabs show: two running processes (with output files) and a finished one,
    /// two subagents, edited files, and links with and without markdown titles.
    static func tabs() -> AgentSession {
        let r = record("Fix org anchoring e2e", project: "api-server", ws: "anchoring", iso: .jjWorkspace, ago: 30, cost: 0.48)
        let dir = NSTemporaryDirectory() + "dashy-fixture-tasks"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let server = dir + "/b7k2q.output", logs = dir + "/c9m4x.output", tests = dir + "/d1p8z.output"
        try? """
        listening on :8080
        GET /health 200
        GET /orgs 200
        slow query 1.2s
        WARN cache miss for org 42
        ERROR db: connection reset by peer
        retrying (1/3)…
        reconnected
        GET /orgs/42 200
        POST /anchors 201

        """.write(toFile: server, atomically: true, encoding: .utf8)
        try? "tenant sync ok\nevent batch flushed (120)\ntoken refreshed\nworker idle\n".write(toFile: logs, atomically: true, encoding: .utf8)
        try? "ok  \tinternal/org\t0.412s\nFAIL\tinternal/anchor\t1.9s\n--- FAIL: TestAnchorOrder (0.31s)\n".write(toFile: tests, atomically: true, encoding: .utf8)
        func spawn(_ id: String, _ desc: String, path: String) -> SessionUpdate {
            SessionUpdate(json: ["sessionUpdate": "async_task_spawned", "asyncTaskId": .string(id), "name": .string(desc), "taskType": "shell",
                                 "description": .string(desc), "canStop": true, "outputFilePath": .string(path)])
        }
        func sub(_ id: String, _ title: String, _ desc: String, _ state: String) -> SessionUpdate {
            SessionUpdate(json: ["sessionUpdate": "subagent_update", "sessionId": .string(id), "title": .string(title),
                                 "description": .string(desc), "state": ["state": .string(state)]])
        }
        let md = """
        Fixed in [Fix org anchoring race](https://github.com/acme/api-server/pull/1423); the older \
        https://github.com/acme/api-server/pull/1410 is superseded. Tracked in \
        [Org anchoring flakes in e2e](https://example.atlassian.net/browse/ENG-2231), design in \
        [Org anchoring design](https://example.atlassian.net/wiki/spaces/DP/pages/881/Org+anchoring+design) \
        and https://pkg.go.dev/testing.
        """
        return AgentSession.fixture(record: r, updates: [
            config(model: "sonnet"), usage(82_000, 0.48),
            plan([("Run the e2e suite", "completed"), ("Find the flake", "completed"), ("Fix flaky anchoring test", "in_progress"), ("Re-run", "pending")]),
            tool("e1", "Edit internal/org/anchor.go", kind: .edit,
                 content: [.diff(path: "\(r.cwd)/internal/org/anchor.go", oldText: "a := now()\n", newText: "a := rev()\n")], toolName: "Edit"),
            tool("e2", "Edit e2e/anchoring_test.go", kind: .edit,
                 content: [.diff(path: "\(r.cwd)/e2e/anchoring_test.go", oldText: "sleep(10)\n", newText: "waitRev(1)\n")], toolName: "Edit"),
            text("agent_message_chunk", md),
            // A wakeup divider with a long reason: it must wrap, not widen the thread.
            SessionUpdate(json: ["sessionUpdate": "notice", "severity": "wakeup",
                                 "title": "Woke up 21:09 · Cron demo: reply with one short line saying the deploy is unchanged and that CI is green on all three platforms"]),
            spawn("b7k2q", "make dev-server", path: server), spawn("c9m4x", "tail -f app.log", path: logs), spawn("d1p8z", "go test ./...", path: tests),
            SessionUpdate(json: ["sessionUpdate": "async_task_state_update", "asyncTaskId": "d1p8z", "state": "failed"]),
            sub("a55e8bdd", "Explore", "Find where org anchoring is defined", "running"),
            sub("b66f9cee", "Plan", "Outline a fix for the flaky test", "completed"),
        ], prompts: ["Run the e2e suite and fix what breaks."])
    }

    /// A long chat with six prompts and one error, for the chat rail (`chatrail` scene).
    static func chatRail() -> AgentSession {
        let r = record("Fix token refresh race", project: "api-server", ws: "token-refresh", iso: .jjWorkspace, ago: 30, cost: 1.2)
        let session = AgentSession.fixture(record: r, updates: [config(model: "sonnet"), usage(60_000, 1.2)])
        let asks = ["Find the race in the refresh middleware.", "Add a test that fails without the fix.", "The test is flaky, run it 50 times.",
                    "Also update the changelog.", "Why did CI fail on windows?", "Summarise what changed for the PR."]
        for (i, a) in asks.enumerated() {
            var u = (0..<(2 + i % 3)).map { text("agent_message_chunk", "Step \($0 + 1) of \(a.lowercased())") }
            if i == 2 { u.append(SessionUpdate(json: ["sessionUpdate": "notice", "severity": "error", "title": "Request failed: overloaded"])) }
            session.appendFixtureTurn(prompt: a, updates: u)
        }
        return session
    }

    static func all() -> [AgentSession] {
        [tokenRefresh(), adxPlan(), auditV2(), flakyE2E(), dashySkeleton(), goBump(), saveHook()]
    }

    static func model() -> AppModel {
        let store = AgentStore(persistence: nil)
        store.load(fixtures: all())
        let m = AppModel(store: store)
        // Fixtures never read the real notes.
        let notes = NoteStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("dashy-notes-fixture-\(UUID().uuidString)"))
        m.notes = notes
        store.notes = notes
        store.selectedId = store.agents.first?.id
        return m
    }
}

extension DemoRepo {
    /// A repo whose working copy adds an empty file, deletes one, renames one, changes a mode and a binary file,
    /// for the `review-status` scene (status badges and the notes for diffs without lines).
    static func makeStatus() -> String {
        let dir = "/tmp/dashy-demo-repo-status"
        try? FileManager.default.removeItem(atPath: dir)
        for sub in ["internal/audit", "scripts", "docs"] {
            try? FileManager.default.createDirectory(atPath: dir + "/" + sub, withIntermediateDirectories: true)
        }
        func w(_ p: String, _ s: String) { try? s.write(toFile: dir + "/" + p, atomically: true, encoding: .utf8) }
        func bytes(_ p: String, _ b: [UInt8]) { FileManager.default.createFile(atPath: dir + "/" + p, contents: Data(b)) }
        func jj(_ a: [String]) { _ = try? Shell.runSync("jj", a, cwd: dir) }
        jj(["git", "init"])
        w("internal/audit/v1_consumer.go", "package audit\n\nfunc consume(msg Message) error {\n\treturn nil\n}\n")
        w("internal/audit/legacy.go", "package audit\n\n// Deprecated: use AuditV2.\ntype V1 struct{}\n")
        w("scripts/migrate.sh", "#!/bin/sh\necho migrate\n")
        bytes("docs/flow.png", [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0x0D])
        jj(["describe", "-m", "base: audit v1"])
        jj(["bookmark", "create", "main", "-r", "@"])
        jj(["new", "-m", "Tidy up the audit package"])
        try? FileManager.default.moveItem(atPath: dir + "/internal/audit/v1_consumer.go", toPath: dir + "/internal/audit/consumer.go")
        try? FileManager.default.removeItem(atPath: dir + "/internal/audit/legacy.go")
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir + "/scripts/migrate.sh")
        w("internal/audit/.keep", "")
        bytes("docs/flow.png", [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 1, 2, 3])
        return dir
    }
}
