import Foundation
import Testing
@testable import DashyCore

private func healthy() -> HealthSnapshot {
    var s = HealthSnapshot()
    s.nodePath = "/usr/bin/node"
    s.adapterPath = "/a/claude-agent-acp"
    s.adapterVersion = "0.94.0"
    s.claudePath = "/usr/bin/claude"
    s.claudeSignedIn = true
    s.hasJJ = true
    s.hasGit = true
    return s
}

private func row(_ rows: [HealthRow], _ id: String) -> HealthRow { rows.first { $0.id == id }! }

@Test func healthyNeededItemsRaiseNoBanner() {
    let rows = Health.rows(healthy())
    #expect(Health.blockingProblem(rows) == nil)
    #expect(Health.problemCount(rows) == 0)
    #expect(row(rows, "adapter").title == "ACP adapter 0.94.0")
    #expect(row(rows, "vcs").title == "jj and git")
}

@Test func missingNodeOrAdapterOrSignedOutClaudeBlocks() {
    var s = healthy(); s.nodePath = nil
    #expect(Health.blockingProblem(Health.rows(s))?.id == "node")
    s = healthy(); s.adapterPath = nil
    #expect(Health.blockingProblem(Health.rows(s))?.id == "adapter")
    s = healthy(); s.claudeSignedIn = false
    let r = row(Health.rows(s), "claude")
    #expect(r.state == .problem && r.action == .signIn && r.actionLabel == "Open terminal")
    s = healthy(); s.claudePath = nil
    #expect(row(Health.rows(s), "claude").action == nil)
}

@Test func claudeLoginThatCannotBeToldIsNotAProblem() {
    var s = healthy(); s.claudeSignedIn = nil
    let rows = Health.rows(s)
    #expect(row(rows, "claude").state == .unknown)
    #expect(Health.blockingProblem(rows) == nil)
}

@Test func oneOfJJOrGitIsEnough() {
    var s = healthy(); s.hasGit = false
    #expect(row(Health.rows(s), "vcs").state == .ok && row(Health.rows(s), "vcs").title == "jj")
    s.hasJJ = false
    #expect(row(Health.rows(s), "vcs").state == .problem)
}

@Test func projectRootsReportAccessButNeverBlockTheBanner() {
    var s = healthy()
    let home = NSHomeDirectory()
    s.roots = [(home + "/dev", .ok), (home + "/Documents/work", .cannotRead), ("/nope", .missing), ("/ro", .cannotWrite)]
    let rows = Health.rows(s)
    #expect(row(rows, "root:" + home + "/dev").state == .ok)
    #expect(row(rows, "root:" + home + "/dev").title == "~/dev")
    let docs = row(rows, "root:" + home + "/Documents/work")
    #expect(docs.state == .problem && docs.action == .openPane(.folders))
    #expect(row(rows, "root:/nope").state == .unknown)
    // A read-only root outside a protected folder has nothing the button could fix.
    #expect(row(rows, "root:/ro").state == .problem && row(rows, "root:/ro").action == nil)
    #expect(Health.problemCount(rows) == 2)
    #expect(Health.blockingProblem(rows) == nil)
}

@Test func protectedFoldersAreTheThreeMacOSGuards() {
    let h = "/Users/x"
    #expect(Health.isProtected("/Users/x/Documents", home: h))
    #expect(Health.isProtected("/Users/x/Desktop/a/b", home: h))
    #expect(!Health.isProtected("/Users/x/dev", home: h))
    #expect(!Health.isProtected("/Users/x/DocumentsOld", home: h))
}

@Test func optionalPermissionsOffAreNeverProblems() {
    var s = healthy()
    s.permissions = [.calendar: .notAsked, .accessibility: .notAsked, .screenRecording: .notAsked,
                     .fullDiskAccess: .denied, .notifications: .allowed, .contacts: .denied]
    let rows = Health.rows(s)
    #expect(rows.filter { $0.tier == .optional }.allSatisfy { $0.state != .problem })
    #expect(row(rows, "calendar").action == .request(.calendar) && row(rows, "calendar").actionLabel == "Allow…")
    #expect(row(rows, "fullDiskAccess").action == .openPane(.fullDiskAccess))
    #expect(row(rows, "contacts").action == .openPane(.contacts) && row(rows, "contacts").actionLabel == "Open Settings")
    #expect(row(rows, "notifications").state == .ok && row(rows, "notifications").action == nil)
    #expect(Health.problemCount(rows) == 0)
}

@Test func calendarWordingDoesNotNameATool() {
    let rows = Health.rows(healthy())
    #expect(!row(rows, "calendar").detail.lowercased().contains("ical"))
    #expect(row(rows, "calendar").detail.contains("calendar lookups they run fail"))
}

@Test func optionalSummaryCountsAllowedAndOff() {
    var s = healthy()
    s.permissions = [.notifications: .allowed, .calendar: .allowed]
    let rows = Health.rows(s)
    let optional = rows.filter { $0.tier == .optional }.count
    #expect(Health.optionalSummary(rows) == "2 allowed · \(optional - 2) off")
}

