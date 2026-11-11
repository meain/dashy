import Foundation

/// Which changed files are generated (lockfiles, codegen output), so Review can dim them.
public enum GeneratedFiles {
    private static let names: Set<String> = [
        "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "Cargo.lock", "Gemfile.lock", "poetry.lock", "uv.lock",
        "go.sum", "Package.resolved", "Podfile.lock", "composer.lock", "flake.lock", "bun.lockb", "mix.lock",
        "go.work.sum", "Pipfile.lock", "pdm.lock", "bun.lock", "deno.lock", "pubspec.lock", "Chart.lock", "packages.lock.json",
        "npm-shrinkwrap.json", "gradle.lockfile", ".terraform.lock.hcl", "MODULE.bazel.lock", "Cartfile.resolved",
    ]
    private static let suffixes = [
        ".pb.go", ".pb.gw.go", ".pb.validate.go", ".pb.swift", "_pb2.py", "_pb2_grpc.py", ".min.js", ".min.css",
        ".js.map", ".css.map", ".generated.swift", ".g.dart", ".freezed.dart", ".designer.cs", ".g.cs", ".snap", "_string.go",
    ]
    private static let infixes = ["_generated.", ".generated.", "_gen.", ".gen."]
    private static let prefixes = ["zz_generated."]
    /// Folders whose contents are never reviewed by hand.
    private static let folders: Set<String> = ["__generated__", "node_modules", "vendor", "Pods"]

    /// Name-only guess, for repos without git attributes.
    public static func looksGenerated(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        if names.contains(name) { return true }
        if suffixes.contains(where: { name.hasSuffix($0) }) { return true }
        if infixes.contains(where: { name.contains($0) }) { return true }
        if prefixes.contains(where: { name.hasPrefix($0) }) { return true }
        return path.split(separator: "/").dropLast().contains { folders.contains(String($0)) }
    }

    /// The subset of `paths` (repo-relative) that is generated: marked `linguist-generated` in a `.gitattributes`
    /// (the repo's own, the ones in folders above the file, and `info/attributes` of the git store) or a known generated name.
    /// A path marked `-linguist-generated` or `linguist-generated=false` is never generated. The files are parsed here,
    /// so it works without git (and in jj repos, colocated or not).
    public static func detect(root: String, paths: [String]) async -> Set<String> {
        var out = Set(paths.filter(looksGenerated))
        guard !paths.isEmpty else { return out }
        var byDir: [String: [AttrRule]] = [:]
        func rules(in dir: String) -> [AttrRule] {
            if let r = byDir[dir] { return r }
            let file = (root as NSString).appendingPathComponent(dir.isEmpty ? ".gitattributes" : dir + "/.gitattributes")
            let r = parseAttributes(contents(of: file))
            byDir[dir] = r
            return r
        }
        let info = parseAttributes(contents(of: gitDir(root: root).map { $0 + "/info/attributes" }))
        for path in paths {
            let parts = path.split(separator: "/").map(String.init)
            var dirs = [""]
            for part in parts.dropLast() { dirs.append(dirs.last!.isEmpty ? part : dirs.last! + "/" + part) }
            // Deeper files override shallower ones, and info/attributes overrides them all.
            var state: Bool?
            for dir in dirs {
                let rel = dir.isEmpty ? path : String(path.dropFirst(dir.count + 1))
                for r in rules(in: dir) where r.matches(rel) { state = r.value }
            }
            for r in info where r.matches(path) { state = r.value }
            if state == true { out.insert(path) } else if state == false { out.remove(path) }
        }
        return out
    }

    /// One `.gitattributes` line that mentions `linguist-generated`: a path pattern and what it does to the attribute
    /// (`true` set, `false` unset, nil back to unspecified).
    struct AttrRule {
        let regex: NSRegularExpression
        let value: Bool?
        func matches(_ rel: String) -> Bool {
            regex.firstMatch(in: rel, range: NSRange(location: 0, length: (rel as NSString).length)) != nil
        }
    }

