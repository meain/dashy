import Foundation
import Testing
@testable import DashyCore

@Test func shortModelNames() {
    #expect(SessionLog.shortModel("claude-sonnet-5-5") == "sonnet 5.5")
    #expect(SessionLog.shortModel("claude-opus-4-1-20250805") == "opus 4.1")
    #expect(SessionLog.shortModel("gpt-x") == "gpt-x")
}
