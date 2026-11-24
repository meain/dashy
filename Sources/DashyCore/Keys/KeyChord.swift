import Foundation

/// A key plus modifiers, in a form that is stored, compared and labelled without SwiftUI.
public struct KeyChord: Codable, Hashable, Sendable {
    public static let command = 1, shift = 2, option = 4, control = 8

    /// One lowercase character; arrows, return and the like use their AppKit private-use scalars.
    public var key: String
    public var flags: Int

    public init(key: String, flags: Int) {
        self.key = key.lowercased()
        self.flags = flags
    }

    /// "⇧⌘J", in macOS order (⌃ ⌥ ⇧ ⌘).
    public var label: String {
        var out = ""
        if flags & Self.control != 0 { out += "⌃" }
        if flags & Self.option != 0 { out += "⌥" }
        if flags & Self.shift != 0 { out += "⇧" }
        if flags & Self.command != 0 { out += "⌘" }
        switch key {
        case "\u{F702}": out += "←"
        case "\u{F703}": out += "→"
        case "\u{F700}": out += "↑"
        case "\u{F701}": out += "↓"
        case "\r": out += "↩"
        case "\t": out += "⇥"
        case "\u{7F}": out += "⌫"
        case " ": out += "Space"
        default: out += key.uppercased()
        }
        return out
    }

    /// Menu shortcuts need ⌘, ⌃ or ⌥ so they don't swallow typing.
    public var isUsableInMenu: Bool { flags & (Self.command | Self.control | Self.option) != 0 }
}

public enum KeyConflicts {
    /// For each id that shares its chord with another id, the other ids. Unassigned (nil) chords never conflict.
    public static func find(_ bindings: [(id: String, chord: KeyChord?)]) -> [String: [String]] {
        var byChord: [KeyChord: [String]] = [:]
        for b in bindings { if let c = b.chord { byChord[c, default: []].append(b.id) } }
        var out: [String: [String]] = [:]
        for ids in byChord.values where ids.count > 1 {
            for id in ids { out[id] = ids.filter { $0 != id } }
        }
        return out
    }
}
