import Foundation
import Testing
@testable import DashyCore

@Suite struct ChatExportTests {
    let meta = ChatExport.Meta(title: "Fix flaky test", cwd: "/Users/x/proj", model: "sonnet", cost: 1.42)
    var blocks: [ChatExport.Block] {
        [.user("Why does `TestNextFire` fail?", Date()),
         .thought("Check for Date()"),
         .tool(.init(label: "run", title: "swift test", command: "swift test", failed: true, exitCode: 1, output: "a\nb\n```\nc")),
         .subagent(name: "Explore", task: "find Date()", state: "completed", blocks: [
             .tool(.init(label: "grep", title: "Date()", output: "5 matches")), .agent("Only nextFire.", Date())]),
         .tool(.init(label: "edit", title: "Schedule.swift", diffs: [.init(path: "S.swift", lines: ["-old", "+new"], added: 1, removed: 1)])),
         .agent("Fixed.", Date())]
    }

    @Test func everythingIsShownByDefault() {
        let o = ChatExport.Options()
        #expect(o.tools && o.subagents && o.thinking && o.diffs && !o.redact && !o.truncateOutput)
        let h = ChatExport.render(blocks, meta: meta, options: o)
        #expect(h.contains("id=\"f-tools\" checked"))
        #expect(h.contains("Check for Date()"))
        #expect(h.contains("class=\"sub\""))
        #expect(h.contains("3 tool calls"))
    }

    @Test func markdownHasToolsSubagentAndDiff() {
        var o = ChatExport.Options(); o.format = .markdown
        let m = ChatExport.render(blocks, meta: meta, options: o)
        #expect(m.contains("**subagent: Explore**"))
        #expect(m.contains("> **grep**"))
        #expect(m.contains("```diff\n-old\n+new"))
        // The output holds a ``` run, so its fence must be longer.
        #expect(m.contains("````\na\nb"))
    }

    @Test func switchesDropToolsThinkingAndSubagents() {
        var o = ChatExport.Options(); o.format = .markdown
        o.tools = false; o.thinking = false; o.subagents = false
        let m = ChatExport.render(blocks, meta: meta, options: o)
        #expect(!m.contains("swift test") && !m.contains("thinking") && !m.contains("Explore") && !m.contains("diff"))
        #expect(m.contains("## You") && m.contains("Fixed."))
    }

    @Test func truncatesLongOutput() {
        var o = ChatExport.Options(); o.format = .markdown; o.truncateOutput = true
        let long = (1...100).map(String.init).joined(separator: "\n")
        let m = ChatExport.render([.tool(.init(label: "run", title: "x", output: long))], meta: meta, options: o)
        #expect(m.contains("… 60 more lines"))
    }

    @Test func htmlEscapesAndRedacts() {
        var o = ChatExport.Options(); o.redact = true
        let b: [ChatExport.Block] = [.tool(.init(label: "run", title: "x", command: "API_TOKEN=abc123 ls <dir> /Users/x/proj"))]
        let h = ChatExport.redact(ChatExport.render(b, meta: meta, options: o), home: "/Users/x")
        #expect(h.contains("API_TOKEN=•••") && h.contains("&lt;dir&gt;") && h.contains("~/proj") && !h.contains("abc123"))
    }
}
