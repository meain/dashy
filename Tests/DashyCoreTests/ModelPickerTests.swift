import Testing
@testable import DashyCore

@Suite struct ModelPickerTests {
    let all: [AgentOption] = [
        AgentOption("default", "Default"),
        AgentOption("openai/gpt-5.4", "OpenAI/GPT-5.4"), AgentOption("openai/gpt-5.4-fast", "OpenAI/GPT-5.4 Fast"),
        AgentOption("anthropic/claude-opus-4.5", "Anthropic/Claude Opus 4.5"),
        AgentOption("openrouter/anthropic/claude-opus-4.5", "OpenRouter/Anthropic: Claude Opus 4.5"),
        AgentOption("plain", "Plain"),
    ]

    @Test func shortListsKeepTheMenu() {
        #expect(!ModelPicker.isLong(4) && !ModelPicker.isLong(12) && ModelPicker.isLong(13))
    }

    @Test func vendorComesFromTheNameThenTheId() {
        #expect(ModelPicker.vendor(all[1]) == "OpenAI")
        #expect(ModelPicker.vendor(AgentOption("a/b", "no slash")) == "a")
        #expect(ModelPicker.vendor(all[5]) == "Other")
    }

    @Test func searchMatchesWordsInAnyOrderAcrossNameAndId() {
        #expect(ModelPicker.matches(all[2], query: "gpt 5 fast"))
        #expect(ModelPicker.matches(all[2], query: "fast openai"))
        #expect(ModelPicker.matches(all[3], query: "opus4.5") == false)
        #expect(ModelPicker.matches(all[3], query: "opus 4.5"))
        #expect(!ModelPicker.matches(all[1], query: "opus"))
    }

    @Test func emptyQueryShowsDefaultStarredRecentThenVendors() {
        let s = ModelPicker.sections(all, query: "", starred: ["openai/gpt-5.4-fast"], recent: ["anthropic/claude-opus-4.5", "openai/gpt-5.4-fast"],
                                     current: "anthropic/claude-opus-4.5")
        #expect(s.map(\.id) == ["default", "starred", "recent", "v:Anthropic", "v:OpenAI", "v:OpenRouter", "v:Other"])
        // A starred model isn't repeated under Recent; the vendor groups stay complete for browsing.
        #expect(s.first { $0.id == "recent" }?.rows.map(\.value) == ["anthropic/claude-opus-4.5"])
        #expect(s.first { $0.id == "v:OpenAI" }?.rows.map(\.value) == ["openai/gpt-5.4", "openai/gpt-5.4-fast"])
        #expect(s.first { $0.id == "v:Anthropic" }?.rows.first?.title == "Claude Opus 4.5")
        #expect(s.flatMap(\.rows).first { $0.current }?.value == "anthropic/claude-opus-4.5")
    }

    @Test func aQueryFiltersAndDropsRecents() {
        let s = ModelPicker.sections(all, query: "opus", starred: [], recent: ["openai/gpt-5.4"], current: "")
        #expect(s.map(\.id) == ["v:Anthropic", "v:OpenRouter"])
    }

    @Test func starsAndRecentsAreStoredPerProviderAndCapped() {
        var st = AppSettings()
        st.toggleStar("a/x", for: .opencode)
        #expect(st.starredModels(for: .opencode) == ["a/x"] && st.starredModels(for: .claude).isEmpty)
        st.toggleStar("a/x", for: .opencode)
        #expect(st.starredModels == nil)
        for i in 0..<12 { st.noteRecentModel("m/\(i)", for: .opencode) }
        st.noteRecentModel("m/5", for: .opencode)
        st.noteRecentModel("default", for: .opencode)
        let r = st.recentModels(for: .opencode)
        #expect(r.count == 8 && r.first == "m/5" && Set(r).count == 8)
    }
}
