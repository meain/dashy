import AppKit
import Highlightr
import SwiftUI

/// A run of one line's text and its colour (nil: the default text colour).
struct CodeSpan: Sendable {
    var text: String
    var rgb: [Double]?
}

/// A coloured stretch of a file, as a UTF-16 range.
struct ColorRun: Sendable {
    var range: NSRange
    var rgb: [Double]
}

/// Syntax colours for the Files tab, from Highlightr (highlight.js). The instance holds a JavaScript context, so it
/// lives in one actor and only plain spans leave it.
actor CodeHighlighter {
    static let shared = CodeHighlighter()
    /// Past this, highlighting takes noticeable time; the file shows uncoloured.
    static let sizeLimit = 300_000

    private let highlightr = Highlightr()

    func lines(_ text: String, path: String, dark: Bool) -> [[CodeSpan]] {
        guard text.utf8.count <= Self.sizeLimit, let hl = highlightr, let lang = Self.language(for: path) else {
            return Self.plain(text)
        }
        hl.setTheme(to: dark ? "atom-one-dark" : "xcode")
        guard let styled = hl.highlight(text, as: lang, fastRender: true) else { return Self.plain(text) }
        let ns = styled.string as NSString
        var lines: [[CodeSpan]] = [[]]
        styled.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: styled.length)) { value, range, _ in
            let rgb = (value as? NSColor)?.usingColorSpace(.sRGB).map { [Double($0.redComponent), Double($0.greenComponent), Double($0.blueComponent)] }
            for (i, part) in ns.substring(with: range).components(separatedBy: "\n").enumerated() {
                if i > 0 { lines.append([]) }
                if !part.isEmpty { lines[lines.count - 1].append(CodeSpan(text: Self.untab(part), rgb: rgb)) }
            }
        }
        return lines
    }

    /// Colours as UTF-16 ranges of `text` itself (tabs untouched), for the editor. Empty when there is nothing to colour.
    func colors(_ text: String, path: String, dark: Bool) -> [ColorRun] {
        guard text.utf8.count <= Self.sizeLimit, let hl = highlightr, let lang = Self.language(for: path) else { return [] }
        hl.setTheme(to: dark ? "atom-one-dark" : "xcode")
        guard let styled = hl.highlight(text, as: lang, fastRender: true), styled.length == (text as NSString).length else { return [] }
        var runs: [ColorRun] = []
        styled.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: styled.length)) { value, range, _ in
            if let c = (value as? NSColor)?.usingColorSpace(.sRGB) {
                runs.append(ColorRun(range: range, rgb: [Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent)]))
            }
        }
        return runs
    }

    nonisolated static func plain(_ text: String) -> [[CodeSpan]] {
        text.components(separatedBy: "\n").map { $0.isEmpty ? [] : [CodeSpan(text: untab($0), rgb: nil)] }
    }

    nonisolated private static func untab(_ s: String) -> String {
        s.contains("\t") ? s.replacingOccurrences(of: "\t", with: "    ") : s
    }

    /// highlight.js language for a path; nil leaves the file plain rather than guessing.
    nonisolated static func language(for path: String) -> String? {
        let name = (path as NSString).lastPathComponent.lowercased()
        switch name {
        case "makefile", "gnumakefile": return "makefile"
        case "dockerfile": return "dockerfile"
        default: break
        }
        switch (name as NSString).pathExtension {
        case "swift": return "swift"
        case "go": return "go"
        case "py": return "python"
        case "js", "mjs", "cjs", "jsx": return "javascript"
        case "ts", "tsx": return "typescript"
        case "rs": return "rust"
        case "rb": return "ruby"
        case "sh", "bash", "zsh": return "bash"
        case "yml", "yaml": return "yaml"
        case "json": return "json"
        case "md", "markdown": return "markdown"
        case "html", "xml", "plist": return "xml"
        case "css": return "css"
        case "java": return "java"
        case "kt": return "kotlin"
        case "c", "h": return "c"
        case "cc", "cpp", "hpp": return "cpp"
        case "cs": return "csharp"
        case "sql": return "sql"
        case "toml", "ini": return "ini"
        case "nix": return "nix"
        default: return nil
        }
    }
}

/// One line as `Text`, coloured per span.
///
/// `Text + Text` nests one level per span, and SwiftUI resolves it recursively, so a huge
/// line (minified JS, a lockfile) overflowed the stack. Neighbouring spans of one colour are
/// merged, and past `maxSpans` the line is shown uncoloured.
func codeText(_ spans: [CodeSpan], defaultColor: Color? = nil) -> Text {
    guard !spans.isEmpty else { return Text(" ") }
    let maxSpans = 200
    var merged: [CodeSpan] = []
    for s in spans {
        if let last = merged.last, last.rgb == s.rgb {
            merged[merged.count - 1] = CodeSpan(text: last.text + s.text, rgb: s.rgb)
        } else {
            merged.append(s)
        }
    }
    func plain(_ str: String) -> Text {
        let t = Text(str)
        return defaultColor.map { t.foregroundColor($0) } ?? t
    }
    if merged.count > maxSpans { return plain(merged.map(\.text).joined()) }
    return merged.reduce(Text("")) { acc, s in
        if let c = s.rgb, c.count == 3 { return acc + Text(s.text).foregroundColor(Color(red: c[0], green: c[1], blue: c[2])) }
        return acc + plain(s.text)
    }
}
