import AppKit
import DashyCore
import SwiftUI

/// One rebindable action, whatever kind of key it is. `context` scopes conflicts: a Review key and a grid key can be
/// the same letter, two global menu keys can't.
struct KeyBinding: Identifiable {
    let id: String
    let title: String
    let group: String
    let context: String
    let defaultChord: KeyChord

    var searchText: String { "\(title) \(group) \(ShortcutStore.shared.chord(id: id, default: defaultChord)?.label ?? "")".lowercased() }
}

/// The bare keys (and the New agent sheet's ⌥ keys) that are not menu items. Menu keys are `Shortcut`.
enum ContextKey: String, CaseIterable {
    case nextFile = "review.nextFile", previousFile = "review.previousFile", markAndNext = "review.markAndNext"
    case tickFile = "review.tickFile", markCommit = "review.markCommit"
    case nextUnreviewedCommit = "review.nextUnreviewedCommit", previousUnreviewedCommit = "review.previousUnreviewedCommit"
    case previousCommit = "review.previousCommit", nextCommit = "review.nextCommit"
    case stepper = "review.stepper", amended = "review.amended", find = "review.find"
    case nextHunk = "review.nextHunk", previousHunk = "review.previousHunk"
    case lineDown = "review.lineDown", lineUp = "review.lineUp", range = "review.range", comment = "review.comment"
    case fold = "review.fold", nextThread = "review.nextThread", previousThread = "review.previousThread"
    case gridFocus = "grid.focus", gridEdit = "grid.edit", gridReject = "grid.reject"
    case sheetProvider = "sheet.provider", sheetIsolation = "sheet.isolation", sheetMode = "sheet.mode", sheetModel = "sheet.model", sheetEffort = "sheet.effort"
    case sheetResume = "sheet.resume", sheetSchedule = "sheet.schedule", sheetCatchUp = "sheet.catchUp", sheetAttach = "sheet.attach"

    var context: String { String(rawValue.prefix { $0 != "." }) }

    var group: String {
        switch context {
        case "review": return "Review"
        case "grid": return "Grid"
        default: return "New agent"
        }
    }

    /// Bare keys have no ⌘, ⌃ or ⌥; the sheet's keys are ⌥ chords.
    var isBare: Bool { context != "sheet" }

    var title: String {
        switch self {
        case .nextFile: return "Next file"
        case .previousFile: return "Previous file"
        case .markAndNext: return "Mark file reviewed, go to next"
        case .tickFile: return "Toggle file's reviewed tick"
        case .markCommit: return "Mark commit reviewed, go to next"
        case .nextUnreviewedCommit: return "Next unreviewed commit"
        case .previousUnreviewedCommit: return "Previous unreviewed commit"
        case .previousCommit: return "Previous commit"
        case .nextCommit: return "Next commit"
        case .stepper: return "One-file stepper"
        case .amended: return "Jump to amended commit"
        case .find: return "Find in diff (bare key)"
        case .nextHunk: return "Next hunk"
        case .previousHunk: return "Previous hunk"
        case .lineDown: return "Line cursor down"
        case .lineUp: return "Line cursor up"
        case .range: return "Start or drop line range"
        case .comment: return "Comment on cursor line"
        case .fold: return "Fold file"
        case .nextThread: return "Next comment thread"
        case .previousThread: return "Previous comment thread"
        case .gridFocus: return "Focus message box"
        case .gridEdit: return "Edit planned card, schedule or board entry"
        case .gridReject: return "Reject a request"
        case .sheetProvider: return "Cycle agent"
        case .sheetIsolation: return "Cycle isolation"
        case .sheetMode: return "Cycle mode"
        case .sheetModel: return "Cycle model"
        case .sheetEffort: return "Cycle effort"
        case .sheetResume: return "Past chats"
        case .sheetSchedule: return "Schedule it"
        case .sheetCatchUp: return "Catch up if missed"
        case .sheetAttach: return "Attach files"
        }
    }

    var defaultChord: KeyChord {
        let o = KeyChord.option
        switch self {
        case .nextFile: return KeyChord(key: "J", flags: 0)
        case .previousFile: return KeyChord(key: "K", flags: 0)
        case .markAndNext: return KeyChord(key: "m", flags: 0)
        case .tickFile: return KeyChord(key: "r", flags: 0)
        case .markCommit: return KeyChord(key: "M", flags: 0)
        case .nextUnreviewedCommit: return KeyChord(key: "n", flags: 0)
        case .previousUnreviewedCommit: return KeyChord(key: "N", flags: 0)
        case .previousCommit: return KeyChord(key: "[", flags: 0)
        case .nextCommit: return KeyChord(key: "]", flags: 0)
        case .stepper: return KeyChord(key: "f", flags: 0)
        case .amended: return KeyChord(key: "a", flags: 0)
        case .find: return KeyChord(key: "/", flags: 0)
        case .nextHunk: return KeyChord(key: "}", flags: 0)
        case .previousHunk: return KeyChord(key: "{", flags: 0)
        case .lineDown: return KeyChord(key: "j", flags: 0)
        case .lineUp: return KeyChord(key: "k", flags: 0)
        case .range: return KeyChord(key: "v", flags: 0)
        case .comment: return KeyChord(key: "c", flags: 0)
        case .fold: return KeyChord(key: "z", flags: 0)
        case .nextThread: return KeyChord(key: ")", flags: 0)
        case .previousThread: return KeyChord(key: "(", flags: 0)
        case .gridFocus: return KeyChord(key: " ", flags: 0)
        case .gridEdit: return KeyChord(key: "e", flags: 0)
        case .gridReject: return KeyChord(key: "\u{7F}", flags: 0)
        case .sheetProvider: return KeyChord(key: "p", flags: o)
        case .sheetIsolation: return KeyChord(key: "i", flags: o)
        case .sheetMode: return KeyChord(key: "m", flags: o)
        case .sheetModel: return KeyChord(key: "o", flags: o)
        case .sheetEffort: return KeyChord(key: "e", flags: o)
        case .sheetResume: return KeyChord(key: "r", flags: o)
        case .sheetSchedule: return KeyChord(key: "s", flags: o)
        case .sheetCatchUp: return KeyChord(key: "c", flags: o)
        case .sheetAttach: return KeyChord(key: "a", flags: o)
        }
    }

