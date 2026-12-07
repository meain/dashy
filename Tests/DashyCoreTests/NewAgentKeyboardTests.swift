import Foundation
import Testing
@testable import DashyCore

private func makeRepos(_ names: [String]) throws -> String {
    let root = NSTemporaryDirectory() + "dashy-projects-\(UUID().uuidString)"
    for n in names {
        try FileManager.default.createDirectory(atPath: "\(root)/\(n)/.git", withIntermediateDirectories: true)
    }
    return root
}

@Test func scanFindsRepositoriesTwoLevelsDown() throws {
    let root = try makeRepos(["src/dashy", "work/pipeline", "work/api-server"])
    try FileManager.default.createDirectory(atPath: root + "/notes/plain", withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: root) }
    let found = ProjectIndex.scan(root: root).map { ($0 as NSString).lastPathComponent }
    #expect(Set(found) == ["dashy", "pipeline", "api-server"])
}

@Test func emptyQueryKeepsRecentsFirstThenTheRest() {
    let rows = ProjectIndex.rank(query: "", recents: ["/a/dashy", "/a/pipeline"], scanned: ["/a/pipeline", "/a/notes"])
    #expect(rows.map(\.path) == ["/a/dashy", "/a/pipeline", "/a/notes"])
    #expect(rows.map(\.isRecent) == [true, true, false])
}

@Test func queryRanksPrefixThenSubstringThenFuzzy() {
    let all = ["/d/old-dashy", "/d/dashboard-infra", "/d/dashy", "/d/dotfiles-sync", "/d/other"]
    let rows = ProjectIndex.rank(query: "das", recents: ["/d/dashy"], scanned: all)
    #expect(rows.map(\.name) == ["dashy", "dashboard-infra", "old-dashy"])
    // Subsequence d-s-y matches these three; ties keep list order.
    #expect(ProjectIndex.rank(query: "dsy", recents: [], scanned: all).map(\.name) == ["old-dashy", "dashy", "dotfiles-sync"])
    // Path words match when the name doesn't.
    #expect(ProjectIndex.rank(query: "work", recents: [], scanned: ["/d/work/pipeline", "/d/src/dashy"]).map(\.name) == ["pipeline"])
}

@Test func aTypedFolderPathIsOffered() throws {
    let root = try makeRepos(["x/y"])
    defer { try? FileManager.default.removeItem(atPath: root) }
    let rows = ProjectIndex.rank(query: root + "/x", recents: [], scanned: [])
    #expect(rows.first?.path == root + "/x")
}

@Test func typedScheduleIsTidiedAndParsed() {
    #expect(ScheduleDraft.normalize(typed: "  Weekdays   9 ") == "weekdays 09:00")
    #expect(ScheduleDraft.normalize(typed: "daily 6pm") == "daily 18:00")
    #expect(ScheduleDraft.normalize(typed: "daily 6:30 pm") == "daily 18:30")
    #expect(ScheduleDraft.normalize(typed: "daily 12am") == "daily 00:00")
    #expect(ScheduleDraft.normalize(typed: "every 30m") == "every 30m")
    #expect(ScheduleDraft.normalize(typed: "daily 25") == "daily 25")

    var d = ScheduleDraft()
    d.catchUp = true
    d.apply(typed: "weekdays 9")
    #expect(d.repeatKind == .weekdays && d.time == "09:00" && d.spec == "weekdays 09:00" && d.problem == nil)
    #expect(d.catchUp)
    d.apply(typed: "every 30m")
    #expect(d.repeatKind == .custom && d.spec == "every 30m" && d.problem == nil)
    d.apply(typed: "hourly")
    #expect(d.repeatKind == .hourly)
    d.apply(typed: "0 9 * * 1-5")
    #expect(d.repeatKind == .custom && d.problem == nil && d.nextRun() != nil)
    d.apply(typed: "whenever")
    #expect(d.problem != nil)
}

@Test func chipsFillTheTypedField() {
    #expect(ScheduleDraft.defaultSpec(.weekdays) == "weekdays 09:00")
    #expect(ScheduleDraft.defaultSpec(.daily, time: "18:30") == "daily 18:30")
    for k in ScheduleDraft.Repeat.allCases where k != .once {
        var d = ScheduleDraft()
        d.apply(typed: ScheduleDraft.defaultSpec(k))
        #expect(d.problem == nil, "\(k)")
        #expect(d.repeatKind == k, "\(k)")
    }
}
