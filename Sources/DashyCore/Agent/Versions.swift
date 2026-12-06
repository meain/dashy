import Foundation

/// One line of a card's conversation. A card starts with one; every rewind, edit-and-resend, summary, compaction undo
/// or fork inside the card adds another, so what was cut is kept instead of orphaned. Each version is a Claude
/// session of its own (rewinding forks the session at the cut), and the card shows one at a time: the one whose
/// `sessionId` is `AgentRecord.sessionId`. Switching loads another session into the same card.
public struct AgentVersion: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var sessionId: String
    /// The version this one was cut from. Nil for the card's first.
    public var parentId: String?
    public var label: String
    public var labelSource: LabelSource
    public var kind: Kind
    public var createdAt: Date
    /// Last time this version was the one on screen (set when it is left).
    public var lastActiveAt: Date
    /// Your messages in it, saved when it is left. The live version counts its transcript instead.
    public var turns: Int?
    /// What it has cost, saved when it is left (a live version reports its own).
    public var cost: Double?
    /// Hidden from the list. Its session log is not touched.
    public var archived: Bool?
    /// Its session log couldn't be loaded (pruned by Claude Code), so it can't be switched to.
    public var gone: Bool?

    public enum Kind: String, Codable, Sendable {
        case original, rewind, edit, fork, summary, compaction
    }

    /// Where the label came from, which says whether anything may replace it.
    public enum LabelSource: String, Codable, Sendable {
        /// "Rewound", "Fork" and so on: replaced by the first message you send in the version.
        case placeholder
        /// The first message sent in it; a small model may improve on it once the first reply is in.
        case firstMessage
        /// Written by the small model.
        case model
        /// Typed by you. Nothing replaces it.
        case user
        /// Set by Dashy ("Before compaction") and never replaced.
        case fixed
    }

    public init(id: String = UUID().uuidString, sessionId: String, parentId: String? = nil, label: String,
                labelSource: LabelSource, kind: Kind, createdAt: Date = Date(), lastActiveAt: Date? = nil,
                turns: Int? = nil)
    {
        self.id = id
        self.sessionId = sessionId
        self.parentId = parentId
        self.label = label
        self.labelSource = labelSource
        self.kind = kind
        self.createdAt = createdAt
        self.lastActiveAt = lastActiveAt ?? createdAt
        self.turns = turns
    }

    enum CodingKeys: String, CodingKey { case id, sessionId, parentId, label, labelSource, kind, createdAt, lastActiveAt, turns, cost, archived, gone }

    /// Tolerant: an unknown kind or label source (a newer build's) falls back instead of dropping the record.
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        sessionId = try c.decode(String.self, forKey: .sessionId)
        parentId = try c.decodeIfPresent(String.self, forKey: .parentId)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        labelSource = (try? c.decodeIfPresent(LabelSource.self, forKey: .labelSource)) ?? .placeholder
        kind = (try? c.decodeIfPresent(Kind.self, forKey: .kind)) ?? .rewind
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        lastActiveAt = try c.decodeIfPresent(Date.self, forKey: .lastActiveAt) ?? createdAt
        turns = try c.decodeIfPresent(Int.self, forKey: .turns)
        cost = try c.decodeIfPresent(Double.self, forKey: .cost)
        archived = try c.decodeIfPresent(Bool.self, forKey: .archived)
        gone = try c.decodeIfPresent(Bool.self, forKey: .gone)
    }

    public var isArchived: Bool { archived == true }
    public var isGone: Bool { gone == true }
}

/// A card made by forking another card's conversation, so it can say so and link back.
public struct ForkOrigin: Codable, Sendable, Hashable {
    public var agentId: UUID
    /// The parent's title when the fork was made (it may have been renamed or archived since).
    public var title: String
    /// How many of the parent's turns the fork carries (0 = it was cut before the first message). Nil on forks
    /// made before this was recorded.
    public var turn: Int?

    public init(agentId: UUID, title: String, turn: Int? = nil) {
        self.agentId = agentId
        self.title = title
        self.turn = turn
    }
}

/// A version in the outline with how deep it sits.
public struct VersionRow: Hashable, Identifiable, Sendable {
    public var version: AgentVersion
    public var depth: Int
    public var isCurrent: Bool
    public var id: String { version.id }
}

extension AgentRecord {
    public var currentVersion: AgentVersion? { versions?.first { $0.sessionId == sessionId } }

