import Foundation
import Testing
@testable import DashyCore

private func record(session: String = "s1") -> AgentRecord {
    var r = AgentRecord(title: "Fix importer", cwd: "/tmp", projectPath: "/tmp")
    r.sessionId = session
    return r
}

@Test func theFirstBranchKeepsTheOldSessionAsTheOriginal() {
    var r = record()
    let child = r.recordBranch(from: "s1", to: "s2", kind: .rewind, leavingTurns: 4)
    r.sessionId = "s2"
    #expect(r.versions?.count == 2)
    #expect(r.versions?.first?.kind == .original && r.versions?.first?.turns == 4)
    #expect(r.currentVersion?.id == child.id && child.parentId == r.versions?.first?.id)
    #expect(child.label == "Rewound" && child.labelSource == .placeholder)
}

@Test func aRewindPutsTheNewSessionFirstAndKeepsWhatWasCutAsItsFork() {
    var r = record()
    let fresh = r.recordReplacement(from: "s1", to: "s2", kind: .rewind, leavingTurns: 4)
    r.sessionId = "s2"
    let old = r.versions!.first { $0.sessionId == "s1" }!
    #expect(r.versions?.count == 2)
    #expect(fresh.parentId == nil && fresh.kind == .original && r.currentVersion?.id == fresh.id)
    #expect(r.displayLabel(fresh) == "Fix importer")
    #expect(old.parentId == fresh.id && old.kind == .fork && old.label == "Before rewind" && old.labelSource == .fixed && old.turns == 4)
    #expect(r.versionOutline().map(\.version.sessionId) == ["s2", "s1"])
    #expect(r.versionOutline().map(\.depth) == [0, 1])
}

@Test func aSecondRewindStaysAtTheTopAndKeepsEarlierForksUnderIt() {
    var r = record()
    r.recordReplacement(from: "s1", to: "s2", kind: .rewind, leavingTurns: 4)
    r.sessionId = "s2"
    r.recordReplacement(from: "s2", to: "s3", kind: .edit, leavingTurns: 2)
    r.sessionId = "s3"
    let rows = r.versionOutline()
    #expect(rows.map(\.version.sessionId) == ["s3", "s2", "s1"])
    #expect(rows.map(\.depth) == [0, 1, 2])
    #expect(rows[1].version.label == "Before rewind")
}

@Test func aBranchOfABranchNestsAndTheOutlineIsDepthFirst() {
    var r = record()
    let t0 = Date(timeIntervalSince1970: 1000)
    r.recordBranch(from: "s1", to: "s2", kind: .rewind, leavingTurns: 3, now: t0)
    r.sessionId = "s2"
    r.recordBranch(from: "s2", to: "s3", kind: .edit, leavingTurns: 5, now: t0 + 10)
    r.sessionId = "s3"
    // A sibling of s2, made later from the original.
    var other = AgentVersion(sessionId: "s4", parentId: r.versions![0].id, label: "Streaming", labelSource: .model, kind: .fork,
                             createdAt: t0 + 20)
    other.turns = 2
    r.versions!.append(other)
    let rows = r.versionOutline()
    #expect(rows.map(\.version.sessionId) == ["s1", "s2", "s3", "s4"])
    #expect(rows.map(\.depth) == [0, 1, 2, 1])
    #expect(rows.first { $0.isCurrent }?.version.sessionId == "s3")
}

@Test func hidingAVersionLiftsItsChildren() {
    var r = record()
    r.recordBranch(from: "s1", to: "s2", kind: .rewind, leavingTurns: 3)
    r.sessionId = "s2"
    r.recordBranch(from: "s2", to: "s3", kind: .rewind, leavingTurns: 5)
    r.sessionId = "s3"
    let middle = r.versions!.first { $0.sessionId == "s2" }!.id
    r.updateVersion(middle) { $0.archived = true }
    let rows = r.versionOutline()
    #expect(rows.map(\.version.sessionId) == ["s1", "s3"])
    #expect(rows.map(\.depth) == [0, 1])
    #expect(r.shownVersions.count == 2)
}

@Test func theFirstVersionIsNamedAfterTheCardUnlessRenamed() {
    var r = record()
    r.recordBranch(from: "s1", to: "s2", kind: .rewind, leavingTurns: 1)
    let root = r.versions![0]
    #expect(r.displayLabel(root) == "Fix importer")
    r.title = "Importer rewrite"
    #expect(r.displayLabel(root) == "Importer rewrite")
    r.updateVersion(root.id) { $0.label = "The first try"; $0.labelSource = .user }
    #expect(r.displayLabel(r.versions![0]) == "The first try")
}

@Test func aSessionMissingFromTheListBecomesAVersion() {
    var r = record()
    #expect(r.ensureCurrentVersion()?.kind == .original)
    r.sessionId = "restarted"
    #expect(r.currentVersion == nil)
    r.ensureCurrentVersion()
    #expect(r.versions?.count == 2 && r.currentVersion?.sessionId == "restarted")
    // Calling it again adds nothing.
    r.ensureCurrentVersion()
    #expect(r.versions?.count == 2)
}

@Test func compactionUndoVersionKeepsItsName() {
    var r = record()
    let v = r.recordBranch(from: "s1", to: "s2", kind: .compaction, leavingTurns: 9)
    #expect(v.label == "Before compaction" && v.labelSource == .fixed)
}

@Test func labelsFromMessages() {
    #expect(VersionLabel.fromMessage("Use a streaming reader instead") == "Use a streaming reader instead")
    #expect(VersionLabel.fromMessage("\n\n## Try this\nsecond line") == "Try this")
    #expect(VersionLabel.fromMessage("   spaced    out   words ") == "spaced out words")
    let long = VersionLabel.fromMessage("Replace the encoding/csv reader with a bufio.Scanner and keep the BOM handling in one place")
    #expect(long.hasSuffix("…") && long.count <= 45)
    #expect(!long.contains("  "))
    #expect(VersionLabel.fromMessage("   \n  ") == "")
}

