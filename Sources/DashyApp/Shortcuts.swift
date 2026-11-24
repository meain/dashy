import SwiftUI
import DashyCore

/// Every menu-level shortcut, defined once. The menus (`DashyCommands`), the ⇧⌘P palette hints and the Settings →
/// Shortcuts page all read from here, so a key is changed in one place. Bare keys (Review letters, grid keys) live in
/// `ReviewKeymap` and `KeyRouter`; Settings → Shortcuts shows both.
enum Shortcut: String, CaseIterable {
    case newAgent, quickAgent, palette, goToAgent, filter, nextNeeding
    case archive, undoArchive, nextCard, previousCard, historyBack, historyForward
    case tabAgents, tabSnoozed, tabBookmarks, tabSchedules, tabArchived, tabBoard
    case focusComposer, findChat, findDiff, nextMatch, previousMatch, copyReply, readAloud, cancelTurn
    case review, terminal, popOutTerminal, popOutChat, sidePane
    case notes, newNote, findNote, noteLanguage, notePreview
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
        case .noteLanguage: return ("l", [c, o])
        case .notePreview: return ("p", [c, o])
        case .bookmark: return ("b", [c, s])
        case .biggerText: return ("=", c)
        case .smallerText: return ("-", c)
        case .actualSize: return ("0", c)
        }
    }

    /// The shipped binding.
    var defaultChord: KeyChord {
        let m = spec.mods
        var f = 0
        if m.contains(.command) { f |= KeyChord.command }
        if m.contains(.shift) { f |= KeyChord.shift }
        if m.contains(.option) { f |= KeyChord.option }
        if m.contains(.control) { f |= KeyChord.control }
        return KeyChord(key: String(spec.key.character), flags: f)
    }

    /// What is bound now: the user's override, the default, or nil when they cleared it.
    var chord: KeyChord? { ShortcutStore.shared.chord(id: rawValue, default: defaultChord) }

    var key: KeyEquivalent { chord.map { KeyEquivalent(Character($0.key)) } ?? spec.key }
    var modifiers: EventModifiers {
        guard let c = chord else { return spec.mods }
        var m = EventModifiers()
        if c.flags & KeyChord.command != 0 { m.insert(.command) }
        if c.flags & KeyChord.shift != 0 { m.insert(.shift) }
        if c.flags & KeyChord.option != 0 { m.insert(.option) }
        if c.flags & KeyChord.control != 0 { m.insert(.control) }
        return m
    }

    /// "⇧⌘J", the way menus and the palette show it; empty when unassigned.
    var label: String { chord?.label ?? "" }

    var title: String {
        switch self {
        case .newAgent: return "New agent"
        case .quickAgent: return "Quick agent"
        case .palette: return "Command palette"
        case .goToAgent: return "Go to agent"
        case .filter: return "Filter the grid"
        case .nextNeeding: return "Next agent needing you"
        case .archive: return "Archive agent"
        case .undoArchive: return "Undo archive"
        case .nextCard: return "Next card"
        case .previousCard: return "Previous card"
        case .historyBack: return "Previous agent"
        case .historyForward: return "Next agent in history"
        case .tabAgents: return "Show Agents"
        case .tabSnoozed: return "Show Snoozed"
        case .tabBookmarks: return "Show Bookmarks"
        case .tabSchedules: return "Show Schedules"
        case .tabArchived: return "Show Archived"
        case .tabBoard: return "Show Board"
        case .focusComposer: return "Focus message box"
        case .findChat: return "Find in chat"
        case .findDiff: return "Find in diff"
        case .nextMatch: return "Next match in diff"
        case .previousMatch: return "Previous match in diff"
        case .copyReply: return "Copy last reply"
        case .readAloud: return "Read last reply aloud"
        case .cancelTurn: return "Cancel turn"
        case .review: return "Review changes"
        case .terminal: return "Terminal"
        case .popOutTerminal: return "Pop out terminal"
        case .popOutChat: return "Pop out chat"
        case .sidePane: return "Hide or show chat pane"
        case .notes: return "Notes drawer"
        case .newNote: return "New note"
        case .findNote: return "Find note"
        case .noteLanguage: return "Note language"
        case .notePreview: return "Preview markdown note"
        case .bookmark: return "Bookmark agent"
        case .biggerText: return "Bigger text"
        case .smallerText: return "Smaller text"
        case .actualSize: return "Actual size"
        }
    }

    var group: String {
        switch self {
        case .newAgent, .quickAgent, .palette, .goToAgent, .filter, .nextNeeding, .archive, .undoArchive, .nextCard,
             .previousCard, .historyBack, .historyForward, .bookmark: return "Agents"
        case .tabAgents, .tabSnoozed, .tabBookmarks, .tabSchedules, .tabArchived, .tabBoard: return "Tabs"
        case .notes, .newNote, .findNote, .noteLanguage, .notePreview: return "Notes"
        case .findDiff, .nextMatch, .previousMatch, .review: return "Review"
        case .biggerText, .smallerText, .actualSize: return "View"
        default: return "Chat"
        }
    }

    /// Search text beyond the title: the group and the current key.
    var searchText: String { "\(title) \(group) \(label)".lowercased() }

    var binding: KeyBinding { KeyBinding(id: rawValue, title: title, group: group, context: "global", defaultChord: defaultChord) }
}

