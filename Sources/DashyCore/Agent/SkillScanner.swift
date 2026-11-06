import Foundation

/// Slash commands and skills Claude Code would offer, read from disk. A new agent has no session yet, so the
/// adapter can't tell us; this covers user and project skills and commands (not plugin skills).
public enum SkillScanner {
    public static func commands(project: String?, home: String = NSHomeDirectory()) -> [AvailableCommand] {
        var roots = [URL(fileURLWithPath: home).appendingPathComponent(".claude")]
        if let project { roots.insert(URL(fileURLWithPath: project).appendingPathComponent(".claude"), at: 0) }
        var seen = Set<String>()
        var out: [AvailableCommand] = []
        for root in roots {
            for c in skills(in: root.appendingPathComponent("skills")) + commands(in: root.appendingPathComponent("commands"))
            where seen.insert(c.name).inserted {
                out.append(c)
            }
        }
        return out.sorted { $0.name < $1.name }
    }

    private static func skills(in dir: URL) -> [AvailableCommand] {
        entries(dir).compactMap { entry in
            let file = entry.appendingPathComponent("SKILL.md")
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
            return command(from: text, fallback: entry.lastPathComponent)
        }
    }

    private static func commands(in dir: URL) -> [AvailableCommand] {
        entries(dir).filter { $0.pathExtension == "md" }.compactMap { file in
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
            return command(from: text, fallback: file.deletingPathExtension().lastPathComponent)
        }
    }

    private static func entries(_ dir: URL) -> [URL] {
        // `~/.claude/skills` is often a symlink (into dotfiles); listing the link itself fails with "Not a directory".
        (try? FileManager.default.contentsOfDirectory(at: dir.resolvingSymlinksInPath(), includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles])) ?? []
    }

    /// Reads `name` and `description` from the frontmatter; a description may be a `>` / `|` block or continue
    /// on indented lines.
    static func command(from text: String, fallback: String) -> AvailableCommand? {
        var name = fallback
        var desc = ""
        let lines = text.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return AvailableCommand(name: name, description: "") }
        var key: String?
        for line in lines.dropFirst() {
            if line.trimmingCharacters(in: .whitespaces) == "---" { break }
            if let first = line.first, first != " ", first != "\t", let colon = line.firstIndex(of: ":") {
                key = String(line[..<colon])
                var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if value == ">" || value == "|" || value == ">-" || value == "|-" { value = "" }
                value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                if key == "name", !value.isEmpty { name = value }
                if key == "description" { desc = value }
            } else if key == "description" {
                let part = line.trimmingCharacters(in: .whitespaces)
                if !part.isEmpty { desc += (desc.isEmpty ? "" : " ") + part }
            }
        }
        return AvailableCommand(name: name, description: desc)
    }
}
