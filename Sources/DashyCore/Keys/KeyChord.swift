import Foundation

/// A key plus modifiers, in a form that is stored, compared and labelled without SwiftUI.
public struct KeyChord: Codable, Hashable, Sendable {
    public static let command = 1, shift = 2, option = 4, control = 8

    /// One character. With modifiers it is lowercase (⇧ is in `flags`); a bare key keeps the case it was typed in
    /// (`J` and `j` are different keys in Review). Arrows, return and the like use their AppKit private-use scalars.
    public var key: String
    public var flags: Int

    public init(key: String, flags: Int) {
        self.key = flags == 0 ? key : key.lowercased()
        self.flags = flags
    }

    public var isBare: Bool { flags == 0 }

    /// "⇧⌘J", in macOS order (⌃ ⌥ ⇧ ⌘); a bare key is just the character.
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
        default: out += isBare ? key : key.uppercased()
        }
        return out
    }

    /// Menu shortcuts need ⌘, ⌃ or ⌥ so they don't swallow typing.
    public var isUsableInMenu: Bool { flags & (Self.command | Self.control | Self.option) != 0 }

    /// A bare key can be any printable character or space or delete, but no ⌘, ⌃ or ⌥ (those are menu keys).
    public var isUsableBare: Bool {
        guard flags == 0, key.count == 1, let u = key.unicodeScalars.first else { return false }
        if key == " " || key == "\u{7F}" { return true }
        return u.value >= 0x21 && !(0xF700...0xF8FF).contains(u.value) && u.value != 0x7F
    }
}

public enum KeyConflicts {
    /// For each id that shares its chord and context with another id, the other ids. Unassigned (nil) chords never
    /// conflict, and the same chord in two contexts (Review's `j`, the grid's `j`) is fine.
    public static func find(_ bindings: [(id: String, context: String, chord: KeyChord?)]) -> [String: [String]] {
        struct Slot: Hashable { var context: String; var chord: KeyChord }
        var bySlot: [Slot: [String]] = [:]
        for b in bindings { if let c = b.chord { bySlot[Slot(context: b.context, chord: c), default: []].append(b.id) } }
        var out: [String: [String]] = [:]
        for ids in bySlot.values where ids.count > 1 {
            for id in ids { out[id] = ids.filter { $0 != id } }
        }
        return out
    }
}