    /// The rules of a `.gitattributes` file, in order (a later match wins). Directory patterns (`dir/`) and macros are
    /// ignored, as git does for attributes.
    static func parseAttributes(_ text: String?) -> [AttrRule] {
        guard let text else { return [] }
        var out: [AttrRule] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("[attr]") { continue }
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard fields.count > 1, !fields[0].hasSuffix("/"), let re = glob(fields[0]) else { continue }
            var value: Bool??
            for a in fields.dropFirst() {
                switch a {
                case "linguist-generated", "linguist-generated=true": value = .some(true)
                case "-linguist-generated", "linguist-generated=false": value = .some(false)
                case "!linguist-generated": value = .some(nil)
                default: break
                }
            }
            if let v = value { out.append(AttrRule(regex: re, value: v)) }
        }
        return out
    }

    /// A gitattributes path pattern as a regex over the path relative to the file's folder: no slash means any depth,
    /// a slash anchors it; `*` and `?` stop at `/`, `**` doesn't.
    static func glob(_ pattern: String) -> NSRegularExpression? {
        var chars = Array(pattern)
        let anchored = chars.contains("/")
        if chars.first == "/" { chars.removeFirst() }
        var re = anchored ? "^" : "^(?:.*/)?"
        var i = 0
        while i < chars.count {
            let c = chars[i]
            switch c {
            case "*":
                if i + 1 < chars.count, chars[i + 1] == "*" {
                    let atStart = i == 0 || chars[i - 1] == "/"
                    if atStart, i + 2 < chars.count, chars[i + 2] == "/" { re += "(?:.*/)?"; i += 3; continue }
                    re += ".*"; i += 2; continue
                }
                re += "[^/]*"
            case "?": re += "[^/]"
            case "[":
                guard let close = chars[(i + 1)...].firstIndex(of: "]"), close > i + 1 else { re += "\\["; break }
                var cls = String(chars[(i + 1)..<close])
                if cls.hasPrefix("!") { cls = "^" + cls.dropFirst() }
                re += "[" + cls.replacingOccurrences(of: "\\", with: "\\\\") + "]"
                i = close
            case "\\":
                if i + 1 < chars.count { i += 1; re += NSRegularExpression.escapedPattern(for: String(chars[i])) }
            default: re += NSRegularExpression.escapedPattern(for: String(c))
            }
            i += 1
        }
        return try? NSRegularExpression(pattern: re + "$")
    }

    private static func contents(of path: String?) -> String? {
        path.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }
    }

    /// The git store behind `root`, read from the files (no git or jj process): `.git` (a folder, or a worktree's pointer
    /// file), or a jj repo's `git_target`. Nil when there is none.
    private static func gitDir(root: String) -> String? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let dotGit = (root as NSString).appendingPathComponent(".git")
        if fm.fileExists(atPath: dotGit, isDirectory: &isDir) {
            if isDir.boolValue { return dotGit }
            guard let s = contents(of: dotGit), s.hasPrefix("gitdir:") else { return nil }
            let dir = resolve(String(s.dropFirst(7)), from: root)
            // A worktree shares its attributes with the main repository.
            if let common = contents(of: dir + "/commondir") { return resolve(common, from: dir) }
            return dir
        }
        var repo = (root as NSString).appendingPathComponent(".jj/repo")
        guard fm.fileExists(atPath: repo, isDirectory: &isDir) else { return nil }
        // A secondary jj workspace has a file here pointing at the main repo.
        if !isDir.boolValue {
            guard let s = contents(of: repo) else { return nil }
            repo = resolve(s, from: (root as NSString).appendingPathComponent(".jj"))
        }
        return contents(of: repo + "/store/git_target").map { resolve($0, from: repo + "/store") }
    }

    private static func resolve(_ path: String, from base: String) -> String {
        let p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(fileURLWithPath: p, relativeTo: URL(fileURLWithPath: base, isDirectory: true)).standardizedFileURL.path
    }
}
