import Foundation

/// A line that looks like the definition of an identifier.
public struct DefinitionHit: Sendable, Equatable, Identifiable {
    public var path: String
    public var line: Int
    public var text: String
    /// "function", "type", "variable"…
    public var kind: String
    public var id: String { "\(path):\(line)" }

    public init(path: String, line: Int, text: String, kind: String) {
        self.path = path; self.line = line; self.text = text; self.kind = kind
    }
}

/// Text-only "go to definition", in the spirit of dumber-jump: no index and no language server. The identifier goes
/// into a few per-language regexes (where they say `JJJ`), ripgrep finds the lines, and a ranking picks the likeliest.
public enum DefinitionSearch {
    struct Rule: Sendable {
        let kind: String
        let pattern: String
    }

    struct Language: Sendable {
        let extensions: [String]
        let rules: [Rule]
    }

    static let languages: [Language] = [
        Language(extensions: ["go"], rules: [
            Rule(kind: "function", pattern: #"\bfunc\s+JJJ\s*[\[(]"#),
            Rule(kind: "method", pattern: #"\bfunc\s+\([^)]*\)\s+JJJ\s*[\[(]"#),
            Rule(kind: "type", pattern: #"\btype\s+JJJ\b"#),
            Rule(kind: "variable", pattern: #"\b(var|const)\s+JJJ\b"#),
            Rule(kind: "variable", pattern: #"\bJJJ\s*(,\s*\w+\s*)*:="#),
        ]),
        Language(extensions: ["swift"], rules: [
            Rule(kind: "function", pattern: #"\bfunc\s+JJJ\b\s*(<[^>]*>)?\s*\("#),
            Rule(kind: "type", pattern: #"\b(class|struct|protocol|enum|actor|typealias)\s+JJJ\b"#),
            Rule(kind: "variable", pattern: #"\b(let|var)\s+JJJ\b"#),
            Rule(kind: "case", pattern: #"^\s*(indirect\s+)?case\s+JJJ\b"#),
        ]),
        Language(extensions: ["ts", "tsx", "js", "jsx", "mjs", "cjs"], rules: [
            Rule(kind: "function", pattern: #"\bfunction\s*\*?\s*JJJ\b"#),
            Rule(kind: "type", pattern: #"\b(class|interface|type|enum)\s+JJJ\b"#),
            Rule(kind: "variable", pattern: #"\b(const|let|var)\s+JJJ\b"#),
            Rule(kind: "method", pattern: #"^\s*((public|private|protected|static|async|readonly|override|get|set)\s+)+JJJ\s*[(<:=]"#),
            Rule(kind: "function", pattern: #"\bJJJ\s*[:=]\s*(async\s*)?(function\b|\([^)]*\)\s*(:[^=]+)?=>)"#),
        ]),
        Language(extensions: ["py"], rules: [
            Rule(kind: "function", pattern: #"\bdef\s+JJJ\b"#),
            Rule(kind: "type", pattern: #"\bclass\s+JJJ\b"#),
            Rule(kind: "variable", pattern: #"^\s*JJJ\s*(:[^=]+)?=[^=]"#),
        ]),
        Language(extensions: ["kt", "kts"], rules: [
            Rule(kind: "function", pattern: #"\bfun\s+(<[^>]*>\s*)?([\w.<>?]+\.)?JJJ\b"#),
            Rule(kind: "type", pattern: #"\b(class|interface|object|typealias)\s+JJJ\b"#),
            Rule(kind: "variable", pattern: #"\b(val|var)\s+JJJ\b"#),
        ]),
        Language(extensions: ["nix"], rules: [
            Rule(kind: "attribute", pattern: #"^\s*JJJ\s*=[^=]"#),
        ]),
        Language(extensions: ["sh", "bash", "zsh"], rules: [
            Rule(kind: "function", pattern: #"^\s*(function\s+)?JJJ\s*\(\s*\)"#),
            Rule(kind: "function", pattern: #"^\s*function\s+JJJ\b"#),
            Rule(kind: "variable", pattern: #"^\s*((export|local|readonly|declare)\s+)?JJJ="#),
        ]),
    ]

    static func language(forExtension ext: String) -> Language? {
        languages.first { $0.extensions.contains(ext.lowercased()) }
    }

    public static func supports(path: String) -> Bool {
        language(forExtension: (path as NSString).pathExtension) != nil
    }

    /// The identifier at (or just before) a UTF-16 offset: letters, digits and `_`, not starting with a digit.
    public static func identifier(in text: String, at offset: Int) -> (word: String, range: NSRange)? {
        let s = text as NSString
        guard s.length > 0 else { return nil }
        func isWord(_ i: Int) -> Bool {
            guard i >= 0, i < s.length, let u = Unicode.Scalar(s.character(at: i)) else { return false }
            return u == "_" || CharacterSet.alphanumerics.contains(u)
        }
        var at = min(max(offset, 0), s.length)
        if !isWord(at), isWord(at - 1) { at -= 1 }
        guard isWord(at) else { return nil }
        var lo = at, hi = at
        while isWord(lo - 1) { lo -= 1 }
        while isWord(hi) { hi += 1 }
        let range = NSRange(location: lo, length: hi - lo)
        let word = s.substring(with: range)
        guard let first = word.unicodeScalars.first, !CharacterSet.decimalDigits.contains(first) else { return nil }
        return (word, range)
    }

    /// Candidate definitions of `word`, best first, in files of the same language as `currentPath`.
    public static func search(root: String, word: String, currentPath: String, currentLine: Int) async throws -> [DefinitionHit] {
        guard let lang = language(forExtension: (currentPath as NSString).pathExtension), isIdentifier(word) else { return [] }
        let regexes = lang.rules.compactMap { r -> (Rule, NSRegularExpression)? in
            (try? NSRegularExpression(pattern: r.pattern.replacingOccurrences(of: "JJJ", with: word)))
                .map { (r, $0) }
        }
        let globs = lang.extensions.map { "*.\($0)" }
        let found: ContentSearchResult
        if ShellEnvironment.shared.which("rg") != nil {
            let combined = lang.rules.map { "(?:" + $0.pattern.replacingOccurrences(of: "JJJ", with: word) + ")" }.joined(separator: "|")
            found = try await ContentSearch.search(root: root, query: combined, caseSensitive: true, regex: true, globs: globs)
        } else {
            // grep's regexes lack \s and \b: find the word, then let the rules decide.
            found = try await ContentSearch.search(root: root, query: word, caseSensitive: true, regex: false, wholeWord: true, globs: globs)
        }
        var hits: [DefinitionHit] = []
        for h in found.hits {
            let ns = h.text as NSString
            let whole = NSRange(location: 0, length: ns.length)
            guard let rule = regexes.first(where: { $0.1.firstMatch(in: h.text, range: whole) != nil })?.0 else { continue }
            hits.append(DefinitionHit(path: h.path, line: h.line, text: h.text.trimmingCharacters(in: .whitespaces), kind: rule.kind))
        }
        return rank(hits, currentPath: currentPath, currentLine: currentLine)
    }

    public static func isIdentifier(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first, !CharacterSet.decimalDigits.contains(first) else { return false }
        return s.unicodeScalars.allSatisfy { $0 == "_" || CharacterSet.alphanumerics.contains($0) }
    }

    static func isTestPath(_ path: String) -> Bool {
        let lower = path.lowercased()
        let parts = lower.split(separator: "/").dropLast()
        if parts.contains(where: { ["test", "tests", "__tests__", "testdata", "vendor", "node_modules", "fixtures"].contains(String($0)) }) { return true }
        let name = (lower as NSString).lastPathComponent
        return name.contains("_test.") || name.contains(".test.") || name.contains(".spec.") || name.contains("tests.") || name.hasPrefix("test_")
    }

    /// Same file first (nearest line before the caret first), then the most shared directory, tests last, then the shortest path.
    /// The caret's own line goes unless it is all there is.
    static func rank(_ hits: [DefinitionHit], currentPath: String, currentLine: Int) -> [DefinitionHit] {
        var list = hits
        if list.count > 1 { list.removeAll { $0.path == currentPath && $0.line == currentLine } }
        func shared(_ p: String) -> Int {
            zip(p.split(separator: "/").dropLast(), currentPath.split(separator: "/").dropLast()).prefix { $0 == $1 }.count
        }
        func distance(_ h: DefinitionHit) -> Int {
            guard h.path == currentPath else { return 0 }
            let d = currentLine - h.line
            return d >= 0 ? d : 1_000_000 - d   // definitions above the caret come before those below
        }
        return list.sorted { a, b in
            let ka = (a.path == currentPath ? 0 : 1, isTestPath(a.path) ? 1 : 0, distance(a), -shared(a.path), a.path.count, a.path)
            let kb = (b.path == currentPath ? 0 : 1, isTestPath(b.path) ? 1 : 0, distance(b), -shared(b.path), b.path.count, b.path)
            return ka == kb ? a.line < b.line : ka < kb
        }
    }
}
