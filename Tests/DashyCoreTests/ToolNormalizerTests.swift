import Foundation
import Testing
@testable import DashyCore

/// Updates as `opencode acp` 1.18.21 sent them (captured with a throwaway client; see the opencode spike notes).
@Suite struct ToolNormalizerTests {
    private func fields(_ json: String) -> ToolCallFields {
        let v = try! JSONValue.parse(Data(json.utf8))
        return ToolCallFields(json: v)!
    }

    private func run(_ updates: [String], _ n: ToolNormalizer = .opencode) -> ToolCallState {
        var t = ToolCallState(id: "c1")
        for u in updates { t.merge(fields(u), normalizer: n) }
        return t
    }

    @Test func aNewFileIsWrittenWithADiffAndAName() {
        let t = run([
            #"{"toolCallId":"c1","title":"write","kind":"edit","status":"pending","locations":[],"rawInput":{}}"#,
            #"{"toolCallId":"c1","status":"in_progress","kind":"edit","title":"write","locations":[{"path":"/p/hello.txt"}],"rawInput":{"filePath":"/p/hello.txt","content":"hi"}}"#,
            #"{"toolCallId":"c1","status":"completed","title":"p/hello.txt","content":[{"type":"content","content":{"type":"text","text":"Wrote file successfully."}}],"rawOutput":{"output":"Wrote file successfully.","metadata":{"exists":false}}}"#,
        ])
        #expect(t.toolName == "Write")
        #expect(t.diffs.count == 1 && t.diffs[0].path == "/p/hello.txt" && t.diffs[0].oldText == nil && t.diffs[0].newText == "hi")
        #expect(t.paths == ["/p/hello.txt"])
    }

    @Test func anOverwriteGetsNoMadeUpDiff() {
        let t = run([
            #"{"toolCallId":"c1","title":"write","kind":"edit","status":"pending"}"#,
            #"{"toolCallId":"c1","status":"completed","kind":"edit","locations":[{"path":"/p/a"}],"rawInput":{"filePath":"/p/a","content":"x"},"content":[{"type":"content","content":{"type":"text","text":"ok"}}],"rawOutput":{"metadata":{"exists":true}}}"#,
        ])
        #expect(t.toolName == "Write" && t.diffs.isEmpty)
    }

    @Test func aReadKeepsItsPathAndGetsReadName() {
        let t = run([
            #"{"toolCallId":"c1","title":"read","kind":"read","status":"pending","locations":[],"rawInput":{}}"#,
            #"{"toolCallId":"c1","status":"in_progress","kind":"read","title":"read","rawInput":{"filePath":"/p/hello.txt"}}"#,
            #"{"toolCallId":"c1","status":"completed","title":"p/hello.txt","content":[{"type":"content","content":{"type":"text","text":"hi"}}]}"#,
        ])
        #expect(t.toolName == "Read")
        #expect(t.locations.map(\.path) == ["/p/hello.txt"])
    }

    @Test func anEditKeepsItsOwnDiff() {
        let t = run([
            #"{"toolCallId":"c1","title":"edit","kind":"edit","status":"pending"}"#,
            #"{"toolCallId":"c1","status":"completed","title":"p/a","rawInput":{"filePath":"/p/a","oldString":"hi","newString":"hello world"},"content":[{"type":"content","content":{"type":"text","text":"Edit applied successfully."}},{"type":"diff","path":"/p/a","oldText":"hi","newText":"hello world"}],"rawOutput":{"metadata":{"exists":true}}}"#,
        ])
        #expect(t.toolName == "Edit" && t.diffs.count == 1 && t.diffs[0].oldText == "hi")
    }

    @Test func aCommandGetsItsOutputAndExitCode() {
        let t = run([
            #"{"toolCallId":"c1","title":"bash","kind":"execute","status":"pending","locations":[{"path":"/p"}],"rawInput":{"cwd":"/p"}}"#,
            #"{"toolCallId":"c1","status":"in_progress","kind":"execute","title":"echo out; echo err 1>&2; exit 3","rawInput":{"command":"echo out; echo err 1>&2; exit 3","cwd":"/p"},"content":[{"type":"content","content":{"type":"text","text":"out\n"}}]}"#,
            #"{"toolCallId":"c1","status":"completed","title":"echo out; echo err 1>&2; exit 3","content":[{"type":"content","content":{"type":"text","text":"out\nerr\n"}}],"rawOutput":{"output":"out\nerr\n","metadata":{"exit":3}}}"#,
        ])
        #expect(t.toolName == "Bash" && t.command == "echo out; echo err 1>&2; exit 3")
        #expect(t.terminalOutput == "out\nerr\n" && t.exitCode == 3)
    }

    @Test func aSearchIsNamedFromItsTitleOrItsKind() {
        #expect(run([#"{"toolCallId":"c1","title":"grep","kind":"search","status":"pending"}"#]).toolName == "Grep")
        // A replayed session starts at the path title, with no bare tool name: the kind stands in.
        #expect(run([#"{"toolCallId":"c1","title":"p/hello.txt","kind":"read","status":"completed"}"#]).toolName == "Read")
        #expect(run([#"{"toolCallId":"c1","title":"echo hi","kind":"execute","status":"completed"}"#]).toolName == "Bash")
    }

    @Test func dashyToolsGetClaudeStyleNamesSoTheirCardsAppear() {
        let t = run([#"{"toolCallId":"c1","title":"dashy_widget_show","kind":"other","status":"pending"}"#])
        #expect(t.toolName == "mcp__dashy__widget_show")
        #expect(run([#"{"toolCallId":"c1","title":"dashy_send_agent_message","kind":"other","status":"pending"}"#]).toolName?.hasSuffix("send_agent_message") == true)
    }

    @Test func claudeCallsAreLeftAlone() {
        let t = run([#"{"toolCallId":"c1","title":"read","kind":"read","status":"pending"}"#], .claude)
        #expect(t.toolName == nil)
        let c = run([#"{"toolCallId":"c1","title":"Run","kind":"execute","status":"completed","content":[{"type":"content","content":{"type":"text","text":"x"}}],"_meta":{"claudeCode":{"toolName":"Bash"}}}"#], .claude)
        #expect(c.toolName == "Bash" && c.terminalOutput == nil)
    }

    @Test func anotherAgentGetsOnlyWhatKindAndOutputTell() {
        let t = run([#"{"toolCallId":"c1","title":"write","kind":"edit","status":"completed","rawInput":{"filePath":"/p/x","content":"a"},"rawOutput":{"metadata":{"exists":false}}}"#], .generic)
        #expect(t.toolName == "Edit" && t.diffs.isEmpty && t.locations.map(\.path) == ["/p/x"])
    }
}
