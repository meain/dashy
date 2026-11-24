import Foundation
import Testing
@testable import DashyCore

@Test func shortModelNames() {
    #expect(SessionLog.shortModel("claude-sonnet-5-5") == "sonnet 5.5")
    #expect(SessionLog.shortModel("claude-opus-4-1-20250805") == "opus 4.1")
    #expect(SessionLog.shortModel("gpt-x") == "gpt-x")
}

@Test func subagentModelIgnoresAdvisorInAttachment() {
    let log = """
    {"type":"user","message":{"role":"user","content":"hi"}}
    {"type":"attachment","attachment":{"advisorModel":"claude-opus-5-5"},"model":"claude-opus-5-5"}
    {"type":"assistant","message":{"role":"assistant","model":"claude-haiku-5-5","content":[]}}
    {"type":"assistant","message":{"role":"assistant","model":"claude-opus-5-5","content":[]}}
    """
    #expect(SessionLog.model(inLog: Data(log.utf8)) == "claude-haiku-5-5")
    #expect(SessionLog.model(inLog: Data(#"{"type":"user"}"#.utf8)) == nil)
}
