import Foundation
import Testing
@testable import DashyCore

@Test @MainActor func aFreshInstallShowsTheWelcome() {
    let store = AgentStore(persistence: nil)
    store.settleWelcome()
    #expect(store.settings.showsWelcome)
    #expect(store.settings.welcomeDismissed == nil)
}

@Test @MainActor func anInstallWithHistoryNeverSeesTheWelcome() {
    let store = AgentStore(persistence: nil)
    store.load(fixtures: [], archived: [AgentRecord(title: "old", cwd: "/tmp", projectPath: "/tmp")])
    store.settleWelcome()
    #expect(!store.settings.showsWelcome)
}

@Test @MainActor func dismissingTheWelcomeSticks() {
    let store = AgentStore(persistence: nil)
    store.dismissWelcome()
    #expect(!store.settings.showsWelcome)
    store.settleWelcome()
    #expect(!store.settings.showsWelcome)
}

@Test func settingsWithoutTheFlagDecodeAsNotYetSeen() throws {
    let data = try JSONEncoder().encode(AppSettings())
    var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    json.removeValue(forKey: "welcomeDismissed")
    let back = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(back.showsWelcome)
}
