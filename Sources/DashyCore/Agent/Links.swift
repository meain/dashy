import Foundation

/// A named regex that decides which group a link belongs to. Rules are tried in order, so their order
/// in Settings is the order of the groups on the pane.
public struct LinkRule: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    /// Matched against the whole URL.
    public var pattern: String

    public init(id: UUID = UUID(), name: String, pattern: String) {
        self.id = id
        self.name = name
        self.pattern = pattern
    }

    public var regex: NSRegularExpression? { try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) }
    public var isValid: Bool { regex != nil }

    /// What a fresh install starts with. Stable ids so removing one sticks and Reset can tell them apart.
    public static let builtIns: [LinkRule] = [
        LinkRule(id: UUID(uuidString: "00000000-0000-0000-0000-00000000A001")!, name: "Jira",
                 pattern: #"^https?://[^/]+/browse/[A-Z][A-Z0-9]+-\d+|^https?://[^/]+/jira/.*selectedIssue="#),
        LinkRule(id: UUID(uuidString: "00000000-0000-0000-0000-00000000A002")!, name: "Confluence",
                 pattern: #"^https?://[^/]+/wiki/"#),
        LinkRule(id: UUID(uuidString: "00000000-0000-0000-0000-00000000A003")!, name: "Pull requests",
                 pattern: #"^https?://github\.com/[^/]+/[^/]+/pull/\d+"#),
        LinkRule(id: UUID(uuidString: "00000000-0000-0000-0000-00000000A004")!, name: "GitHub issues",
                 pattern: #"^https?://github\.com/[^/]+/[^/]+/issues/\d+"#),
        LinkRule(id: UUID(uuidString: "00000000-0000-0000-0000-00000000A005")!, name: "GitHub",
                 pattern: #"^https?://(gist\.)?github\.com/"#),
        LinkRule(id: UUID(uuidString: "00000000-0000-0000-0000-00000000A006")!, name: "incident.io",
                 pattern: #"^https?://app\.incident\.io/"#),
    ]
}

public struct LinkGroup: Identifiable, Sendable, Hashable {
    public var name: String
    public var urls: [String]
    public var id: String { name }
}

public enum LinkClassifier {
    public static let otherName = "Other"

    /// Groups `urls` (already in the order to show): groups follow the rule order, links inside a group
    /// keep the order given, and whatever no rule matches goes to a trailing "Other" group.
    public static func group(_ urls: [String], rules: [LinkRule]) -> [LinkGroup] {
        let compiled = rules.map { ($0.name, $0.regex) }
        var buckets: [String: [String]] = [:]
        for url in urls {
            let range = NSRange(url.startIndex..., in: url)
            let hit = compiled.first { _, re in re?.firstMatch(in: url, range: range) != nil }?.0 ?? otherName
            buckets[hit, default: []].append(url)
        }
        var order: [String] = []
        for r in rules where !order.contains(r.name) { order.append(r.name) }
        order.append(otherName)
        return order.compactMap { name in buckets[name].map { LinkGroup(name: name, urls: $0) } }
    }

    /// What to call a link: the title the transcript gave it, else the short label guessed from the URL.
    public static func title(_ url: String, titles: [String: String]) -> String { titles[url] ?? label(url) }

    /// A short label for a link: the issue key, `repo#123`, or the last path component.
    public static func label(_ url: String) -> String {
        guard let u = URL(string: url) else { return url }
        let parts = u.pathComponents.filter { $0 != "/" }
        if let key = parts.last(where: { $0.range(of: #"^[A-Z][A-Z0-9]+-\d+$"#, options: .regularExpression) != nil }) { return key }
        if u.host == "github.com", parts.count >= 4, ["pull", "issues"].contains(parts[2]) { return "\(parts[1])#\(parts[3])" }
        if u.host == "github.com", parts.count >= 2, parts.count < 3 { return "\(parts[0])/\(parts[1])" }
        let tail = parts.last ?? u.host ?? url
        return (tail.removingPercentEncoding ?? tail).replacingOccurrences(of: "+", with: " ")
    }
}

/// A URL found in the transcript, with the title the author gave it in markdown (`[title](url)`), if any.
public struct ScannedLink: Sendable, Hashable {
    public var url: String
    public var title: String?
}

public enum LinkScanner {
    private static let urlRegex = try! NSRegularExpression(pattern: #"(?:https?|file)://[^\s<>"'`\])}]+"#)
    /// `[title](url)`. The title can't span lines or contain `]`.
    private static let inlineRegex = try! NSRegularExpression(pattern: #"\[([^\]\n]{1,200})\]\(((?:https?|file)://[^\s<>"'`)\]]+)"#)
    /// `[title]: url` on its own line (a markdown reference definition).
    private static let referenceRegex = try! NSRegularExpression(pattern: #"(?m)^[ ]{0,3}\[([^\]\n]{1,200})\]:\s*<?((?:https?|file)://[^\s<>"'`)\]]+)"#)

    /// Every http(s) URL in `text`, in order, with trailing punctuation and unbalanced `)` trimmed.
    public static func urls(in text: String) -> [String] {
        guard text.contains("http") || text.contains("file://") else { return [] }
        let ns = text as NSString
        return urlRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard let s = trimmed(ns.substring(with: m.range)) else { return nil }
            return s
        }
    }

    /// Like `urls(in:)`, with each link's markdown title. The first title given for a URL wins within a message; a title that
    /// is just the URL again is not a title.
    public static func links(in text: String) -> [ScannedLink] {
        let urls = urls(in: text)
        guard !urls.isEmpty else { return [] }
        var titles: [String: String] = [:]
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        let matches = (inlineRegex.matches(in: text, range: all) + referenceRegex.matches(in: text, range: all))
            .sorted { $0.range.location < $1.range.location }
        for m in matches {
            guard let url = trimmed(ns.substring(with: m.range(at: 2))), titles[url] == nil,
                  let title = cleanTitle(ns.substring(with: m.range(at: 1))) else { continue }
            titles[url] = title
        }
        return urls.map { ScannedLink(url: $0, title: titles[$0]) }
    }

    private static func trimmed(_ url: String) -> String? {
        var s = url
        while let last = s.last, ".,;:!?*_>".contains(last) { s.removeLast() }
        return s.count > 8 ? s : nil
    }

    /// Drops code ticks and emphasis markers, and anything that is only a URL.
    private static func cleanTitle(_ raw: String) -> String? {
        var t = raw.trimmingCharacters(in: .whitespaces)
        for marker in ["`", "**", "__"] { t = t.replacingOccurrences(of: marker, with: "") }
        t = t.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !t.hasPrefix("http://"), !t.hasPrefix("https://"), !t.hasPrefix("file://") else { return nil }
        return t
    }
}

/// One link as the Links tab shows it: once, placed by its last mention, titled by the latest mention that had a title.
public struct LinkItem: Sendable, Hashable, Identifiable {
    public var url: String
    public var title: String?
    /// When, and in which turn, the link was last mentioned.
    public var lastDate: Date
    public var lastTurn: Int
    public var count: Int
    public var id: String { url }
}

/// Finds the links in a transcript as it grows, rescanning only entries whose text changed.
public struct LinkIndex: Sendable {
    private var perEntry: [String: (length: Int, links: [ScannedLink])] = [:]
    /// Every link once, newest mention first.
    public private(set) var items: [LinkItem] = []
    /// The turn of the newest user or agent message.
    public private(set) var latestTurn = 0
    public var urls: [String] { items.map(\.url) }
    /// Markdown titles by URL: the latest one given anywhere in the transcript.
    public var titles: [String: String] { items.reduce(into: [:]) { if let t = $1.title { $0[$1.url] = t } } }

    public init() {}

    /// Returns true when the list of links, or any title, changed.
    @discardableResult
    public mutating func update(_ entries: [TranscriptEntry]) -> Bool {
        var found: [String: LinkItem] = [:]
        var lastSeen: [String: Int] = [:]
        var position = 0
        var turn = 0
        var live = Set<String>()
        for e in entries {
            switch e.kind {
            case .user, .agent: break
            default: continue
            }
            live.insert(e.id)
            turn = e.turn
            if perEntry[e.id]?.length != e.text.utf8.count {
                perEntry[e.id] = (e.text.utf8.count, LinkScanner.links(in: e.text))
            }
            for l in perEntry[e.id]!.links {
                position += 1
                lastSeen[l.url] = position
                var item = found[l.url] ?? LinkItem(url: l.url, title: nil, lastDate: e.date, lastTurn: e.turn, count: 0)
                item.count += 1
                item.lastDate = e.date
                item.lastTurn = e.turn
                if let t = l.title { item.title = t }
                found[l.url] = item
            }
        }
        if perEntry.count != live.count { perEntry = perEntry.filter { live.contains($0.key) } }
        let next = found.values.sorted { lastSeen[$0.url]! > lastSeen[$1.url]! }
        guard next != items || turn != latestTurn else { return false }
        items = next
        latestTurn = turn
        return true
    }
}
