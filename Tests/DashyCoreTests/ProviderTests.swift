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

@MainActor
@Suite struct ProviderGatingTests {
    @Test func capsComeFromInitializeAndDefaultToAll() throws {
        let r = try JSONDecoder().decode(InitializeResponse.self, from: Data(#"{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"promptCapabilities":{"image":true},"sessionCapabilities":{"close":{},"fork":{},"list":{},"resume":{}}}}"#.utf8))
        #expect(ProviderCaps(r) == .all)
        let none = try JSONDecoder().decode(InitializeResponse.self, from: Data(#"{"protocolVersion":1,"agentCapabilities":{}}"#.utf8))
        #expect(ProviderCaps(none) == ProviderCaps(load: false, resume: false, list: false, fork: false, close: false, image: false))
        #expect(ProviderCaps.known(for: "never-seen") == .all)
    }

    private func ready(_ provider: ProviderID?, caps: ProviderCaps? = nil) -> AgentSession {
        var rec = AgentRecord(title: "t", cwd: "/tmp", projectPath: "/tmp")
        rec.provider = provider?.stored
        rec.sessionId = "s1"
        let s = AgentSession.fixture(record: rec, updates: [])
        ProviderCaps.remember(caps ?? .all, for: provider ?? .claude)
        return s
    }

    @Test func claudeKeepsEveryFeature() {
        let s = ready(nil)
        #expect(s.features == .claude && s.canRewindNow && s.canCompactNow)
    }

    @Test func aProviderWithoutForkCannotRewindOrSideChat() {
        defer { ProviderCaps.remember(.all, for: .opencode) }
        let s = ready(.opencode, caps: ProviderCaps(load: true, resume: true, list: true, fork: false, close: true, image: true))
        #expect(s.canRewindNow == false && s.canSideChat == false && s.canBranchAtEnd == false)
    }

    @Test func forkingWithoutACutBranchesOnlyAtTheEnd() {
        defer { ProviderCaps.remember(.all, for: .opencode) }
        let s = ready(.opencode)
        #expect(s.canForkSessions && s.canSideChat && s.canRewindNow)
        #expect(s.canCompactNow == false)
        #expect(s.canRewind(at: "any") == false && s.summarizableEntryIds().isEmpty)
    }
}

@Suite struct QuickStartProviderTests {
    @Test func claudeRoutingPromptKeepsItsRubric() {
        let p = QuickStart.instructions(for: .claude)
        #expect(p.contains("opus for search-heavy"))
        #expect(p == QuickStart.instructions)
    }

    @Test func aProviderWithNoReportedListsGetsNoClaudeRubric() {
        // A provider id nothing has reported for: only "default" is on offer (not used by any real session).
        let p = QuickStart.instructions(for: "quick-test-none")
        #expect(!p.contains("opus"))
        #expect(p.contains("effort: always default."))
        #expect(p.contains("\"model\": \"default\""))
    }

    @Test func aPlanIsCheckedAgainstTheNewAgentsProvider() throws {
        let c = [QuickStart.Candidate(path: "/tmp", slugs: [], hasJJ: false, hasGit: false)]
        let json = #"{"project": "/tmp", "model": "opus"}"#
        #expect(try QuickStart.parse(json, candidates: c, linked: c).model == "opus")
        #expect(try QuickStart.parse(json, candidates: c, linked: c, provider: "quick-test-none").model == nil)
    }

    @Test func otherProvidersGetThePromptInTheFirstMessage() {
        let p = QuickStart.prepare(text: "what is 2+2", recents: ["/tmp"], scanned: [], provider: .opencode)
        let plain = QuickStart.plainInput(p)
        #expect(plain.hasPrefix(p.system))
        #expect(plain.contains("read-only"))
        #expect(plain.contains("what is 2+2"))
        #expect(p.agentProvider == .opencode)
    }
}

@MainActor @Suite struct ExplicitProviderTests {
    /// Naming Claude when another agent is the default must give a Claude agent, not the default one.
    @Test func namingClaudeBeatsAnotherDefault() async {
        let store = AgentStore(persistence: nil)
        store.settings.providerConfigs = [ProviderConfig(id: .opencode, kind: .opencode, enabled: true)]
        store.settings.defaultProvider = "opencode"
        let dir = NSTemporaryDirectory()
        let claude = await store.create(NewAgentRequest(prompt: "x", projectPath: dir, planOnly: true, provider: ProviderID.claude.rawValue))
        let other = await store.create(NewAgentRequest(prompt: "y", projectPath: dir, planOnly: true))
        #expect(claude?.record.providerID == .claude)
        #expect(other?.record.providerID == .opencode)
    }
}

@MainActor @Suite struct PhoneProviderTests {
    @Test func cardNamesTheAgentOnlyWhenThereIsMoreThanOneOrItIsNotClaude() {
        let store = AgentStore(persistence: nil)
        let h = ControlHandler(store: store)
        var r = AgentRecord(title: "t", cwd: "/x", projectPath: "/x")
        let s = AgentSession.fixture(record: r, updates: [], prompts: [], working: false)
        #expect(RemoteJSON.card(s, handler: h)["providerName"] == nil)
        store.settings.providerConfigs = [ProviderConfig(id: .opencode, kind: .opencode, enabled: true)]
        #expect(RemoteJSON.card(s, handler: h)["providerName"]?.stringValue == "Claude Code")
        r.provider = "opencode"
        let o = AgentSession.fixture(record: r, updates: [], prompts: [], working: false)
        #expect(RemoteJSON.card(o, handler: h)["providerName"]?.stringValue == "opencode")
        store.settings.providerConfigs = []
        #expect(RemoteJSON.card(o, handler: h)["providerName"]?.stringValue == "opencode")
    }
}
