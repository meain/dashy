import Foundation
import Testing
@testable import DashyCore

@Test func projectEnvParsesDirenvJSONAndIgnoresUnsets() {
    let json = Data(#"{"FOO":"1","GONE":null,"PATH":"/nix/a/bin"}"#.utf8)
    #expect(ProjectEnv.parse(json: json) == ["FOO": "1", "PATH": "/nix/a/bin"])
    #expect(ProjectEnv.parse(json: Data("nope".utf8)) == nil)
}

@Test func projectEnvRecognisesADeniedEnvrc() {
    #expect(ProjectEnv.isDenied(watched: ["/h/.local/share/direnv/deny/abc": 1_700_000_000, "/p/.envrc": 5]))
    #expect(!ProjectEnv.isDenied(watched: ["/h/.local/share/direnv/deny/abc": 0, "/p/.envrc": 5]))
    #expect(!ProjectEnv.isDenied(watched: [:]))
}

@Test func projectEnvFilterDropsShellStateAndMergesPath() {
    let vars = ["FOO": "1", "SHELL": "/nix/bash", "HOME": "/x", "TMPDIR": "/t", "DIRENV_DIFF": "zz",
                "NIX_BUILD_TOP": "/b", "PATH": "/nix/a/bin:/usr/bin"]
    let out = ProjectEnv.filter(vars, base: ["PATH": "/usr/bin:/home/me/.local/bin"])
    #expect(out == ["FOO": "1", "PATH": "/nix/a/bin:/usr/bin:/home/me/.local/bin"])
}

@Test func projectEnvMergePathKeepsProjectFirstWithoutDuplicates() {
    #expect(ProjectEnv.mergePath(project: "/a:/b", login: "/b:/c::/a") == "/a:/b:/c")
}

@Test func projectEnvDecodesDirenvWatches() {
    let encoded = "eJyLrlYqSCzJULJSUNIv0NdLzSsrSlbSUVDKzU8pycxNBYobmhtAAVA4tSKzuKQYKFpSVJpaq6OAojstJzE7VS8nPzkb1QQUjWmJOcWptbEAZdskfg=="
    #expect(ProjectEnv.watchedFiles(from: encoded) == ["/p/.envrc": 1_700_000_000, "/p/flake.lock": 0])
    #expect(ProjectEnv.watchedFiles(from: "") == nil)
    #expect(ProjectEnv.watchedFiles(from: "!!!") == nil)
}

@Test func projectEnvFindsEnvrcInParents() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("dashy-env-\(UUID().uuidString)")
    let sub = root.appendingPathComponent("a/b")
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(ProjectEnv.envrcRoot(for: sub.path) == nil)
    try "use flake".write(to: root.appendingPathComponent(".envrc"), atomically: true, encoding: .utf8)
    #expect(ProjectEnv.envrcRoot(for: sub.path)?.hasSuffix(root.lastPathComponent) == true)
}

@Test func projectEnvStaleWhenWatchedFileChanges() throws {
    let f = FileManager.default.temporaryDirectory.appendingPathComponent("dashy-watch-\(UUID().uuidString)")
    try "x".write(to: f, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: f) }
    let m = ProjectEnv.mtimeOf(f.path)
    var snap = ProjectEnvSnapshot(root: "/r", env: [:], watched: [f.path: m], loadedAt: Date())
    #expect(!ProjectEnv.isStale(snap))
    snap.watched[f.path] = m - 10
    #expect(ProjectEnv.isStale(snap))
}

@Test func projectEnvIgnoresMtimeOnlyChangeButNotContentChange() throws {
    let f = FileManager.default.temporaryDirectory.appendingPathComponent("dashy-watch-\(UUID().uuidString)")
    try "x".write(to: f, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: f) }
    let m = ProjectEnv.mtimeOf(f.path)
    let watched = [f.path: m - 10]  // recorded mtime differs from the file's, as after a touch
    var snap = ProjectEnvSnapshot(root: "/r", env: [:], watched: watched, hashes: ProjectEnv.hashes(of: [f.path: m]), loadedAt: Date())
    #expect(!ProjectEnv.isStale(snap))  // same content
    try "y".write(to: f, atomically: true, encoding: .utf8)
    #expect(ProjectEnv.isStale(snap))  // different content
    snap.hashes = [:]
    #expect(ProjectEnv.isStale(snap))  // no hash recorded: fall back to mtime
}

@Test func projectEnvAddsEnvToSessionMetaAndKeepsInstructions() {
    let tools = SessionTools(servers: [], meta: ["jetbrains": ["air": ["customInstructions": "hi"]]])
    let out = ProjectEnv.apply(["FOO": "1"], to: tools)
    #expect(out.meta?["claudeCode"]?["options"]?["env"]?["FOO"]?.stringValue == "1")
    #expect(out.meta?["jetbrains"]?["air"]?["customInstructions"]?.stringValue == "hi")
    #expect(ProjectEnv.apply([:], to: tools).meta == tools.meta)
}

@Test func projectEnvRunProcessTimesOutAndKills() async {
    let r = await ProjectEnv.runProcess("/bin/sleep", ["30"], cwd: "/tmp", env: [:], timeout: 0.3)
    guard case .timedOut = r else { Issue.record("expected timeout, got \(r)"); return }
}

@Test func projectEnvRunProcessCapturesStderrOnSuccess() async {
    let r = await ProjectEnv.runProcess("/bin/sh", ["-c", "echo out; echo 'is blocked' 1>&2"], cwd: "/tmp", env: [:], timeout: 5)
    guard case .done(let status, let out, let err) = r else { Issue.record("expected done"); return }
    #expect(status == 0 && out.contains("out") && err.contains("is blocked"))
}

@Test func direnvSettingHonoursGlobalAndPerProjectOff() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("dashy-set-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try "x".write(to: root.appendingPathComponent(".envrc"), atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: root) }
    var s = AppSettings()
    #expect(s.direnvEnabled(forCwd: root.path))
    s.direnvOffRoots = [ProjectEnv.envrcRoot(for: root.path)!]
    #expect(!s.direnvEnabled(forCwd: root.path))
    s.direnvOffRoots = nil
    s.direnvEnv = false
    #expect(!s.direnvEnabled(forCwd: root.path))
}
