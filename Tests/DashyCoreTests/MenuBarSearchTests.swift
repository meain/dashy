import Foundation
import Testing
@testable import DashyCore

@MainActor
@Test func matchesTitleProjectAndPath() {
    let s = AgentSession.fixture(record: AgentRecord(title: "Fix token refresh", cwd: "/tmp/acme/api-fix", projectPath: "/tmp/acme/api"), updates: [], prompts: [])
    #expect(s.matches(query: ""))
    #expect(s.matches(query: "  "))
    #expect(s.matches(query: "TOKEN"))
    #expect(s.matches(query: "api"))
    #expect(s.matches(query: "api-fix"))
    #expect(!s.matches(query: "billing"))
}

@MainActor
@Test func placeholderTellsWhatSendingDoes() {
    let s = AgentSession.fixture(record: rec(), updates: [], prompts: [])
    #expect(s.messagePlaceholder.hasPrefix("Message"))
}