    /// What the versions other than `sessionId` cost, from what was saved when each was left.
    public func savedCostOfOtherVersions(excluding sessions: Set<String>) -> Double {
        (versions ?? []).filter { !sessions.contains($0.sessionId) && $0.sessionId != sessionId }.compactMap(\.cost).reduce(0, +)
    }

    /// Versions that aren't hidden.
    public var shownVersions: [AgentVersion] { (versions ?? []).filter { !$0.isArchived } }

    /// The card has more than its first version.
    public var hasVersions: Bool { shownVersions.count > 1 }

    /// Make sure the session on screen is a version, creating the card's first one from the current session when
    /// the list is empty. A session that isn't in a non-empty list (a restart that opened a new one) is added
    /// as a version of its own with no parent.
    @discardableResult
    public mutating func ensureCurrentVersion(now: Date = Date()) -> AgentVersion? {
        guard let sid = sessionId else { return nil }
        if let v = currentVersion { return v }
        let v = AgentVersion(sessionId: sid, label: title, labelSource: .placeholder, kind: .original,
                             createdAt: createdAt, lastActiveAt: now)
        versions = (versions ?? []) + [v]
        return v
    }

    /// Record a branch: the card moved from `oldSessionId` to `newSessionId`. The old session stays as a version
    /// (it is created first if this is the card's first branch) and the new one is its child. Call after the new
    /// session exists; `sessionId` is set by the caller.
    @discardableResult
    public mutating func recordBranch(from oldSessionId: String, to newSessionId: String, kind: AgentVersion.Kind,
                                      leavingTurns: Int, label: String? = nil, labelSource: AgentVersion.LabelSource? = nil,
                                      now: Date = Date()) -> AgentVersion
    {
        var list = versions ?? []
        if !list.contains(where: { $0.sessionId == oldSessionId }) {
            list.append(AgentVersion(sessionId: oldSessionId, label: title, labelSource: .placeholder, kind: .original,
                                     createdAt: createdAt, lastActiveAt: now))
        }
        let leaving = list.firstIndex { $0.sessionId == oldSessionId }!
        list[leaving].lastActiveAt = now
        list[leaving].turns = leavingTurns
        let child = AgentVersion(sessionId: newSessionId, parentId: list[leaving].id,
                                 label: label ?? Self.placeholderLabel(kind), labelSource: labelSource ?? Self.placeholderSource(kind),
                                 kind: kind, createdAt: now)
        list.append(child)
        versions = list
        return child
    }

    /// Record a rewind or an edit: the new session takes the old one's place in the card (its parent, name and kind, so
    /// a card's first version stays first and the title keeps naming it) and what was cut moves under it as a fork,
    /// "Before rewind". Versions that were cut from the old one stay with it.
    @discardableResult
    public mutating func recordReplacement(from oldSessionId: String, to newSessionId: String, kind: AgentVersion.Kind,
                                           leavingTurns: Int, now: Date = Date()) -> AgentVersion
    {
        var list = versions ?? []
        if !list.contains(where: { $0.sessionId == oldSessionId }) {
            list.append(AgentVersion(sessionId: oldSessionId, label: title, labelSource: .placeholder, kind: .original,
                                     createdAt: createdAt, lastActiveAt: now))
        }
        let i = list.firstIndex { $0.sessionId == oldSessionId }!
        let old = list[i]
        let fresh = AgentVersion(sessionId: newSessionId, parentId: old.parentId, label: old.label, labelSource: old.labelSource,
                                 kind: old.kind, createdAt: old.createdAt, lastActiveAt: now)
        list[i].parentId = fresh.id
        list[i].kind = .fork
        list[i].label = "Before rewind"
        list[i].labelSource = .fixed
        list[i].createdAt = now
        list[i].lastActiveAt = now
        list[i].turns = leavingTurns
        list.insert(fresh, at: i)
        versions = list
        return fresh
    }

    /// Note that the version on screen is being left: its turn count, cost and time are kept for the list.
    public mutating func noteLeavingCurrentVersion(turns: Int, cost: Double? = nil, now: Date = Date()) {
        guard let i = versions?.firstIndex(where: { $0.sessionId == sessionId }) else { return }
        versions![i].turns = turns
        if let cost { versions![i].cost = cost }
        versions![i].lastActiveAt = now
    }

