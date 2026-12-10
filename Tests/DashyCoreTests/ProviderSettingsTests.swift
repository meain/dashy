import Foundation
import Testing
@testable import DashyCore

@Suite struct ProviderSettingsTests {
    @Test func freshSettingsHaveOnlyClaude() {
        let s = AppSettings()
        #expect(s.enabledProviders.map(\.id) == [.claude])
        #expect(s.hasMultipleProviders == false)
        #expect(s.defaultProviderID == .claude)
        #expect(s.quickProviderID == .claude)
        #expect(s.allProviders.map(\.id) == [.claude, .opencode])
    }

    @Test func enablingOpencodeAddsAProvider() {
        var s = AppSettings()
        s.updateConfig(.opencode) { $0.enabled = true; $0.command = "/opt/bin/opencode" }
        #expect(s.hasMultipleProviders)
        #expect(s.provider(.opencode)?.command == "/opt/bin/opencode")
        #expect(s.provider(.opencode)?.arguments == ["acp"])
        s.defaultProvider = "opencode"
        #expect(s.defaultProviderID == .opencode)
        s.updateConfig(.opencode) { $0.enabled = false }
        #expect(s.defaultProviderID == .claude)
    }

    @Test func claudeDefaultsStayInTheOriginalFields() {
        var s = AppSettings()
        s.defaultModel = "sonnet"
        s.defaultMode = "acceptEdits"
        #expect(s.defaults(for: .claude) == ProviderDefaults(model: "sonnet", mode: "acceptEdits", effort: nil))
        s.setDefaults(ProviderDefaults(model: "opus", mode: nil, effort: "high"), for: .claude)
        #expect(s.defaultModel == "opus" && s.defaultEffort == "high")
        s.setDefaults(ProviderDefaults(model: "opencode/big-pickle", mode: "build"), for: .opencode)
        #expect(s.defaults(for: .opencode).model == "opencode/big-pickle")
        #expect(s.defaultModel == "opus")
    }

    @Test func customAgentNeedsItsConfig() {
        var s = AppSettings()
        #expect(s.provider("mine") == nil)
        s.providerConfigs = [ProviderConfig(id: "mine", kind: .custom, name: "Mine", command: "/bin/agent", arguments: ["--acp"], enabled: true)]
        let p = s.provider("mine")
        #expect(p?.name == "Mine" && p?.arguments == ["--acp"] && p?.features == .plain)
        #expect(s.enabledProviders.map(\.id.rawValue) == ["claude", "mine"])
    }

    @Test func oldStateFilesStillLoadAndRecordsDefaultToClaude() throws {
        var old = PersistedState()
        old.version = 1
        old.agents = [AgentRecord(title: "t", cwd: "/x", projectPath: "/x")]
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dashy-prov-\(UUID().uuidString.prefix(8)).json")
        let json = String(decoding: try enc.encode(old), as: UTF8.self)
        #expect(!json.contains("\"provider\""))
        try json.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let state = Persistence(url: url).load()
        #expect(state.version == 1)
        #expect(state.agents.first?.providerID == .claude)
        #expect(PersistedState.currentVersion == 2)
    }

    @Test func providerRoundTripsOnRecords() throws {
        var r = AgentRecord(title: "t", cwd: "/x", projectPath: "/x")
        #expect(r.providerID == .claude)
        r.provider = "opencode"
        let back = try JSONDecoder().decode(AgentRecord.self, from: JSONEncoder().encode(r))
        #expect(back.providerID == .opencode)
        let sch = Schedule(name: "n", prompt: "p", projectPath: "/x", spec: "every 30m", provider: "opencode")
        #expect(sch.providerID == .opencode)
    }
}
