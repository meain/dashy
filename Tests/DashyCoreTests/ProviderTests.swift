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

@Suite struct ProviderLaunchTests {
    private func script() throws -> String {
        let p = FileManager.default.temporaryDirectory.appendingPathComponent("fake-agent-\(UUID().uuidString.prefix(8))").path
        try "#!/bin/sh\nexit 0\n".write(toFile: p, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: p)
        return p
    }

    @Test func opencodeLaunchesWithAcpAndKeepsTheEnvironment() throws {
        let exe = try script()
        defer { try? FileManager.default.removeItem(atPath: exe) }
        let p = Provider(id: .opencode, kind: .opencode, command: exe)
        let c = try AdapterConfig.discover(provider: p, cwd: "/tmp", logName: "t")
        #expect(c.adapterPath == exe && c.arguments == ["acp"] && c.claudeEnv == false && c.claudePath == nil)
        #expect(c.providerName == "opencode")
    }

    @Test func customAgentUsesItsCommandAndArguments() throws {
        let exe = try script()
        defer { try? FileManager.default.removeItem(atPath: exe) }
        let p = Provider(id: "mine", kind: .custom, name: "Mine", command: exe, arguments: ["--acp"], environment: ["A": "1"])
        let c = try AdapterConfig.discover(provider: p, cwd: "/tmp", logName: "t")
        #expect(c.arguments == ["--acp"] && c.extraEnv == ["A": "1"] && c.providerName == "Mine")
    }

    @Test func aMissingCustomCommandSaysWhichAgent() {
        let p = Provider(id: "mine", kind: .custom, name: "Mine", command: "/nonexistent/agent-xyz")
        #expect(throws: ACPError.self) { _ = try AdapterConfig.discover(provider: p, cwd: "/tmp", logName: "t") }
    }

    @Test func claudeEnvironmentDropsTheKeyOthersKeepIt() {
        setenv("ANTHROPIC_API_KEY", "k", 1)
        defer { unsetenv("ANTHROPIC_API_KEY") }
        #expect(ShellEnvironment.shared.base["ANTHROPIC_API_KEY"] == nil)
        #expect(ShellEnvironment.shared.plainBase["ANTHROPIC_API_KEY"] == "k")
    }
}
