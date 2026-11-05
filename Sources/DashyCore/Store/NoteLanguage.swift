import Foundation

/// The languages a note can be in. A note's language is its file extension, so changing it renames the file.
public struct NoteLanguage: Identifiable, Equatable, Sendable {
    public let name: String
    public let ext: String
    public var id: String { ext }

    public static let markdown = NoteLanguage(name: "Markdown", ext: "md")

    public static let all: [NoteLanguage] = [
        .markdown,
        NoteLanguage(name: "Plain text", ext: "txt"),
        NoteLanguage(name: "Go", ext: "go"),
        NoteLanguage(name: "Swift", ext: "swift"),
        NoteLanguage(name: "Python", ext: "py"),
        NoteLanguage(name: "Shell", ext: "sh"),
        NoteLanguage(name: "JSON", ext: "json"),
        NoteLanguage(name: "YAML", ext: "yaml"),
        NoteLanguage(name: "TOML", ext: "toml"),
        NoteLanguage(name: "SQL", ext: "sql"),
        NoteLanguage(name: "TypeScript", ext: "ts"),
        NoteLanguage(name: "JavaScript", ext: "js"),
        NoteLanguage(name: "Rust", ext: "rs"),
        NoteLanguage(name: "C#", ext: "cs"),
        NoteLanguage(name: "Java", ext: "java"),
        NoteLanguage(name: "Nix", ext: "nix"),
        NoteLanguage(name: "HTML", ext: "html"),
        NoteLanguage(name: "CSS", ext: "css"),
    ]

    /// The language for an extension; an unknown one keeps its extension as its name.
    public static func forExt(_ ext: String) -> NoteLanguage {
        let e = ext.lowercased()
        return all.first { $0.ext == e } ?? NoteLanguage(name: e.isEmpty ? "Markdown" : e, ext: e.isEmpty ? "md" : e)
    }
}
