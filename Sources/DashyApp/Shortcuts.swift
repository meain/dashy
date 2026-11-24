import SwiftUI

/// Every menu-level shortcut, defined once. The menus (`DashyCommands`), the ⇧⌘P palette hints and the Settings →
/// Shortcuts page all read from here, so a key is changed in one place. Bare keys (Review letters, grid keys) live in
/// `ReviewKeymap` and `KeyRouter`; Settings → Shortcuts shows both.
enum Shortcut: CaseIterable {
    case newAgent, quickAgent, palette, goToAgent, filter, nextNeeding
    case archive, undoArchive, nextCard, previousCard, historyBack, historyForward
    case tabAgents, tabSnoozed, tabBookmarks, tabSchedules, tabArchived, tabBoard
    case focusComposer, findChat, findDiff, nextMatch, previousMatch, copyReply, readAloud, cancelTurn
    case review, terminal, popOutTerminal, popOutChat, sidePane
    case notes, newNote, findNote
    case bookmark
    case biggerText, smallerText, actualSize

    private var spec: (key: KeyEquivalent, mods: EventModifiers) {
        let c = EventModifiers.command, s = EventModifiers.shift, o = EventModifiers.option
        switch self {
        case .newAgent: return ("n", c)
        case .quickAgent: return ("n", [c, s])
        case .palette: return ("p", [c, s])
        case .goToAgent: return ("k", c)
        case .filter: return ("f", [c, s])
        case .nextNeeding: return ("j", c)
        case .archive: return ("w", c)
        case .undoArchive: return ("w", [c, s])
        case .nextCard: return ("]", c)
        case .previousCard: return ("[", c)
        case .historyBack: return (.leftArrow, [c, o])
        case .historyForward: return (.rightArrow, [c, o])
        case .tabAgents: return ("1", [c, s])
        case .tabSnoozed: return ("2", [c, s])
        case .tabBookmarks: return ("3", [c, s])
        case .tabSchedules: return ("4", [c, s])
        case .tabArchived: return ("5", [c, s])
        case .tabBoard: return ("6", [c, s])
        case .focusComposer: return ("l", c)
        case .findChat: return ("f", c)
        case .findDiff: return ("f", [c, o])
        case .nextMatch: return ("g", c)
        case .previousMatch: return ("g", [c, s])
        case .copyReply: return ("c", [c, s])
        case .readAloud: return ("l", [c, s])
        case .cancelTurn: return (".", c)
        case .review: return ("d", c)
        case .terminal: return ("`", .control)
        case .popOutTerminal: return ("t", [c, s])
        case .popOutChat: return (.return, [c, s, o])
        case .sidePane: return ("i", [c, o])
        case .notes: return ("j", [c, s])
        case .newNote: return ("n", [c, o])
        case .findNote: return ("p", c)
        case .bookmark: return ("b", [c, s])
        case .biggerText: return ("=", c)
        case .smallerText: return ("-", c)
        case .actualSize: return ("0", c)
        }
    }

    var key: KeyEquivalent { spec.key }
    var modifiers: EventModifiers { spec.mods }

    /// "⇧⌘J", the way menus and the palette show it (⌃ ⌥ ⇧ ⌘ order, as macOS does).
    var label: String {
        var out = ""
        let m = modifiers
        if m.contains(.control) { out += "⌃" }
        if m.contains(.option) { out += "⌥" }
        if m.contains(.shift) { out += "⇧" }
        if m.contains(.command) { out += "⌘" }
        switch key {
        case .leftArrow: out += "←"
        case .rightArrow: out += "→"
        case .return: out += "↩"
        default: out += String(key.character).uppercased()
        }
        return out
    }
}

extension View {
    func shortcut(_ s: Shortcut) -> some View { keyboardShortcut(s.key, modifiers: s.modifiers) }
}
