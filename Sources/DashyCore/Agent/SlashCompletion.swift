import Foundation

/// Slash-command completion on plain text: which `/word` the caret is in, what it matches, and how a pick
/// replaces it. Offsets are UTF-16, as in `NSTextView`.
public enum SlashCompletion {
    /// The `/word` the caret is in: it starts the text or follows whitespace, and `range` runs to the end of the word.
    /// `query` is what was typed before the caret, without the slash. Nil when the caret is not inside such a word
    /// (including right before the slash).
    public static func token(in text: String, caret: Int) -> (range: NSRange, query: String)? {
        let ns = text as NSString
        let caret = max(0, min(caret, ns.length))
        var start = caret
        while start > 0, !isSpace(ns.character(at: start - 1)) { start -= 1 }
        guard start < caret, ns.character(at: start) == 0x2F else { return nil }
        var end = caret
        while end < ns.length, !isSpace(ns.character(at: end)) { end += 1 }
        return (NSRange(location: start, length: end - start),
                ns.substring(with: NSRange(location: start + 1, length: caret - start - 1)))
    }

    /// Replaces the word at the caret with `/name ` and returns the new text and caret.
    public static func apply(_ command: AvailableCommand, to text: String, caret: Int) -> (text: String, caret: Int) {
        let insert = "/\(command.name) "
        guard let t = token(in: text, caret: caret) else {
            // No word to replace (the caret moved since the menu opened): insert at the caret.
            let at = max(0, min(caret, (text as NSString).length))
            return ((text as NSString).replacingCharacters(in: NSRange(location: at, length: 0), with: insert), at + insert.utf16.count)
        }
        return ((text as NSString).replacingCharacters(in: t.range, with: insert), t.range.location + insert.utf16.count)
    }

    /// Up to eight commands whose name contains the query; names starting with it come first.
    public static func matches(_ text: String, caret: Int, in all: [AvailableCommand]) -> [AvailableCommand] {
        guard let t = token(in: text, caret: caret) else { return [] }
        let q = t.query.lowercased()
        guard !q.isEmpty else { return Array(all.prefix(8)) }
        let hits = all.filter { $0.name.lowercased().contains(q) }
        let prefixed = hits.filter { $0.name.lowercased().hasPrefix(q) }
        return Array((prefixed + hits.filter { !$0.name.lowercased().hasPrefix(q) }).prefix(8))
    }

    private static func isSpace(_ c: unichar) -> Bool {
        guard let s = Unicode.Scalar(c) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(s)
    }
}
