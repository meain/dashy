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

    /// Groups `urls` (already in order of appearance): groups follow the rule order, links inside a group
    /// keep their order of appearance, and whatever no rule matches goes to a trailing "Other" group.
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

public enum LinkScanner {
    private static let urlRegex = try! NSRegularExpression(pattern: #"https?://[^\s<>"'`\])}]+"#)

    /// Every http(s) URL in `text`, in order, with trailing punctuation and unbalanced `)` trimmed.
    public static func urls(in text: String) -> [String] {
        guard text.contains("http") else { return [] }
        let ns = text as NSString
        return urlRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            var s = ns.substring(with: m.range)
            while let last = s.last, ".,;:!?*_>".contains(last) { s.removeLast() }
            return s.count > 8 ? s : nil
        }
    }
}

/// Finds the links in a transcript as it grows, rescanning only entries whose text changed.
public struct LinkIndex: Sendable {
    private var perEntry: [String: (length: Int, urls: [String])] = [:]
    public private(set) var urls: [String] = []

    public init() {}

    /// Returns true when the list of links changed.
    @discardableResult
    public mutating func update(_ entries: [TranscriptEntry]) -> Bool {
        var seen = Set<String>()
        var all: [String] = []
        var live = Set<String>()
        for e in entries {
            switch e.kind {
            case .user, .agent: break
            default: continue
            }
            live.insert(e.id)
            if perEntry[e.id]?.length != e.text.utf8.count {
                perEntry[e.id] = (e.text.utf8.count, LinkScanner.urls(in: e.text))
            }
            for u in perEntry[e.id]!.urls where seen.insert(u).inserted { all.append(u) }
        }
        if perEntry.count != live.count { perEntry = perEntry.filter { live.contains($0.key) } }
        guard all != urls else { return false }
        urls = all
        return true
    }
}
