import Foundation

/// What a span of a note looks like while you type it (Obsidian-style: markup stays in the text but dims).
public enum MDKind: Equatable, Sendable {
    case heading(Int), bold, italic, code, fence, quote, bullet
    case checkbox(done: Bool)
    /// The text of a ticked task.
    case done
    case link
    /// The characters that only mean something to markdown (`#`, `**`, backticks, brackets).
    case markup
}

public struct MDRun: Equatable, Sendable {
    public var range: NSRange
    public var kind: MDKind
    public init(_ range: NSRange, _ kind: MDKind) { self.range = range; self.kind = kind }
}

/// Line-based markdown spans for the notes editor. Pure, so it can be tested without a text view.
public enum MarkdownStyle {
    private static let heading = try! NSRegularExpression(pattern: "^(#{1,6})([ \\t]+)(.*)$")
    private static let quote = try! NSRegularExpression(pattern: "^(>)[ \\t]?")
    private static let list = try! NSRegularExpression(pattern: "^([ \\t]*)([-*+]|\\d+[.)])([ \\t]+)(\\[( |x|X)\\](?=[ \\t]|$))?")
    private static let code = try! NSRegularExpression(pattern: "`([^`\\n]+)`")
    private static let bold = try! NSRegularExpression(pattern: "(\\*\\*|__)(?=\\S)([^\\n]+?)(?<=\\S)\\1")
    private static let italicStar = try! NSRegularExpression(pattern: "(?<![*\\w])\\*(?=[^\\s*])([^*\\n]+?)(?<=[^\\s*])\\*(?![*\\w])")
    private static let italicUnder = try! NSRegularExpression(pattern: "(?<![_\\w])_(?=[^\\s_])([^_\\n]+?)(?<=[^\\s_])_(?![_\\w])")
    private static let link = try! NSRegularExpression(pattern: "\\[([^\\]\\n]+)\\]\\(([^)\\n]+)\\)")

    public static func runs(_ text: String) -> [MDRun] {
        let s = text as NSString
        var out: [MDRun] = []
        var inFence = false
        s.enumerateSubstrings(in: NSRange(location: 0, length: s.length), options: [.byLines, .substringNotRequired]) { _, line, _, _ in
            let str = s.substring(with: line)
            let trimmed = str.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                out.append(MDRun(line, .fence))
                return
            }
            if inFence { out.append(MDRun(line, .fence)); return }

            var body = line   // where inline styling applies
            let l = str as NSString
            if let m = heading.firstMatch(in: str, range: NSRange(location: 0, length: l.length)) {
                let hashes = m.range(at: 1), content = m.range(at: 3)
                out.append(MDRun(shift(NSRange(location: 0, length: hashes.length + m.range(at: 2).length), line), .markup))
                out.append(MDRun(shift(content, line), .heading(hashes.length)))
                body = shift(content, line)
            } else if let m = quote.firstMatch(in: str, range: NSRange(location: 0, length: l.length)) {
                out.append(MDRun(shift(m.range(at: 1), line), .markup))
                let rest = NSRange(location: m.range.length, length: l.length - m.range.length)
                out.append(MDRun(shift(rest, line), .quote))
                body = shift(rest, line)
            } else if let m = list.firstMatch(in: str, range: NSRange(location: 0, length: l.length)) {
                out.append(MDRun(shift(m.range(at: 2), line), .bullet))
                if m.range(at: 4).location != NSNotFound {
                    let box = m.range(at: 4)
                    let ticked = m.range(at: 5).length > 0 && l.substring(with: m.range(at: 5)) != " "
                    out.append(MDRun(shift(box, line), .checkbox(done: ticked)))
                    var rest = NSRange(location: m.range.length, length: l.length - m.range.length)
                    while rest.length > 0, l.character(at: rest.location) == 32 || l.character(at: rest.location) == 9 {
                        rest = NSRange(location: rest.location + 1, length: rest.length - 1)
                    }
                    if ticked, rest.length > 0 { out.append(MDRun(shift(rest, line), .done)) }
                    body = shift(rest, line)
                } else {
                    body = shift(NSRange(location: m.range.length, length: l.length - m.range.length), line)
                }
            }
            inline(s, in: body, into: &out)
        }
        return out
    }

    /// `r` is relative to a line; the result is relative to the whole text.
    private static func shift(_ r: NSRange, _ line: NSRange) -> NSRange {
        NSRange(location: line.location + r.location, length: r.length)
    }

    private static func inline(_ s: NSString, in range: NSRange, into out: inout [MDRun]) {
        guard range.length > 0 else { return }
        var taken: [NSRange] = []
        func free(_ r: NSRange) -> Bool { !taken.contains { NSIntersectionRange($0, r).length > 0 } }

        for m in code.matches(in: s as String, range: range) {
            taken.append(m.range)
            out.append(MDRun(m.range, .code))
            out.append(MDRun(NSRange(location: m.range.location, length: 1), .markup))
            out.append(MDRun(NSRange(location: m.range.location + m.range.length - 1, length: 1), .markup))
        }
        for m in link.matches(in: s as String, range: range) where free(m.range) {
            taken.append(m.range)
            let text = m.range(at: 1)
            out.append(MDRun(text, .link))
            out.append(MDRun(NSRange(location: m.range.location, length: 1), .markup))
            let tail = text.location + text.length
            out.append(MDRun(NSRange(location: tail, length: m.range.location + m.range.length - tail), .markup))
        }
        for m in bold.matches(in: s as String, range: range) where free(m.range) {
            taken.append(m.range)
            let mark = m.range(at: 1).length
            out.append(MDRun(m.range(at: 2), .bold))
            out.append(MDRun(NSRange(location: m.range.location, length: mark), .markup))
            out.append(MDRun(NSRange(location: m.range.location + m.range.length - mark, length: mark), .markup))
        }
        for re in [italicStar, italicUnder] {
            for m in re.matches(in: s as String, range: range) where free(m.range) {
                taken.append(m.range)
                out.append(MDRun(m.range(at: 1), .italic))
                out.append(MDRun(NSRange(location: m.range.location, length: 1), .markup))
                out.append(MDRun(NSRange(location: m.range.location + m.range.length - 1, length: 1), .markup))
            }
        }
    }

    /// Ticks or unticks the task whose `[ ]` contains `index` (a UTF-16 offset). Nil when the offset isn't on a checkbox.
    public static func toggledCheckbox(_ text: String, at index: Int) -> String? {
        for run in runs(text) {
            guard case .checkbox(let done) = run.kind, index >= run.range.location, index <= run.range.location + run.range.length else { continue }
            let mid = NSRange(location: run.range.location + 1, length: 1)
            return (text as NSString).replacingCharacters(in: mid, with: done ? " " : "x")
        }
        return nil
    }
}
