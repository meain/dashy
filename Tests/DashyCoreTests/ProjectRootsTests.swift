import Foundation
import Testing
@testable import DashyCore

@Test func scanCoversEveryRootAndSkipsMissingOnes() throws {
    let base = NSTemporaryDirectory() + "dashy-roots-\(UUID().uuidString)"
    defer { try? FileManager.default.removeItem(atPath: base) }
    let fm = FileManager.default
    try fm.createDirectory(atPath: base + "/dev/src/dashy/.git", withIntermediateDirectories: true)
    try fm.createDirectory(atPath: base + "/worksapces/src/dashy-review/.jj", withIntermediateDirectories: true)
    try fm.createDirectory(atPath: base + "/worksapces/src/deeper/still/repo/.git", withIntermediateDirectories: true) // depth 4: not found
    let found = ProjectIndex.scan(roots: [base + "/dev", base + "/nope", base + "/worksapces", base + "/dev"])
    #expect(found == [base + "/dev/src/dashy", base + "/worksapces/src/dashy-review"])
}

@Test func projectRootSettingExpandsTildesAndDefaultsToDev() {
    var s = AppSettings()
    #expect(s.projectRootPaths == [ProjectIndex.defaultRoot])
    s.projectRoots = ["~/dev", " ~/worksapces/ ", "", "/opt/repos", "~/dev/"]
    #expect(s.projectRootPaths == [NSHomeDirectory() + "/dev", NSHomeDirectory() + "/worksapces", "/opt/repos"])
    s.projectRoots = []
    #expect(s.projectRootPaths.isEmpty)
}

@Test func oldSettingsDecodeWithoutTheNewFields() throws {
    let s = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"notifications":true}"#.utf8))
    #expect(s.projectRoots == nil && s.remoteIrohOnly == nil && !s.remoteLoopbackOnly)
}

@MainActor @Test func phoneProjectListFollowsTheRootsSetting() throws {
    let base = NSTemporaryDirectory() + "dashy-roots-\(UUID().uuidString)"
    defer { try? FileManager.default.removeItem(atPath: base) }
    try FileManager.default.createDirectory(atPath: base + "/a/one/.git", withIntermediateDirectories: true)
    try FileManager.default.createDirectory(atPath: base + "/b/two/.git", withIntermediateDirectories: true)
    let store = AgentStore(persistence: nil)
    store.settings.projectRoots = [base + "/a"]
    let host = RemoteHost(store: store, devices: RemoteDevices(url: nil))
    #expect(host.projectPaths() == [base + "/a/one"])
    // Changing the setting takes effect at once, not after the minute's cache.
    store.settings.projectRoots = [base + "/b"]
    #expect(host.projectPaths() == [base + "/b/two"])
}
