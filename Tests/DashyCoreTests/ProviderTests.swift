import Foundation
import Testing
@testable import DashyCore

@Suite struct ProviderTests {
    @Test func nilStoredIdMeansClaude() {
        #expect(ProviderID.resolve(nil) == .claude)
        #expect(ProviderID.resolve("") == .claude)
        #expect(ProviderID.resolve("opencode") == .opencode)
        #expect(ProviderID.claude.stored == nil)
        #expect(ProviderID.opencode.stored == "opencode")
    }

    @Test func idEncodesAsAPlainString() throws {
        let data = try JSONEncoder().encode(["p": ProviderID.opencode])
        #expect(String(decoding: data, as: UTF8.self) == #"{"p":"opencode"}"#)
        let back = try JSONDecoder().decode([String: ProviderID].self, from: data)
        #expect(back["p"] == .opencode)
    }

    @Test func builtInsDifferWhereTheyShould() {
        #expect(Provider.claude.features == .claude)
        #expect(Provider.claude.arguments.isEmpty)
        #expect(Provider.opencode.arguments == ["acp"])
        #expect(Provider.opencode.name == "opencode")
        #expect(Provider.opencode.features.subagentFallback == false)
        #expect(Provider.opencode.features.sessionEnv == false)
        #expect(Provider(id: "mine", kind: .custom, command: "/bin/agent").features == .plain)
    }
}