    /// This session's record taking over a card: the card-level fields (title, tag, pins, snooze, budget, versions,
    /// compaction marks…) come from `card`, the ones that belong to one conversation (its session, cost, turn
    /// snapshots, the summary waiting to be sent, model, mode, effort, work time) stay.
    public func takingCardFields(from card: AgentRecord) -> AgentRecord {
        var r = card
        r.sessionId = sessionId
        r.cost = cost
        r.turnCosts = turnCosts
        r.turnSnapshots = turnSnapshots
        r.pendingSummary = pendingSummary
        r.model = model
        r.mode = mode
        r.effort = effort
        r.workSeconds = workSeconds
        return r
    }

    public static func placeholderLabel(_ kind: AgentVersion.Kind) -> String {
        switch kind {
        case .original: return "Original"
        case .rewind: return "Rewound"
        case .edit: return "Edited message"
        case .fork: return "Fork"
        case .summary: return "Summarized"
        case .compaction: return "Before compaction"
        }
    }

    static func placeholderSource(_ kind: AgentVersion.Kind) -> AgentVersion.LabelSource {
        kind == .compaction ? .fixed : .placeholder
    }

    /// Change a version through `body`. False when there is no such version.
    @discardableResult
    public mutating func updateVersion(_ id: String, _ body: (inout AgentVersion) -> Void) -> Bool {
        guard let i = versions?.firstIndex(where: { $0.id == id }) else { return false }
        body(&versions![i])
        return true
    }

    /// The card's title with "(fork)" suffixes the adapter added removed, when the first version remembers the title it
    /// had before them ("X (fork) (fork)" back to "X"). Nil when there is nothing to repair.
    public func titleWithoutLeakedForkSuffixes() -> String? {
        guard let root = versions?.first(where: { $0.parentId == nil }), root.labelSource != .user, !root.label.isEmpty,
              !root.label.hasSuffix(" (fork)"), title != root.label, title.hasPrefix(root.label) else { return nil }
        var rest = Substring(title.dropFirst(root.label.count))
        var removed = 0
        while rest.hasPrefix(" (fork)") { rest = rest.dropFirst(" (fork)".count); removed += 1 }
        return rest.isEmpty && removed > 0 ? root.label : nil
    }

    /// The name to show for a version: the card's own title for the first, unless you renamed it.
    public func displayLabel(_ v: AgentVersion) -> String {
        if v.parentId == nil, v.labelSource != .user { return title }
        return v.label.isEmpty ? Self.placeholderLabel(v.kind) : v.label
    }

    /// The outline, depth first: each version's children follow it, oldest first. A hidden version is skipped and
    /// its children move up to its depth, so hiding one never loses another.
    public func versionOutline() -> [VersionRow] {
        let all = versions ?? []
        guard !all.isEmpty else { return [] }
        let ids = Set(all.map(\.id))
        var kids: [String?: [AgentVersion]] = [:]
        for v in all {
            let parent = v.parentId.flatMap { ids.contains($0) ? $0 : nil }
            kids[parent, default: []].append(v)
        }
        for k in kids.keys { kids[k]!.sort { $0.createdAt < $1.createdAt } }
        var rows: [VersionRow] = []
        var seen = Set<String>()
        func walk(_ parent: String?, depth: Int) {
            for v in kids[parent] ?? [] where seen.insert(v.id).inserted {
                if v.isArchived {
                    walk(v.id, depth: depth)
                } else {
                    rows.append(VersionRow(version: v, depth: depth, isCurrent: v.sessionId == sessionId))
                    walk(v.id, depth: depth + 1)
                }
            }
        }
        walk(nil, depth: 0)
        return rows
    }
}

/// Turning messages into short names.
public enum VersionLabel {
    /// A short label from a message: its first non-empty line without markdown marks, cut at a word.
    public static func fromMessage(_ text: String, limit: Int = 44) -> String {
        let marks = CharacterSet(charactersIn: "#>*-`_ \t")
        let line = text.split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: marks) }
            .first { !$0.isEmpty } ?? ""
        let flat = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
        guard flat.count > limit else { return flat }
        let cut = String(flat.prefix(limit))
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) > limit / 2 {
            return String(cut[..<space]) + "…"
        }
        return cut + "…"
    }

    /// The model's reply as a label: first line, quotes and trailing punctuation removed, capped. Nil if unusable.
    public static func clean(_ reply: String, limit: Int = 48) -> String? {
        var s = reply.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`*# \t.:;,"))
        guard s.count >= 2, s.count <= limit * 2 else { return nil }
        return s.count > limit ? String(s.prefix(limit)) + "…" : s
    }
}