@Test func modelReplyBecomesALabel() {
    #expect(VersionLabel.clean("\"Streaming reader instead\".\nbecause…") == "Streaming reader instead")
    #expect(VersionLabel.clean("**Strip BOM only**") == "Strip BOM only")
    #expect(VersionLabel.clean("") == nil)
    #expect(VersionLabel.clean(String(repeating: "word ", count: 40)) == nil)
}

@Test func versionsSurviveTheRecordRoundTripAndAnUnknownKindDoesNotBreakIt() throws {
    var r = record()
    r.recordBranch(from: "s1", to: "s2", kind: .edit, leavingTurns: 2)
    r.forkedFrom = ForkOrigin(agentId: UUID(), title: "Parent")
    let data = try JSONEncoder().encode(r)
    let back = try JSONDecoder().decode(AgentRecord.self, from: data)
    #expect(back.versions == r.versions && back.forkedFrom == r.forkedFrom)

    var json = String(data: data, encoding: .utf8)!
    json = json.replacingOccurrences(of: "\"edit\"", with: "\"someFutureKind\"")
    let tolerant = try JSONDecoder().decode(AgentRecord.self, from: Data(json.utf8))
    #expect(tolerant.versions?.count == 2)
    // An old record has none of it.
    let old = try JSONDecoder().decode(AgentRecord.self, from: JSONEncoder().encode(record()))
    #expect(old.versions == nil && old.forkedFrom == nil)
}

@Test func forkNamesAreOnUnlessTurnedOff() {
    var settings = AppSettings()
    #expect(settings.aiForkNamesEnabled)
    settings.onDeviceForkNames = false
    #expect(!settings.aiForkNamesEnabled)
    settings.onDeviceForkNames = true
    #expect(settings.aiForkNamesEnabled)
}

@MainActor
@Test func olderForksAreLinkedToTheirParent() {
    func card(_ title: String, project: String = "/p", at t: TimeInterval) -> AgentSession {
        AgentSession(record: AgentRecord(title: title, cwd: project, projectPath: project, createdAt: Date(timeIntervalSince1970: t)))
    }
    let parent = card("Dashy rewind and fork UI", at: 100)
    let fork = card("Fork of Dashy rewind and fork UI", at: 200)
    let claudeFork = card("Dashy rewind and fork UI (fork)", at: 300)
    let otherProject = card("Fork of Dashy rewind and fork UI", project: "/other", at: 400)
    let orphan = card("Fork of Something gone", at: 500)
    let twinA = card("Twin", at: 10), twinB = card("Twin", at: 20), twinFork = card("Fork of Twin", at: 600)
    let store = AgentStore(persistence: nil)
    store.load(fixtures: [parent, fork, claudeFork, otherProject, orphan, twinA, twinB, twinFork])
    store.linkLegacyForks()
    #expect(fork.record.forkedFrom?.agentId == parent.id)
    #expect(claudeFork.record.forkedFrom?.agentId == parent.id)
    // A different project, a parent that isn't there and two possible parents are left alone.
    #expect(otherProject.record.forkedFrom == nil)
    #expect(orphan.record.forkedFrom == nil)
    #expect(twinFork.record.forkedFrom == nil)
    // Linking again changes nothing.
    store.linkLegacyForks()
    #expect(fork.record.forkedFrom?.agentId == parent.id)
}

@Test func aTitleTheAdapterSuffixedWithForkIsRepairedFromTheFirstVersion() {
    var r = AgentRecord(title: "Dashy rewind and fork UI", cwd: "/tmp", projectPath: "/tmp")
    r.sessionId = "s1"
    r.recordBranch(from: "s1", to: "s2", kind: .rewind, leavingTurns: 1)
    #expect(r.titleWithoutLeakedForkSuffixes() == nil)
    r.title = "Dashy rewind and fork UI (fork) (fork)"
    #expect(r.titleWithoutLeakedForkSuffixes() == "Dashy rewind and fork UI")
    // A title you renamed the first version for, or one that differs, is left alone.
    r.title = "Something else (fork)"
    #expect(r.titleWithoutLeakedForkSuffixes() == nil)
    r.updateVersion(r.versions![0].id) { $0.label = "Dashy rewind and fork UI"; $0.labelSource = .user }
    r.title = "Dashy rewind and fork UI (fork)"
    #expect(r.titleWithoutLeakedForkSuffixes() == nil)
}

@MainActor
@Test func theAdaptersForkTitleDoesNotRenameACardThatHasOne() {
    var r = AgentRecord(title: "Dashy rewind and fork UI", cwd: "/tmp", projectPath: "/tmp")
    r.sessionId = "s1"
    let s = AgentSession(record: r)
    s.handle(.sessionInfo(title: "Dashy rewind and fork UI (fork)", updatedAt: nil))
    #expect(s.record.title == "Dashy rewind and fork UI")
    // A real rename still goes through, and a card with no title yet takes whatever it is given.
    s.handle(.sessionInfo(title: "A better name", updatedAt: nil))
    #expect(s.record.title == "A better name")
    var fresh = AgentRecord(title: "New agent", cwd: "/tmp", projectPath: "/tmp")
    fresh.sessionId = "s2"
    let f = AgentSession(record: fresh)
    f.handle(.sessionInfo(title: "Something (fork)", updatedAt: nil))
    #expect(f.record.title == "Something (fork)")
}
