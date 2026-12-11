import Foundation
import Testing
@testable import DashyCore

struct PermissionLevelTests {
    @Test func claudeAndOpenCodeSpeakTheSameLevels() {
        #expect(PermissionLevel.allCases.map { $0.modeId(for: .claude) } == ["default", "acceptEdits", "plan", "bypassPermissions", "auto"])
        #expect(PermissionLevel.allCases.map { $0.modeId(for: .opencode) } == ["dashy-manual", "dashy-accept-edits", "plan", "dashy-full-access", nil])
        #expect(PermissionLevel.allCases.allSatisfy { $0.modeId(for: ProviderID("my-agent")) == nil })
        // The pickers show the level names, whichever agent they belong to.
        let claude = AgentOptions.builtInModes.map(\.name)
        #expect(claude == ["Manual", "Accept edits", "Plan", "Full access", "Auto"])
        #expect(AgentOptions(file: nil).list(.mode, for: .opencode).map(\.name) == ["Manual", "Accept edits", "Plan", "Full access"])
    }

    @Test func aLevelSurvivesSwitchingAgent() {
        #expect(PermissionLevel.translate("acceptEdits", from: .claude, to: .opencode, fallback: nil) == "dashy-accept-edits")
        #expect(PermissionLevel.translate("dashy-full-access", from: .opencode, to: .claude, fallback: nil) == "bypassPermissions")
        #expect(PermissionLevel.translate("default", from: .claude, to: .opencode, fallback: nil) == "dashy-manual")
        // Auto has no OpenCode form and Build is OpenCode's own: the fallback applies.
        #expect(PermissionLevel.translate("auto", from: .claude, to: .opencode, fallback: "x") == "x")
        #expect(PermissionLevel.translate("build", from: .opencode, to: .claude, fallback: "y") == "y")
    }

    @Test func cliTakesLevelNamesAndOwnIds() throws {
        #expect(PermissionLevel.resolve("accept-edits", on: .opencode).id == "dashy-accept-edits")
        #expect(PermissionLevel.resolve("accept-edits", on: .claude).id == "acceptEdits")
        #expect(PermissionLevel.resolve("acceptEdits", on: .claude).id == "acceptEdits")
        #expect(PermissionLevel.resolve("manual", on: .claude).id == "default")
        #expect(PermissionLevel.resolve("auto", on: .opencode).id == nil)
        #expect(PermissionLevel.resolve("plan", on: ProviderID("my-agent")).level == nil)  // another agent's modes are its own
    }

    @Test @MainActor func controlCommandsNeverSetFullAccess() throws {
        let o = AgentOptions(file: nil)
        for (v, p) in [("full-access", ProviderID.claude), ("bypassPermissions", .claude), ("dashy-full-access", .opencode), ("full-access", .opencode)] {
            #expect(throws: ControlError.self) { try ControlHandler.option("mode", ["mode": .string(v)], options: o, provider: p) }
        }
        #expect(throws: ControlError.self) { try ControlHandler.option("mode", ["mode": "auto"], options: o, provider: .opencode) }
        #expect(try ControlHandler.option("mode", ["mode": "accept-edits"], options: o, provider: .claude) == "acceptEdits")
        #expect(try ControlHandler.option("mode", ["mode": "manual"], options: o, provider: .claude) == "default")
    }

    @Test func linksAndPhoneStillRefuseFullAccess() throws {
        #expect(throws: LinkError.self) { try LinkRouter.parse(URL(string: "dashy://new?prompt=x&mode=bypassPermissions")!) }
        #expect(throws: ControlError.self) { try RemoteSession.checkMode("bypassPermissions") }
        #expect(throws: ControlError.self) { try RemoteSession.checkMode("dashy-full-access", provider: .opencode) }
    }
}
