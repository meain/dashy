import DashyCore
import SwiftUI

/// Every keyboard shortcut: the Shortcuts page in Settings. The top is the rebindable list (`ShortcutStore.bindings`:
/// menu keys, Review's and the grid's bare keys, the New agent sheet's ⌥ keys); the bottom lists the few keys that
/// stay put because they are navigation inside a picker, text editing or vim.
struct ShortcutsPage: View {
    private static let fixed: [(String, [(String, String)])] = [
        ("Navigation", [
            ("⌘1–⌘9", "Go to the nth card of the open tab (Snoozed, Bookmarks, Schedules and Archived too)"),
            ("← → ↑ ↓", "Move the highlight in the grid (also through schedules and archived cards)"),
            ("Return", "Allow a request, or open the message box; on a schedule or archived card, open it in the pane"),
            ("1–9", "Answer a question"),
            ("Esc", "Back to Overview"),
        ]),
        ("Message box", [
            ("↩  ⌘↩", "Send (queued until the agent's next step while it works), interrupt"),
            ("⌥↩", "Send when no other agent in the repo is busy (one at a time, first in first out)"),
            ("⇧↩", "New line"),
        ]),
        ("New agent sheet", [
            ("↑ ↓  ↩", "Project step: move and pick (⌘1–9 jumps, ⌘O browses)"),
            ("⌘[  Esc", "Message step: back to the project list"),
            ("⌘↩  ⇧⌘↩  ⌥↩", "Start (or create the schedule), plan for later, queue: start when no other agent in the repo is busy"),
            ("⌥1–4", "Pick the schedule repeat"),
        ]),
        ("Notes", [
            ("⌘W  ⌘[ ⌘]", "In a note: close the tab (the note stays), previous or next note (they follow Archive and the card keys)"),
            ("Esc  i a o  /", "Vim in a note: Esc for normal mode, i a o to type, / to search, u to undo (off in Settings → General)"),
            ("Click [ ]", "Tick or untick a task (markdown)"),
            ("Double-click tab", "Open that note in its own window (also: drag the tab out, or right-click)"),
        ]),
    ]

    @ObservedObject private var store = ShortcutStore.shared
    @ViewState private var query = ""
    @ViewState private var onlyConflicts = false

    private var needle: String { query.trimmingCharacters(in: .whitespaces).lowercased() }

    private func matches(_ text: String) -> Bool {
        needle.isEmpty || text.lowercased().contains(needle)
    }

    private static let order = ["Agents", "Tabs", "Chat", "Review", "Notes", "View", "Grid", "New agent"]
    private func groupOrder(_ a: String, _ b: String) -> Bool {
        (Self.order.firstIndex(of: a) ?? 99) < (Self.order.firstIndex(of: b) ?? 99)
    }

    /// A group name for the header: the context's bare keys say so.
    private func header(_ g: String) -> String {
        switch g {
        case "Review": return "Review · bare keys and diff search"
        case "Grid": return "Grid · bare keys"
        case "New agent": return "New agent sheet · ⌥ keys"
        default: return g
        }
    }

    var body: some View {
        let conflicts = store.conflicts
        let rows = ShortcutStore.bindings.filter { b in
            (!onlyConflicts || conflicts[b.id] != nil) && matches(b.searchText)
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    TextField("", text: $query, prompt: Text("Find an action or a key"))
                        .textFieldStyle(.plain).font(Typo.ui(size: 12.5))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line))
                    Button { onlyConflicts.toggle() } label: {
                        Pill(text: "Conflicts \(conflicts.count)", style: onlyConflicts ? .accent : (conflicts.isEmpty ? .plain : .need))
                    }.buttonStyle(.plain)
                }
                if let n = store.notice {
                    Text(n).font(Typo.ui(size: 11.5)).foregroundStyle(Palette.need)
                }
                if !conflicts.isEmpty {
                    Text(conflictSummary(conflicts)).font(Typo.ui(size: 11.5)).foregroundStyle(Palette.need)
                }
                ForEach(Array(Set(rows.map(\.group))).sorted(by: groupOrder), id: \.self) { g in
                    VStack(alignment: .leading, spacing: 4) {
                        SectionHeader(header(g))
                        ForEach(rows.filter { $0.group == g }) { b in row(b, conflicts: conflicts[b.id]) }
                    }
                }
                if rows.isEmpty && !needle.isEmpty { Text("No action or key matches.").font(Typo.ui(size: 12)).foregroundStyle(.secondary) }
                Text("Click a key to record a new one (Esc cancels, × unassigns, ↺ restores the default). Menu keys need ⌘, ⌃ or ⌥; bare keys can't use them. The same key in two different places is fine; two in one place is a conflict.")
                    .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                ForEach(Self.fixed, id: \.0) { title, fixed in
                    let shown = fixed.filter { matches($0.0 + " " + $0.1 + " " + title) }
                    if !shown.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            SectionHeader("\(title) · fixed")
                            ForEach(shown, id: \.0) { keys, what in
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    Kbd(keys).frame(width: 120, alignment: .leading)
                                    Text(what).font(Typo.ui(size: 12.5))
                                    Spacer()
                                }
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .onDisappear { store.stopRecording() }
    }

    private func title(_ id: String) -> String { ShortcutStore.bindings.first { $0.id == id }?.title ?? id }

    private func chordLabel(_ b: KeyBinding) -> String { store.chord(id: b.id, default: b.defaultChord)?.label ?? "" }

    private func conflictSummary(_ c: [String: [String]]) -> String {
        let parts = ShortcutStore.bindings.compactMap { b -> String? in
            guard let others = c[b.id], let first = others.first, b.id < first else { return nil }
            return "\(chordLabel(b)) is used by \(b.title) and \(others.map(title).joined(separator: ", "))"
        }
        return parts.joined(separator: ". ") + "."
    }

    private func row(_ b: KeyBinding, conflicts: [String]?) -> some View {
        let recording = store.recording == b.id
        let bad = conflicts != nil
        let chord = store.chord(id: b.id, default: b.defaultChord)
        return HStack(spacing: 8) {
            Text(b.title).font(Typo.ui(size: 12.5))
            if bad { Text("conflict").font(Typo.ui(size: 10.5)).foregroundStyle(Palette.need) }
            Spacer()
            if store.isChanged(b.id) && !recording {
                Button { store.reset(b.id) } label: { Text("↺").font(Typo.ui(size: 12)).foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help("Back to \(b.defaultChord.label)")
            }
            if chord != nil && !recording {
                Button { store.set(b, nil) } label: { Text("×").font(Typo.ui(size: 12)).foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help("Unassign")
            }
            Button { recording ? store.stopRecording() : store.startRecording(b) } label: {
                Text(recording ? "press keys…" : (chord == nil ? "Assign" : chordLabel(b)))
                    .font(Typo.mono(size: 11))
                    .foregroundStyle(recording ? Color.accentColor : (bad ? Palette.need : (chord == nil ? Color.secondary : Color.primary)))
                    .padding(.horizontal, 6).padding(.vertical, 1.5)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(recording ? Color.accentColor : (bad ? Palette.need : Palette.line),
                                                                           style: StrokeStyle(lineWidth: 1, dash: chord == nil && !recording ? [3] : [])))
            }.buttonStyle(.plain)
        }
    }
}
