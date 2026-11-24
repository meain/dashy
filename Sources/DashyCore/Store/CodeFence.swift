import Foundation

/// The language written after a code fence (```swift, ```ts {1,3}, ```python title="x").
public enum CodeFence {
    /// The first word of the info string, lowercased: what the chat shows as the block's label. Empty for none.
    public static func label(_ info: String) -> String {
        let word = info.trimmingCharacters(in: .whitespaces).split(whereSeparator: { $0 == " " || $0 == "{" || $0 == "," }).first
        return word.map { String($0).lowercased() } ?? ""
    }

    /// A made-up file path whose name tells the syntax highlighter the language (it picks by extension), or nil
    /// to leave the block plain. Only languages the highlighter knows are mapped; anything else stays plain.
    public static func highlightPath(_ info: String) -> String? {
        let lang = label(info)
        if let name = names[lang] { return name }
        return extensions[lang].map { "x.\($0)" }
    }

    /// Fence names that map to a file name rather than an extension.
    private static let names: [String: String] = [
        "makefile": "Makefile", "make": "Makefile", "mk": "Makefile",
        "dockerfile": "Dockerfile", "docker": "Dockerfile", "containerfile": "Dockerfile",
        "cmake": "CMakeLists.txt",
    ]

    /// Fence name (and common aliases) to a file extension the highlighter maps.
    private static let extensions: [String: String] = {
        let groups: [String: [String]] = [
            "swift": ["swift"],
            "go": ["go", "golang"],
            "py": ["py", "python", "python3", "py3"],
            "js": ["js", "javascript", "jsx", "mjs", "cjs", "node"],
            "ts": ["ts", "typescript", "tsx"],
            "rs": ["rs", "rust"],
            "rb": ["rb", "ruby"],
            "sh": ["sh", "bash", "shell", "zsh", "shellscript"],
            "yaml": ["yaml", "yml"],
            "json": ["json", "jsonc", "json5"],
            "proto": ["proto", "protobuf"],
            "php": ["php"],
            "scala": ["scala"],
            "lua": ["lua"],
            "gradle": ["gradle"],
            "groovy": ["groovy"],
            "graphql": ["graphql", "gql"],
            "dart": ["dart"],
            "ps1": ["ps1", "powershell", "pwsh"],
            "scss": ["scss"],
            "less": ["less"],
            "ex": ["ex", "exs", "elixir"],
            "hs": ["hs", "haskell"],
            "m": ["objc", "objective-c", "objectivec"],
            "pl": ["pl", "perl"],
            "thrift": ["thrift"],
            "kt": ["kt", "kotlin", "kts"],
            "diff": ["diff", "patch", "udiff"],
            "properties": ["properties"],
            "md": ["md", "markdown"],
            "html": ["html", "xml", "svg", "plist", "vue", "xhtml"],
            "css": ["css"],
            "java": ["java"],
            "c": ["c", "h"],
            "cpp": ["cpp", "c++", "cc", "hpp", "cxx"],
            "cs": ["cs", "csharp", "c#"],
            "sql": ["sql", "postgres", "postgresql", "mysql", "sqlite"],
            "toml": ["toml"],
            "ini": ["ini", "cfg", "conf"],
            "nix": ["nix"],
        ]
        var out: [String: String] = [:]
        for (ext, aliases) in groups { for a in aliases { out[a] = ext } }
        return out
    }()
}
