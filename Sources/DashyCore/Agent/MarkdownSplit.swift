import Foundation

/// Where a growing markdown message can be cut so the part before it never changes as text is appended.
public enum MarkdownSplit {
    /// The last blank line outside a code fence: `head` ends before it, `tail` starts after it. Blocks never
    /// span a blank line outside a fence (paragraphs and tables end there), so parsing `head` and `tail`
    /// separately gives the same blocks as parsing the whole text, and `head` stays the same while a reply
    /// streams in, so its parse can be cached. Nil when there is no such line.
    public static func stableCut(_ text: String) -> (head: Substring, tail: Substring)? {
        let u = text.utf8
        var inFence = false
        var cut: (blankStart: String.Index, after: String.Index)?
        var lineStart = u.startIndex
        while lineStart < u.endIndex {
            let lineEnd = u[lineStart...].firstIndex(of: UInt8(ascii: "\n")) ?? u.endIndex
            var i = lineStart
            while i < lineEnd, u[i] == UInt8(ascii: " ") || u[i] == UInt8(ascii: "\t") || u[i] == UInt8(ascii: "\r") {
                i = u.index(after: i)
            }
            if i == lineEnd {
                if !inFence, lineStart > u.startIndex, lineEnd < u.endIndex {
                    cut = (lineStart, u.index(after: lineEnd))
                }
            } else if u[i...].starts(with: "```".utf8) {
                inFence.toggle()
            }
            guard lineEnd < u.endIndex else { break }
            lineStart = u.index(after: lineEnd)
        }
        guard let cut else { return nil }
        // Drop the newline that ends the line before the blank one.
        let headEnd = text.index(before: cut.blankStart)
        return (text[..<headEnd], text[cut.after...])
    }
}
