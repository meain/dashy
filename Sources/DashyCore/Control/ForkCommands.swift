import Foundation

/// One card in a fork tree: a live agent or an archived record, and the cards forked from it.
struct ForkNode {
    var id: UUID
    var title: String
    var state: String
    var turns: Int?
    var archived: Bool
    /// How many of the parent's turns this fork carries (nil: unknown, or not a fork).
    var forkTurn: Int?
    var forks: [ForkNode]

    var json: JSONValue {
        var o: [String: JSONValue] = ["id": .string(id.uuidString), "title": .string(title), "state": .string(state),
                                      "archived": .bool(archived), "forks": .array(forks.map(\.json))]
        if let turns { o["turns"] = .int(turns) }
        if let forkTurn { o["forkedAtTurn"] = .int(forkTurn) }
        return .object(o)
    }
}

/// `forks AGENT`: the cards forked from an agent, read from `record.forkedFrom` (set by `fork`).
extension ControlHandler {
    /// Every card with its parent link, live ones first, so a tree can be built either way round.
    struct ForkCard {
        var id: UUID
        var title: String
        var state: String
        var turns: Int?
        var archived: Bool
        var parent: UUID?
        var parentTitle: String?
        var forkTurn: Int?
        var createdAt: Date
    }

    func forkCards() -> [ForkCard] {
        let live = store.agents.filter { !$0.isSubagent }.map {
            ForkCard(id: $0.id, title: $0.title, state: Self.stateName($0), turns: $0.turn, archived: false,
                     parent: $0.record.forkedFrom?.agentId, parentTitle: $0.record.forkedFrom?.title,
                     forkTurn: $0.record.forkedFrom?.turn, createdAt: $0.record.createdAt)
        }
        let old = store.archived.map {
            ForkCard(id: $0.id, title: $0.title, state: "archived", turns: nil, archived: true,
                     parent: $0.forkedFrom?.agentId, parentTitle: $0.forkedFrom?.title,
                     forkTurn: $0.forkedFrom?.turn, createdAt: $0.createdAt)
        }
        return live + old
    }

    func forks(_ args: JSONValue) throws -> JSONValue {
        let cards = forkCards()
        let byId = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var start: ForkCard
        if let s = try? resolve(args), let c = byId[s.id] { start = c } else {
            let r = try resolveArchived(args, activeError: "No agent matches")
            guard let c = byId[r.id] else { throw ControlError("No agent matches \"\(r.title)\"") }
            start = c
        }
        // `root`: climb to the topmost ancestor that still exists.
        if args["root"]?.boolValue == true {
            var seen: Set<UUID> = [start.id]
            while let p = start.parent, let up = byId[p], seen.insert(up.id).inserted { start = up }
        }
        let includeArchived = args["all"]?.boolValue == true
        var children: [UUID: [ForkCard]] = [:]
        for c in cards { if let p = c.parent { children[p, default: []].append(c) } }
        var seen: Set<UUID> = []
        func build(_ c: ForkCard) -> ForkNode {
            seen.insert(c.id)
            return ForkNode(id: c.id, title: c.title, state: c.state, turns: c.turns, archived: c.archived,
                            forkTurn: c.forkTurn, forks: below(c))
        }
        // The visible forks of a card: archived ones are replaced by their own forks unless asked for.
        func below(_ c: ForkCard) -> [ForkNode] {
            (children[c.id] ?? []).sorted { $0.createdAt < $1.createdAt }.flatMap { k -> [ForkNode] in
                guard !seen.contains(k.id) else { return [] }
                if k.archived, !includeArchived { seen.insert(k.id); return below(k) }
                return [build(k)]
            }
        }
        var o = build(start).json.objectValue ?? [:]
        if let p = start.parent {
            o["forkedFrom"] = .object(["id": .string(p.uuidString), "title": .string(byId[p]?.title ?? start.parentTitle ?? ""),
                                       "gone": .bool(byId[p] == nil)])
        }
        return .object(o)
    }
}