@Test func appleIntelligenceSaysWhyItIsUnavailable() {
    var s = healthy()
    s.permissions[.appleIntelligence] = .unavailable(reason: "Turn it on in System Settings.")
    let r = row(Health.rows(s), "appleIntelligence")
    #expect(r.detail.hasSuffix("Turn it on in System Settings.") && r.state == .off)
}

@Test func foldersRowStaysUnknownUntilChecked() {
    var s = healthy()
    #expect(row(Health.rows(s), "folders").action == .checkFolders)
    s.folders = ["Desktop": .allowed, "Documents": .denied, "Downloads": .allowed]
    var r = row(Health.rows(s), "folders")
    #expect(r.chip == "Documents not allowed" && r.action == .openPane(.folders))
    s.folders = ["Desktop": .allowed, "Documents": .allowed, "Downloads": .allowed]
    r = row(Health.rows(s), "folders")
    #expect(r.state == .ok && r.action == nil)
}

@Test func automationListsTheAppsThatAreAllowed() {
    var s = healthy()
    s.automation = [AutomationTarget(name: "Finder", bundleID: "f", state: .allowed, running: true),
                    AutomationTarget(name: "Mail", bundleID: "m", state: .unknown, running: false)]
    let r = row(Health.rows(s), "automation")
    #expect(r.state == .ok && r.chip == "Finder" && r.action == .chooseAutomation)
}

@Test func localNetworkShowsOnlyWithRemoteOnAndNeverClaimsAState() {
    var s = healthy()
    #expect(!Health.rows(s).contains { $0.id == "localNetwork" })
    s.remoteOn = true
    let r = row(Health.rows(s), "localNetwork")
    #expect(r.tier == .remote && r.state == .unknown && r.chip == "Can't be checked")
}

@Test func claudeAuthStatusJSONIsParsed() {
    #expect(SystemHealth.parseSignedIn(#"{"loggedIn": true, "authMethod": "claude.ai"}"#) == true)
    #expect(SystemHealth.parseSignedIn(#"{"loggedIn": false}"#) == false)
    #expect(SystemHealth.parseSignedIn("not json") == nil)
    #expect(SystemHealth.parseSignedIn(#"{"other": 1}"#) == nil)
}

@Test func rootAccessReadsTheFolder() throws {
    let base = NSTemporaryDirectory() + "dashy-health-\(UUID().uuidString)"
    defer { try? FileManager.default.removeItem(atPath: base) }
    try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
    #expect(SystemHealth.rootAccess(base) == .ok)
    #expect(SystemHealth.rootAccess(base + "/nope") == .missing)
    #expect(SystemHealth.rootAccess(base + "/../" + (base as NSString).lastPathComponent + "/missing") == .missing)
}

@Test func aMissingDefaultProviderBlocksAndAnOptionalOneDoesNot() {
    var s = healthy()
    s.providers = [ProviderHealth(id: .opencode, name: "opencode", kind: .opencode, needed: true)]
    let blocked = Health.rows(s)
    #expect(row(blocked, "provider:opencode").state == .problem)
    #expect(Health.blockingProblem(blocked)?.id == "provider:opencode")
    s.providers[0].needed = false
    let calm = Health.rows(s)
    #expect(row(calm, "provider:opencode").state == .unknown && Health.blockingProblem(calm) == nil)
    #expect(row(calm, "provider:opencode").detail.hasPrefix("Optional."))
}

@Test func anInstalledProviderShowsItsVersionAndSignInState() {
    var s = healthy()
    s.providers = [ProviderHealth(id: .opencode, name: "opencode", kind: .opencode, needed: true, path: "/bin/opencode",
                                  version: "1.18.21", signedIn: true)]
    let r = row(Health.rows(s), "provider:opencode")
    #expect(r.title == "opencode 1.18.21" && r.state == .ok)
    s.providers[0].signedIn = nil
    let unsure = row(Health.rows(s), "provider:opencode")
    #expect(unsure.state == .unknown && unsure.action == .signInProvider(.opencode))
}

@Test func claudeProblemsAreOnlyHintsWhenClaudeIsNotTheAgentInUse() {
    var s = healthy()
    s.claudePath = nil
    s.claudeNeeded = false
    let rows = Health.rows(s)
    #expect(Health.blockingProblem(rows) == nil)
    #expect(row(rows, "claude").state == .unknown && row(rows, "claude").detail.hasPrefix("Not needed"))
}

@Test func opencodeCredentialCountReadsThroughColours() {
    #expect(SystemHealth.parseOpencodeCredentials("\u{1B}[0m┌  Credentials\n│\n└  1 credentials\n") == true)
    #expect(SystemHealth.parseOpencodeCredentials("└  0 credentials") == nil)
    #expect(SystemHealth.parseOpencodeCredentials("nothing") == nil)
}
