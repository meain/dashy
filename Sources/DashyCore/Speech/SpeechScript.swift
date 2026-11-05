import Foundation
import NaturalLanguage

/// One block of a rendered message, as the transcript draws it: `text` is the block's plain text after
/// inline markdown is applied (what `String(AttributedString.characters)` gives), so offsets into it are
/// character offsets into what is on screen.
public struct SpeechBlock: Sendable, Hashable {
    public enum Kind: Sendable, Hashable { case text, heading, code, table }
    public var kind: Kind
    public var text: String
    public init(kind: Kind, text: String) { self.kind = kind; self.text = text }
}

/// What to do with code blocks and tables.
public enum SpeechCodeMode: String, Sendable, CaseIterable {
    case skip, announce
}

/// A word as shown, and where its spoken form sits in the segment's spoken text.
public struct SpeechWord: Sendable, Hashable {
    /// UTF-16 range in `SpeechSegment.spoken` (what the synthesizer reports).
    public var spoken: Range<Int>
    /// Character range in the block text.
    public var display: Range<Int>
}

/// One sentence (or an announcement such as "Code block") to be spoken.
public struct SpeechSegment: Sendable, Hashable {
    public var block: Int
    /// Character range of the whole sentence in the block text; empty for announcements, which highlight nothing.
    public var sentence: Range<Int>
    public var spoken: String
    public var words: [SpeechWord]
    /// Silence after the segment, in seconds.
    public var pauseAfter: Double
}

/// What the transcript highlights while a segment speaks.
public struct SpeechCursor: Sendable, Hashable {
    public var block: Int
    public var sentence: Range<Int>
    public var word: Range<Int>?
    public init(block: Int, sentence: Range<Int>, word: Range<Int>?) {
        self.block = block; self.sentence = sentence; self.word = word
    }
}

/// Turns a message into sentences to speak. Code is skipped or announced, long paths and URLs are
/// shortened to what a person would say, and every spoken word keeps the range of the word it came from, so the
/// synthesizer's word callbacks land on the right characters in the transcript.
public enum SpeechScript {
    public static func segments(_ blocks: [SpeechBlock], codeMode: SpeechCodeMode = .skip) -> [SpeechSegment] {
        var out: [SpeechSegment] = []
        for (i, b) in blocks.enumerated() {
            switch b.kind {
            case .code, .table:
                guard codeMode == .announce else { continue }
                let word = b.kind == .code ? "Code block." : "Table."
                out.append(SpeechSegment(block: i, sentence: 0..<0, spoken: word, words: [], pauseAfter: 0.3))
            case .text, .heading:
                var segs = sentences(of: b.text, block: i)
                if !segs.isEmpty { segs[segs.count - 1].pauseAfter = b.kind == .heading ? 0.5 : 0.4 }
                out.append(contentsOf: segs)
            }
        }
        return out
    }

    // MARK: Sentences

    private static func sentences(of text: String, block: Int) -> [SpeechSegment] {
        var out: [SpeechSegment] = []
        var lineStart = text.startIndex
        while lineStart <= text.endIndex {
            let lineEnd = text[lineStart...].firstIndex(of: "\n") ?? text.endIndex
            let line = text[lineStart..<lineEnd]
            let tok = NLTokenizer(unit: .sentence)
            tok.string = String(line)
            let lineString = String(line)
            let lineOffset = text.distance(from: text.startIndex, to: lineStart)
            tok.enumerateTokens(in: lineString.startIndex..<lineString.endIndex) { r, _ in
                let sentence = lineString[r]
                let base = lineOffset + lineString.distance(from: lineString.startIndex, to: r.lowerBound)
                if let seg = segment(String(sentence), baseOffset: base, block: block) { out.append(seg) }
                return true
            }
            if lineEnd == text.endIndex { break }
            lineStart = text.index(after: lineEnd)
        }
        return out
    }

    /// `baseOffset` is the character offset of the sentence's first character in the block text.
    private static func segment(_ sentence: String, baseOffset: Int, block: Int) -> SpeechSegment? {
        var spoken = ""
        var words: [SpeechWord] = []
        var first: Int?, last = 0
        // Walk whitespace-separated tokens, remembering where each starts in characters.
        var idx = sentence.startIndex
        var charPos = 0
        while idx < sentence.endIndex {
            if sentence[idx].isWhitespace { idx = sentence.index(after: idx); charPos += 1; continue }
            let start = idx, startChar = charPos
            while idx < sentence.endIndex, !sentence[idx].isWhitespace { idx = sentence.index(after: idx); charPos += 1 }
            let token = String(sentence[start..<idx])
            guard let say = speakable(token) else { continue }
            if first == nil { first = startChar }
            last = charPos
            if !spoken.isEmpty { spoken += " " }
            let lo = spoken.utf16.count
            spoken += say
            words.append(SpeechWord(spoken: lo..<spoken.utf16.count, display: (baseOffset + startChar)..<(baseOffset + charPos)))
        }
        guard let first, !words.isEmpty else { return nil }
        return SpeechSegment(block: block, sentence: (baseOffset + first)..<(baseOffset + last),
                             spoken: spoken, words: words, pauseAfter: 0.12)
    }

    // MARK: Words

    /// What to say for a token, or nil when it is only a symbol (a bullet, a table bar).
    static func speakable(_ raw: String) -> String? {
        var t = raw
        if t.hasPrefix("http://") || t.hasPrefix("https://") || t.hasPrefix("www.") {
            return "link" + trailingPunctuation(of: t)
        }
        if t.allSatisfy({ !$0.isLetter && !$0.isNumber }) {
            if t == "->" || t == "=>" || t == "→" { return "to" }
            return nil
        }
        // A path is said by its last component: "internal/auth/refresh.go" → "refresh dot go".
        if t.contains("/") {
            let trail = trailingPunctuation(of: t)
            let core = String(t.dropLast(trail.count))
            let parts = core.split(separator: "/")
            if let last = parts.last, parts.count > 1 || core.hasPrefix("/") { t = String(last) + trail }
        }
        // A commit hash or change id is not worth spelling out.
        let word = t.trimmingCharacters(in: .punctuationCharacters)
        if word.count >= 7, word.count <= 40, word.allSatisfy({ $0.isHexDigit }), word.contains(where: \.isNumber),
           word.contains(where: \.isLetter) {
            return "a hash" + trailingPunctuation(of: t)
        }
        // "refresh.go" → "refresh dot go"; keep decimals and abbreviations ("1.5", "e.g.") alone.
        t = dotted(t)
        t = t.replacingOccurrences(of: "_", with: " ")
        t = t.replacingOccurrences(of: "`", with: "")
        t = t.replacingOccurrences(of: "*", with: "")
        t = t.replacingOccurrences(of: "~", with: "")
        return t.isEmpty ? nil : t
    }

    private static func trailingPunctuation(of s: String) -> String {
        String(s.reversed().prefix { ".,;:!?)".contains($0) }.reversed())
    }

    /// "refresh.go" → "refresh dot go" when both sides are letters, so a file name is not read as a sentence end.
    private static func dotted(_ s: String) -> String {
        let chars = Array(s)
        guard chars.count > 2 else { return s }
        var out = ""
        for (i, c) in chars.enumerated() {
            if c == ".", i > 0, i < chars.count - 1, chars[i - 1].isLetter, chars[i + 1].isLetter {
                out += " dot "
            } else {
                out.append(c)
            }
        }
        return out
    }
}