    var chord: KeyChord? { ShortcutStore.shared.chord(id: rawValue, default: defaultChord) }
    /// The key as the router sees it (`nil` when unassigned).
    var character: Character? { chord?.key.first }
    var label: String { chord?.label ?? "" }

    var binding: KeyBinding { KeyBinding(id: rawValue, title: title, group: group, context: context, defaultChord: defaultChord) }

    /// Whether a SwiftUI key press is this key (bare keys only).
    func matches(_ press: KeyPress) -> Bool {
        guard let c = chord, c.isBare else { return false }
        return press.modifiers.intersection([.command, .control, .option]).isEmpty && press.characters == c.key
    }
}

/// The user's rebinds, kept in UserDefaults. Only differences from the default are stored; an empty key means
/// "unassigned". Read from menus, key routers and views, which observe it so a change shows at once.
final class ShortcutStore: ObservableObject, @unchecked Sendable {
    static let shared = ShortcutStore()
    private static let defaultsKey = "shortcutOverrides"

    @Published private(set) var overrides: [String: KeyChord]
    /// The binding waiting for a key press, if any.
    @Published private(set) var recording: String?
    /// Why the last recorded chord was refused.
    @Published var notice: String?
    private var monitor: Any?

    static let bindings: [KeyBinding] = Shortcut.allCases.map(\.binding) + ContextKey.allCases.map(\.binding)

    private init() {
        if let d = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let o = try? JSONDecoder().decode([String: KeyChord].self, from: d) { overrides = o } else { overrides = [:] }
    }

    func chord(id: String, default d: KeyChord) -> KeyChord? {
        guard let o = overrides[id] else { return d }
        return o.key.isEmpty ? nil : o
    }

    func isChanged(_ id: String) -> Bool { overrides[id] != nil }

    func set(_ b: KeyBinding, _ chord: KeyChord?) {
        let c = chord ?? KeyChord(key: "", flags: 0)
        if c == b.defaultChord { overrides[b.id] = nil } else { overrides[b.id] = c }
        save()
    }

    /// Snapshot scenes only: set overrides without touching UserDefaults.
    func previewOverrides(_ o: [String: KeyChord]) { overrides = o }

    func reset(_ id: String) { overrides[id] = nil; save() }

    /// Others that use the same chord in the same context, per binding id.
    var conflicts: [String: [String]] {
        KeyConflicts.find(Self.bindings.map { ($0.id, $0.context, chord(id: $0.id, default: $0.defaultChord)) })
    }

    private func save() {
        if let d = try? JSONEncoder().encode(overrides) { UserDefaults.standard.set(d, forKey: Self.defaultsKey) }
    }

    /// Whether this event is the shortcut (⌘, ⌃, ⌥ and ⇧ must match exactly).
    static func matches(_ e: NSEvent, _ s: Shortcut) -> Bool {
        guard let c = s.chord else { return false }
        return chord(of: e) == c
    }

    static func chord(of e: NSEvent) -> KeyChord? {
        var f = 0
        if e.modifierFlags.contains(.command) { f |= KeyChord.command }
        if e.modifierFlags.contains(.shift) { f |= KeyChord.shift }
        if e.modifierFlags.contains(.option) { f |= KeyChord.option }
        if e.modifierFlags.contains(.control) { f |= KeyChord.control }
        guard let k = e.charactersIgnoringModifiers, !k.isEmpty else { return nil }
        // Only ⇧ held: the character already arrives shifted ("J", "{"), so it is a bare key.
        if f == KeyChord.shift { return KeyChord(key: String(k.prefix(1)), flags: 0) }
        return KeyChord(key: String(k.prefix(1)), flags: f)
    }

    // Recording: swallow the next chord (Esc cancels). Menu and ⌥ keys need ⌘, ⌃ or ⌥; bare keys must not have them.
    func startRecording(_ b: KeyBinding) {
        stopRecording()
        notice = nil
        recording = b.id
        let bare = b.defaultChord.isBare
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            if e.keyCode == 53 { self.stopRecording(); return nil }
            guard let chord = Self.chord(of: e) else { return nil }
            if bare {
                guard chord.isUsableBare else { self.notice = "Use a plain key here, without ⌘, ⌃ or ⌥."; return nil }
            } else {
                guard chord.isUsableInMenu else { self.notice = "Add ⌘, ⌃ or ⌥ so it doesn't catch typing."; return nil }
            }
            self.set(b, chord)
            self.stopRecording()
            return nil
        }
    }

    func stopRecording() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        recording = nil
    }
}

/// Applies a shortcut and re-applies it when the user rebinds it; nothing when it is unassigned.
struct ShortcutModifier: ViewModifier {
    let shortcut: Shortcut
    @ObservedObject private var store = ShortcutStore.shared
    func body(content: Content) -> some View {
        if let c = store.chord(id: shortcut.rawValue, default: shortcut.defaultChord) {
            content.keyboardShortcut(shortcut.key, modifiers: shortcut.modifiers).id(c)
        } else { content }
    }
}

extension View {
    func shortcut(_ s: Shortcut) -> some View { modifier(ShortcutModifier(shortcut: s)) }
}
