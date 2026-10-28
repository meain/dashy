import DashyCore
import Foundation

/// A small jj repo with a stack of commits, for review/history snapshots.
@MainActor
enum DemoRepo {
    static func make() -> String {
        let dir = "/tmp/dashy-demo-repo"
        try? FileManager.default.removeItem(atPath: dir)
        try? FileManager.default.createDirectory(atPath: dir + "/internal/audit", withIntermediateDirectories: true)
        func w(_ p: String, _ s: String) { try? s.write(toFile: dir + "/" + p, atomically: true, encoding: .utf8) }
        func jj(_ a: [String]) { _ = try? Shell.runSync("jj", a, cwd: dir) }
        jj(["git", "init"])
        w("internal/audit/consumer.go", """
        package audit

        func (c *Consumer) handle(ctx context.Context, msg Message) error {
        \tev, err := v1.Decode(msg.Body)
        \tif err != nil {
        \t\treturn err
        \t}
        \treturn c.sink.Write(ctx, ev)
        }
        """)
        jj(["describe", "-m", "base: v1 consumer"])
        jj(["bookmark", "create", "main", "-r", "@"])
        jj(["new", "-m", "Define AuditV2 schema"])
        w("internal/audit/schema.go", "package audit\n\ntype AuditV2 struct {\n\tID     string\n\tTenant string\n\tKind   string\n}\n")
        jj(["new", "-m", "Add v1→v2 translation shim"])
        w("internal/audit/shim.go", "package audit\n\nfunc fromV1(e V1) AuditV2 {\n\treturn AuditV2{ID: e.ID, Tenant: e.Org, Kind: e.Type}\n}\n")
        jj(["new", "-m", "Switch consumers to AuditV2"])
        w("internal/audit/consumer.go", """
        package audit

        func (c *Consumer) handle(ctx context.Context, msg Message) error {
        \tev, err := v2.DecodeStrict(msg.Body, c.schemaVersion)
        \tif err != nil {
        \t\tc.metrics.decodeErrors.Add(ctx, 1)
        \t\treturn fmt.Errorf("decode audit v2: %w", err)
        \t}
        \treturn c.sink.Write(ctx, ev)
        }
        """)
        jj(["new"])
        w("internal/audit/v2_test.go", "package audit\n\nfunc TestDecodeStrict(t *testing.T) {}\n")
        return dir
    }

    /// A second, smaller repo for multi-repo review snapshots.
    static func makeSecond() -> String {
        let dir = "/tmp/dashy-demo-repo-2"
        try? FileManager.default.removeItem(atPath: dir)
        try? FileManager.default.createDirectory(atPath: dir + "/authn", withIntermediateDirectories: true)
        func w(_ p: String, _ s: String) { try? s.write(toFile: dir + "/" + p, atomically: true, encoding: .utf8) }
        func jj(_ a: [String]) { _ = try? Shell.runSync("jj", a, cwd: dir) }
        jj(["git", "init"])
        w("authn/token.go", "package authn\n\nfunc Issue(sub string) Token {\n\tttl := 60\n\treturn Token{Sub: sub, TTL: ttl}\n}\n")
        jj(["describe", "-m", "base: tokens"])
        jj(["bookmark", "create", "main", "-r", "@"])
        jj(["new", "-m", "Make token TTL configurable"])
        w("authn/token.go", "package authn\n\nfunc Issue(cfg Config, sub string) Token {\n\treturn Token{Sub: sub, TTL: cfg.TokenTTL}\n}\n")
        w("authn/config.go", "package authn\n\ntype Config struct {\n\tTokenTTL int // seconds\n}\n")
        jj(["new", "-m", "Test token TTL"])
        w("authn/token_test.go", "package authn\n\nfunc TestIssueUsesTTL(t *testing.T) {}\n")
        return dir
    }

    static func seedComments(_ store: AgentStore, agent: AgentSession, repo: String) {
        let log = (try? Shell.runSync("jj", ["log", "--no-graph", "-r", "description(\"Switch consumers\")", "-T", "change_id.short(12) ++ \" \" ++ commit_id"], cwd: repo))?
            .trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").map(String.init) ?? []
        var sent = ReviewComment(agentId: agent.id, anchor: CommentAnchor(path: "internal/audit/consumer.go", startLine: 6, endLine: 6,
                                                                          change: log.first, commitId: log.last,
                                                                          changeSubject: "Switch consumers to AuditV2",
                                                                          quoted: ["\t\treturn fmt.Errorf(\"decode audit v2: %w\", err)"]),
                                 body: "Wrap the error and count decode failures.")
        sent.state = .sent
        sent.hint = .linesChanged
        store.addComment(sent)
        var resolved = ReviewComment(agentId: agent.id, anchor: CommentAnchor(path: "internal/audit/v2_test.go", startLine: 3, endLine: 3,
                                                                              quoted: ["func TestDecodeStrict(t *testing.T) {}"]),
                                     body: "Add a table test for unknown schema versions")
        resolved.state = .resolved
        store.addComment(resolved)
        store.addComment(ReviewComment(agentId: agent.id, anchor: CommentAnchor(path: "internal/audit/v2_test.go", startLine: 1, endLine: 1,
                                                                                quoted: ["package audit"]),
                                       body: "Use package audit_test so this only exercises the public API."))
    }
}
