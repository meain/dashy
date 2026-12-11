import Foundation
import Testing
@testable import DashyCore

struct OpenCodeModesTests {
    @Test func configIsValidJSONWithOneAgentPerLevel() throws {
        let json = try JSONValue.parse(Data(OpenCodeModes.configContent.utf8))
        let agents = try #require(json["agent"]?.objectValue)
        #expect(Set(agents.keys) == Set(OpenCodeModes.levels.map(\.id)))
        for (id, a) in agents {
            #expect(a["mode"]?.stringValue == "primary", "\(id)")
            #expect(a["permission"]?.objectValue?["*"] != nil, "\(id) has a * rule")
        }
        #expect(agents["dashy-manual"]?["permission"]?["edit"] == nil)
        #expect(agents["dashy-accept-edits"]?["permission"]?["edit"]?.stringValue == "allow")
        #expect(agents["dashy-bypass-permissions"]?["permission"]?["*"]?.stringValue == "allow")
        #expect(agents["dashy-readonly"]?["permission"]?["*"]?.stringValue == "deny")
    }

    /// Rule order is rule priority (the last match wins), so the `*` rule has to be written first.
    @Test func wildcardRuleComesFirst() {
        for l in OpenCodeModes.levels { #expect(l.permission.hasPrefix(#"{"*":"#), "\(l.id)") }
        #expect(OpenCodeModes.configContent.contains(#""dashy-manual":{"mode":"primary""#))
    }

    @Test func pickerOrderAndHiddenHelperLevel() {
        let reported = ["build", "dashy-bypass-permissions", "dashy-manual", "dashy-readonly", "dashy-accept-edits", "mine", "plan"].map { AgentOption($0, $0) }
        let out = OpenCodeModes.arrange(reported)
        #expect(out.map(\.value) == ["dashy-manual", "dashy-accept-edits", "plan", "dashy-bypass-permissions", "build", "mine"])
        #expect(out.map(\.name) == ["Manual", "Accept edits", "Plan", "Bypass permissions", "Build", "mine"])
        #expect(OpenCodeModes.arrange([]).map(\.value) == ["dashy-manual", "dashy-accept-edits", "plan", "dashy-bypass-permissions"])
    }

    @Test func ourLevelsAreThereBeforeAnySessionReportedThem() {
        let out = OpenCodeModes.arrange([AgentOption("build", "build"), AgentOption("plan", "plan")])
        #expect(out.map(\.value) == ["dashy-manual", "dashy-accept-edits", "plan", "dashy-bypass-permissions", "build"])
    }

    @Test func phoneMayNotPickAllowAll() throws {
        try RemoteSession.checkMode("dashy-manual", provider: .opencode)
        try RemoteSession.checkMode("plan", provider: .opencode)
        try RemoteSession.checkMode("build", provider: .opencode)
        #expect(throws: ControlError.self) { try RemoteSession.checkMode("dashy-bypass-permissions", provider: .opencode) }
        #expect(throws: ControlError.self) { try RemoteSession.checkMode("dashy-readonly", provider: .opencode) }
        // Claude's rules are unchanged, and another agent's modes are its own.
        #expect(throws: ControlError.self) { try RemoteSession.checkMode("bypassPermissions") }
        try RemoteSession.checkMode("anything", provider: ProviderID("my-agent"))
    }

    @Test func unattendedRunsNeedALevelThatNeverAsks() {
        #expect(OpenCodeModes.scheduleSafe("dashy-bypass-permissions"))
        #expect(OpenCodeModes.scheduleSafe("plan"))
        #expect(!OpenCodeModes.scheduleSafe("dashy-manual"))
        #expect(!OpenCodeModes.scheduleSafe("dashy-accept-edits"))
        #expect(!OpenCodeModes.scheduleSafe("build"))
    }

    @Test func newOpenCodeAgentsStartInAcceptEdits() {
        var s = AppSettings()
        #expect(s.defaults(for: .opencode).mode == "dashy-accept-edits")
        s.setDefaults(ProviderDefaults(model: nil, mode: "plan", effort: nil), for: .opencode)
        #expect(s.defaults(for: .opencode).mode == "plan")
    }

    @Test func anUnknownPermissionKindIsNotAnAllow() throws {
        let json = #"{"optionId":"x","name":"Weird","kind":"allow_forever"}"#
        let o = try JSONDecoder().decode(PermissionOption.self, from: Data(json.utf8))
        #expect(!o.isAllow)
    }
}
