import Foundation

/// One matching line of a content search.
public struct ContentHit: Sendable, Equatable, Identifiable {
    public var path: String
    public var line: Int
    public var text: String
    /// Character ranges of the matches inside `text`.
    public var ranges: [Range<Int>]
    public var id: String { "\(path):\(line)" }

    public init(path: String, line: Int, text: String, ranges: [Range<Int>]) {
        self.path = path; self.line = line; self.text = text; self.ranges = ranges
    }
}

public struct ContentSearchResult: Sendable, Equatable {
    public var hits: [ContentHit] = []
    /// True when [ContentSearch.maxHits] cut the list short.
    public var truncated = false
    public init(hits: [ContentHit] = [], truncated: Bool = false) { self.hits = hits; self.truncated = truncated }
}

/// Text search over a folder's files: ripgrep when it is installed, `grep` otherwise.
public enum ContentSearch {
    public static let maxHits = 500
    static let skippedDirs = [".git", ".jj", "node_modules"]

    /// `globs` limit the files searched (`*.go`); `wholeWord` only matches the query as a word.
    public static func search(root: String, query: String, caseSensitive: Bool, regex: Bool,
                              wholeWord: Bool = false, globs: [String] = []) async throws -> ContentSearchResult
    {
        let q = query
        guard !q.trimmingCharacters(in: .whitespaces).isEmpty else { return ContentSearchResult() }
        if ShellEnvironment.shared.which("rg") != nil {
            var args = ["--json", "--hidden", "--max-count", "50", "--max-filesize", "1M", "--max-columns", "300", "--max-columns-preview"]
            for d in skippedDirs { args += ["--glob", "!\(d)"] }
            for g in globs { args += ["--glob", g] }
            if !caseSensitive { args.append("--ignore-case") }
            if !regex { args.append("--fixed-strings") }
            if wholeWord { args.append("--word-regexp") }
            args += ["--", q]
            // rg exits 1 for "no matches" and 2 for a bad pattern (stderr explains); both leave stdout parseable.
            let out = try await Shell.run("rg", args, cwd: root, allowFailure: true)
            return parseRipgrep(out)
        }
        var args = ["-rInH", "--binary-files=without-match"]
        for d in skippedDirs { args.append("--exclude-dir=\(d)") }
        for g in globs where !g.hasPrefix("!") { args.append("--include=\(g)") }
        if !caseSensitive { args.append("-i") }
        if wholeWord { args.append("-w") }
        args.append(regex ? "-E" : "-F")
        args += ["-e", q, "."]
        let out = try await Shell.run("grep", args, cwd: root, allowFailure: true)
        return parseGrep(out, query: q, caseSensitive: caseSensitive, regex: regex)
    }

    /// Parses `rg --json`: only "match" messages matter. Submatch offsets are UTF-8 bytes.
    static func parseRipgrep(_ out: String) -> ContentSearchResult {
        var result = ContentSearchResult()
        for raw in out.split(separator: "\n") {
            guard let data = raw.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  obj["type"] as? String == "match",
                  let d = obj["data"] as? [String: Any],
                  let path = (d["path"] as? [String: Any])?["text"] as? String,
                  let line = d["line_number"] as? Int,
                  let rawText = (d["lines"] as? [String: Any])?["text"] as? String else { continue }
            if result.hits.count >= maxHits { result.truncated = true; break }
            let text = rawText.trimmingCharacters(in: .newlines)
            let utf8 = Array(text.utf8)
            var ranges: [Range<Int>] = []
            for sm in (d["submatches"] as? [[String: Any]]) ?? [] {
                guard let s = sm["start"] as? Int, let e = sm["end"] as? Int, s <= e, e <= utf8.count else { continue }
                let lo = String(decoding: utf8[..<s], as: UTF8.self).count
                let hi = String(decoding: utf8[..<e], as: UTF8.self).count
                if hi > lo { ranges.append(lo..<hi) }
            }
            result.hits.append(ContentHit(path: path, line: line, text: text, ranges: ranges))
        }
        return result
    }

    /// Parses `grep -rnH` output (`./path:line:text`), then finds the match ranges ourselves.
    static func parseGrep(_ out: String, query: String, caseSensitive: Bool, regex: Bool) -> ContentSearchResult {
        var result = ContentSearchResult()
        let re = regex ? try? NSRegularExpression(pattern: query, options: caseSensitive ? [] : [.caseInsensitive]) : nil
        for raw in out.split(separator: "\n") {
            let parts = raw.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, let line = Int(parts[1]) else { continue }
            if result.hits.count >= maxHits { result.truncated = true; break }
            var path = String(parts[0])
            if path.hasPrefix("./") { path.removeFirst(2) }
            let text = String(parts[2].prefix(300))
            var ranges: [Range<Int>] = []
            let ns = text as NSString
            if let re {
                for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) where m.range.length > 0 {
                    ranges.append(characterRange(m.range, in: text))
                }
            } else {
                var from = text.startIndex
                let opts: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
                while let r = text.range(of: query, options: opts, range: from..<text.endIndex) {
                    ranges.append(text.distance(from: text.startIndex, to: r.lowerBound)..<text.distance(from: text.startIndex, to: r.upperBound))
                    from = r.upperBound
                }
            }
            result.hits.append(ContentHit(path: path, line: line, text: text, ranges: ranges))
        }
        return result
    }

    private static func characterRange(_ r: NSRange, in s: String) -> Range<Int> {
        guard let sr = Range(r, in: s) else { return 0..<0 }
        return s.distance(from: s.startIndex, to: sr.lowerBound)..<s.distance(from: s.startIndex, to: sr.upperBound)
    }
}
