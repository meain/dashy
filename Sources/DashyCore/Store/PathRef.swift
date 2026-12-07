import Foundation

/// A file path written in a chat reply's inline code, such as `Sources/Foo.swift:42`, `./a/b.go:10:3`,
/// `/abs/path.txt`, `~/x.md` or `README.md#L42`. Only the shape is checked here; whether the file exists is
/// for the caller (off the main thread), so a candidate that isn't a real file stays plain text.
public struct PathRef: Hashable, Sendable {
    public var path: String
    public var line: Int?
    public var column: Int?

    public init(path: String, line: Int? = nil, column: Int? = nil) {
        self.path = path
        self.line = line
        self.column = column
    }

    /// The path in `text`, or nil when it doesn't look like one: URLs, flags, expressions, version numbers,
    /// fractions, Windows paths and anything with spaces are rejected.
    public static func parse(_ text: String) -> PathRef? {
        var s = text.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, s.count <= 400 else { return nil }
        // Wrapping quotes or brackets, then trailing sentence punctuation.
        if let f = s.first, let l = s.last, s.count > 2, ["\"\"", "''", "()", "<>", "[]"].contains(String([f, l])) {
            s = String(s.dropFirst().dropLast())
        }
        while let l = s.last, ".,;!?)".contains(l) { s.removeLast() }
        guard !s.isEmpty, !s.contains("://"), !s.contains("\\"), !s.hasPrefix("-"), !s.hasPrefix("@"),
              !s.contains(where: { $0.isWhitespace || badChars.contains($0) }) else { return nil }
        // Windows drive letter (C:/x, C:\x).
        if s.count >= 2, s.first!.isLetter, s.dropFirst().first == ":" { return nil }

        var line: Int?
        var column: Int?
        if let m = s.range(of: #"#L(\d+)(-L?\d+)?$"#, options: .regularExpression) {
            let digits = s[m].dropFirst(2).prefix { $0.isNumber }
            line = Int(digits)
            s.removeSubrange(m)
        } else if let m = s.range(of: #":(\d+)(:(\d+)|-(\d+))?:?$"#, options: .regularExpression) {
            let parts = s[m].split(separator: ":")
            line = parts.first.flatMap { Int($0.prefix { $0.isNumber }) }
            if parts.count > 1, !s[m].contains("-") { column = Int(parts[1]) }
            s.removeSubrange(m)
        } else if s.hasSuffix(":") {
            s.removeLast()
        }
        if let l = line, l < 1 { return nil }
        guard !s.isEmpty, !s.contains(":"), !s.contains("#") else { return nil }

        let name = (s as NSString).lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        let components = s.split(separator: "/")
        // 1.2.3, 3/4, 2024/10: numbers, not files.
        if components.allSatisfy({ $0.allSatisfy { $0.isNumber || $0 == "." } }) { return nil }
        let ext = (name as NSString).pathExtension
        let hasExt = !ext.isEmpty && ext.count <= 12 && ext.contains(where: \.isLetter)
            && ext.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        let hasDir = s.contains("/")
        // Word pairs like "and/or" pass here; the existence check drops them.
        guard hasExt || hasDir || bareNames.contains(name.lowercased()) else { return nil }
        return PathRef(path: s, line: line, column: column)
    }

    /// Characters that mark code, not a path.
    private static let badChars: Set<Character> = ["(", ")", "{", "}", "<", ">", "|", "*", "$", "`", "\"", "'", "=", ",", ";", "!", "?", "&", "^", "%"]

    /// Extensionless file names worth linking when written alone.
    private static let bareNames: Set<String> = ["makefile", "dockerfile", "readme", "license", "gemfile", "rakefile",
                                                 "procfile", "justfile", "containerfile", "jenkinsfile", "brewfile"]

    /// Folders whose files are never linked from outside the repo.
    private static let sensitiveFolders: Set<String> = [".ssh", ".gnupg", ".aws", ".kube", ".azure", ".docker", ".password-store", "Keychains"]

    /// Where the reference points, given the agent's working directory: an existing regular file under `cwd` or
    /// under the repository that holds `cwd`. Returns the repository root (or `cwd`) and the path relative to it,
    /// the shape the Files tab opens. An absolute (or `~/`) path outside the repository returns the file's folder
    /// and its name instead, which the Files popup shows as a plain folder. Touches the filesystem; call it off the main thread.
    public static func resolve(_ ref: PathRef, cwd: String, allowOutside: Bool = true) -> (root: String, path: String)? {
        guard !cwd.isEmpty else { return nil }
        let fm = FileManager.default
        let base = URL(fileURLWithPath: cwd).standardized.path
        let repo = VCSDetector.root(of: base)?.root ?? base
        let expanded = (ref.path as NSString).expandingTildeInPath
        var tries: [String] = []
        if expanded.hasPrefix("/") {
            tries = [expanded]
        } else {
            tries = [base + "/" + expanded]
            if repo != base { tries.append(repo + "/" + expanded) }
        }
        for t in tries {
            let abs = URL(fileURLWithPath: t).standardized.path
            let inside = abs.hasPrefix(repo + "/")
            // Relative paths stay confined to the repo; only absolute ones may point elsewhere.
            guard inside || (allowOutside && expanded.hasPrefix("/")) else { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: abs, isDirectory: &isDir), !isDir.boolValue else { continue }
            if inside { return (repo, String(abs.dropFirst(repo.count + 1))) }
            // Outside the repo: no `..`, and nothing under a credentials folder (after following symlinks).
            let real = URL(fileURLWithPath: abs).resolvingSymlinksInPath().path
            guard !ref.path.split(separator: "/").contains(".."),
                  !real.split(separator: "/").contains(where: { sensitiveFolders.contains(String($0)) }) else { continue }
            let url = URL(fileURLWithPath: abs)
            return (url.deletingLastPathComponent().path, url.lastPathComponent)
        }
        return nil
    }
}
