import AppKit
import DashyCore
import Highlightr
import SwiftUI

/// A run of one line's text and its colour (nil: the default text colour).
struct CodeSpan: Sendable {
    var text: String
    var rgb: [Double]?
    /// A find-in-diff hit: 1 for a match, 2 for the current one.
    var mark = 0
}

extension CodeSpan {
    /// `spans` with every case-insensitive (smart-case) occurrence of `query` split out and marked.
    nonisolated static func marking(_ spans: [CodeSpan], query: String, current: Bool) -> [CodeSpan] {
        guard !query.isEmpty else { return spans }
        let full = spans.map(\.text).joined() as NSString
        let opts: NSString.CompareOptions = query.contains(where: \.isUppercase) ? [] : [.caseInsensitive]
        var ranges: [NSRange] = []
        var from = 0
        while from < full.length {
            let r = full.range(of: query, options: opts, range: NSRange(location: from, length: full.length - from))
            if r.location == NSNotFound || r.length == 0 { break }
            ranges.append(r)
            from = r.location + r.length
        }
        guard !ranges.isEmpty else { return spans }
        var out: [CodeSpan] = []
        var pos = 0
        for s in spans {
            let ns = s.text as NSString
            let end = pos + ns.length
            var cut = pos
            for r in ranges where r.location < end && r.location + r.length > pos {
                let a = max(r.location, pos), b = min(r.location + r.length, end)
                if a > cut { out.append(CodeSpan(text: ns.substring(with: NSRange(location: cut - pos, length: a - cut)), rgb: s.rgb)) }
                out.append(CodeSpan(text: ns.substring(with: NSRange(location: a - pos, length: b - a)), rgb: s.rgb, mark: current ? 2 : 1))
                cut = b
            }
            if cut < end { out.append(CodeSpan(text: ns.substring(with: NSRange(location: cut - pos, length: end - cut)), rgb: s.rgb)) }
            pos = end
        }
        return out
    }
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

    /// The inside of a `<code>` element for rendered markdown: the text escaped, with a `<span>` per coloured run.
    /// Each span carries both themes as custom properties (`--l`, `--d`) and the page picks one by colour scheme.
    /// Nil when there is nothing to colour.
    func html(_ text: String, info: String) -> String? {
        guard let path = CodeFence.highlightPath(info) else { return nil }
        let light = colors(text, path: path, dark: false)
        let dark = colors(text, path: path, dark: true)
        guard !light.isEmpty else { return nil }
        let ns = text as NSString
        func hex(_ rgb: [Double]) -> String {
            "#" + rgb.map { String(format: "%02x", Int(($0 * 255).rounded())) }.joined()
        }
        var out = ""
        var pos = 0
        for (i, r) in light.enumerated() where r.range.location >= pos && r.range.length > 0 && r.rgb.count == 3 {
            if r.range.location > pos { out += MarkdownHTML.escape(ns.substring(with: NSRange(location: pos, length: r.range.location - pos))) }
            let d = dark.count == light.count && dark[i].range == r.range && dark[i].rgb.count == 3 ? dark[i].rgb : r.rgb
            out += "<span style=\"--l:\(hex(r.rgb));--d:\(hex(d))\">\(MarkdownHTML.escape(ns.substring(with: r.range)))</span>"
            pos = r.range.location + r.range.length
        }
        if pos < ns.length { out += MarkdownHTML.escape(ns.substring(from: pos)) }
        return out
    }

    /// `text` with syntax colours as an `AttributedString` (no fonts, so the view's font applies and the layout
    /// matches the plain text), for chat code blocks. Nil when there is nothing to colour.
    func attributed(_ text: String, path: String, dark: Bool) -> AttributedString? {
        let runs = colors(text, path: path, dark: dark)
        guard !runs.isEmpty else { return nil }
        let ns = text as NSString
        var out = AttributedString()
        var pos = 0
        for r in runs where r.range.location >= pos && r.range.length > 0 && r.rgb.count == 3 {
            if r.range.location > pos { out += AttributedString(ns.substring(with: NSRange(location: pos, length: r.range.location - pos))) }
            var piece = AttributedString(ns.substring(with: r.range))
            piece.foregroundColor = Color(red: r.rgb[0], green: r.rgb[1], blue: r.rgb[2])
            out += piece
            pos = r.range.location + r.range.length
        }
        if pos < ns.length { out += AttributedString(ns.substring(from: pos)) }
        return out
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
        case "dockerfile", "containerfile": return "dockerfile"
        case "cmakelists.txt": return "cmake"
        case "jenkinsfile": return "groovy"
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
        case "json", "jsonc": return "json"
        case "proto": return "protobuf"
        case "php": return "php"
        case "scala", "sc": return "scala"
        case "lua": return "lua"
        case "gradle": return "gradle"
        case "groovy": return "groovy"
        case "graphql", "gql": return "graphql"
        case "dart": return "dart"
        case "ps1": return "powershell"
        case "scss": return "scss"
        case "less": return "less"
        case "ex", "exs": return "elixir"
        case "hs": return "haskell"
        case "m", "mm": return "objectivec"
        case "cmake": return "cmake"
        case "pl", "pm": return "perl"
        case "thrift": return "thrift"
        case "vue", "svelte", "svg", "xaml", "csproj", "props", "xhtml": return "xml"
        case "kts": return "kotlin"
        case "diff", "patch": return "diff"
        case "properties": return "properties"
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

/// Coloured chat code blocks by language, theme and code, so a block scrolled back into view or drawn again
/// never highlights twice. Two generations like `MarkdownCache.Memo`, bounded by count and code size.
@MainActor
enum ChatCodeColors {
    struct Key: Hashable {
        var path: String
        var dark: Bool
        var code: String
    }

    /// Larger blocks stay plain: highlighting them would hold the highlighter for a noticeable time.
    static let sizeLimit = 60_000

    /// nil value: highlighted and found nothing to colour.
    private static var current: [Key: AttributedString?] = [:]
    private static var previous: [Key: AttributedString?] = [:]
    private static var bytes = 0

    /// What is known without highlighting: `.some(nil)` means "stays plain".
    static func cached(_ k: Key) -> AttributedString?? {
        if let v = current[k] { return .some(v) }
        if let v = previous.removeValue(forKey: k) { store(k, v); return .some(v) }
        return nil
    }

    static func colored(_ k: Key) async -> AttributedString? {
        if let v = cached(k) { return v }
        guard k.code.utf8.count <= sizeLimit else { return nil }
        let v = await CodeHighlighter.shared.attributed(k.code, path: k.path, dark: k.dark)
        store(k, v)
        return v
    }

    private static func store(_ k: Key, _ v: AttributedString?) {
        if current.count >= 400 || bytes >= 4 << 20 {
            previous = current
            current = [:]
            bytes = 0
        }
        current[k] = .some(v)
        bytes += k.code.utf8.count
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
        if let last = merged.last, last.rgb == s.rgb, last.mark == s.mark {
            merged[merged.count - 1] = CodeSpan(text: last.text + s.text, rgb: s.rgb, mark: s.mark)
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
        if s.mark > 0 {
            var a = AttributedString(s.text)
            a.backgroundColor = CodeSpan.background(forMark: s.mark)
            if let c = s.rgb, c.count == 3 { a.foregroundColor = Color(red: c[0], green: c[1], blue: c[2]) }
            return acc + Text(a)
        }
        if let c = s.rgb, c.count == 3 { return acc + Text(s.text).foregroundColor(Color(red: c[0], green: c[1], blue: c[2])) }
        return acc + plain(s.text)
    }
}
