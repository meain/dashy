import Foundation
import Testing
@testable import DashyCore

@Suite struct SkillScannerTests {
    @Test func readsSkillsAndCommands() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("skills-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let skill = home.appendingPathComponent(".claude/skills/jira")
        try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
        try "---\nname: jira\ndescription: >\n  Manage issues.\n  Second line.\n---\nbody".write(to: skill.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let cmds = home.appendingPathComponent(".claude/commands")
        try FileManager.default.createDirectory(at: cmds, withIntermediateDirectories: true)
        try "no frontmatter".write(to: cmds.appendingPathComponent("orchestrate.md"), atomically: true, encoding: .utf8)

        let found = SkillScanner.commands(project: nil, home: home.path)
        #expect(found.map(\.name) == ["jira", "orchestrate"])
        #expect(found[0].description == "Manage issues. Second line.")
    }

    @Test func followsASymlinkedSkillsFolder() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("skills-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let real = root.appendingPathComponent("dotfiles/skills/bro")
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        try "---\nname: bro\ndescription: Simplify.\n---\n".write(to: real.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let claude = root.appendingPathComponent("home/.claude")
        try fm.createDirectory(at: claude, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: claude.appendingPathComponent("skills"), withDestinationURL: root.appendingPathComponent("dotfiles/skills"))

        let found = SkillScanner.commands(project: nil, home: root.appendingPathComponent("home").path)
        #expect(found.map(\.name) == ["bro"])
    }
}
