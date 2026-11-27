import Foundation

/// Whether an HTML page visibly has something JavaScript could run: a `<script>` tag, an inline `on…=` handler or a `javascript:` URL.
/// Used to show the Scripts toggle as a button; otherwise it lives in the ⋯ menu. A rough scan, not a parser.
public enum HTMLScripts {
    private static let patterns: [NSRegularExpression] = [
        #"<script[\s>/]"#,
        #"<[a-z][^>]*\son[a-z]+\s*="#,
        #"javascript\s*:"#,
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    public static func hasScripts(_ html: String) -> Bool {
        let range = NSRange(html.startIndex..., in: html)
        return patterns.contains { $0.firstMatch(in: html, range: range) != nil }
    }
}
