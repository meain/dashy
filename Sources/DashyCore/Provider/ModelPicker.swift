import Foundation

/// The list behind the model picker for a provider with hundreds of models (opencode lists every vendor's):
/// a search over name and id, then starred and recent models, then the rest grouped by vendor. A short list
/// (Claude's) keeps the plain menu, so `isLong` decides which one a surface shows.
public enum ModelPicker {
    /// More models than this and a surface opens the searchable picker instead of a menu or a cycle.
    public static let longListThreshold = 12

    public static func isLong(_ count: Int) -> Bool { count > longListThreshold }

    public struct Section: Identifiable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var rows: [Row]
    }

    public struct Row: Identifiable, Equatable, Sendable {
        public var id: String { section + "|" + value }
        public var section: String
        public var value: String
        /// The label shown: the model's name without its vendor prefix (the vendor is the section title).
        public var title: String
        public var starred: Bool
        public var current: Bool
    }

    /// "OpenAI" for "OpenAI/GPT-5.4 Fast", else the id's first part ("openai/gpt-5.4" → "openai"), else "Other".
    public static func vendor(_ o: AgentOption) -> String {
        if let i = o.name.firstIndex(of: "/") { return String(o.name[..<i]) }
        if let i = o.value.firstIndex(of: "/") { return String(o.value[..<i]) }
        return "Other"
    }

    /// The name without its vendor, for rows that sit under the vendor's title.
    static func shortName(_ o: AgentOption) -> String {
        if let i = o.name.firstIndex(of: "/") { return String(o.name[o.name.index(after: i)...]) }
        return o.name
    }

    /// Every word of the query is somewhere in the name or id, in any order ("gpt 5 fast"); `-`, `.` and `/` count as spaces.
    public static func matches(_ o: AgentOption, query: String) -> Bool {
        func norm(_ s: String) -> String { s.lowercased().map { "-./_".contains($0) ? " " : $0 }.map(String.init).joined() }
        let words = norm(query).split(separator: " ").map(String.init)
        if words.isEmpty { return true }
        let hay = norm(o.name + " " + o.value)
        return words.allSatisfy { hay.contains($0) }
    }

    public static func sections(_ options: [AgentOption], query: String, starred: [String], recent: [String], current: String) -> [Section] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let byValue = Dictionary(options.map { ($0.value, $0) }, uniquingKeysWith: { a, _ in a })
        func row(_ o: AgentOption, in section: String, short: Bool) -> Row {
            Row(section: section, value: o.value, title: short ? shortName(o) : o.name, starred: starred.contains(o.value), current: o.value == current)
        }
        var out: [Section] = []
        let pool = options.filter { $0.value != "default" && matches($0, query: q) }
        if q.isEmpty, let d = options.first(where: { $0.value == "default" }) {
            out.append(Section(id: "default", title: "", rows: [row(d, in: "default", short: false)]))
        }
        let stars = starred.compactMap { byValue[$0] }.filter { matches($0, query: q) }
        if !stars.isEmpty { out.append(Section(id: "starred", title: "Starred", rows: stars.map { row($0, in: "starred", short: false) })) }
        if q.isEmpty {
            let rec = recent.compactMap { byValue[$0] }.filter { !starred.contains($0.value) }
            if !rec.isEmpty { out.append(Section(id: "recent", title: "Recent", rows: rec.map { row($0, in: "recent", short: false) })) }
        }
        var groups: [String: [AgentOption]] = [:]
        for o in pool where q.isEmpty || !starred.contains(o.value) { groups[vendor(o), default: []].append(o) }
        for v in groups.keys.sorted(by: { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }) {
            out.append(Section(id: "v:" + v, title: v, rows: groups[v]!.map { row($0, in: "v:" + v, short: true) }))
        }
        return out
    }
}
