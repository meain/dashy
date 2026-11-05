import SwiftUI

/// Every keyboard shortcut, opened with ? in the grid or ⌘/.
struct ShortcutsSheet: View {
    @Environment(\.dismiss) private var dismiss

    private let groups: [(String, [(String, String)])] = [
        ("Agents", [
            ("⌘N", "New agent"),
            ("⇧⌘N", "Quick agent: ask or type a task (a link works). ↩ answers inline or starts a card, ⌘↩ always an agent, ⇧↩ new line"),
            ("⌘W", "Archive the agent on screen"),
            ("⇧⌘W", "Undo archive (repeat for earlier ones)"),
            ("⌘1–⌘9", "Go to the nth card"),
            ("⌘[  ⌘]", "Previous and next card"),
            ("⌥⌘←  ⌥⌘→", "Back and forward through agents you visited"),
            ("⌘J", "Next agent needing you"),
            ("⌘K", "Go to an agent: type, ↩ go, ⌘↩ message it (then ↩ send and go, ⌘↩ send and stay)"),
            ("⇧⌘F", "Filter the grid"),
            ("⇧⌘1–⇧⌘4", "Agents, Schedules, Bookmarks, Archived"),
            ("⇧⌘P", "Pin or unpin the selected agent"),
        ]),
        ("Notes", [
            ("⌥⌘J", "Open the notes drawer on a new note (an empty one is reused); again to close"),
            ("Esc", "Close the drawer; notes save as you type"),
            ("⌘P", "Find a note by title or text (↩ open, ⌘↩ new note with that title)"),
            ("⌥⌘N  ⌘W", "New note, close the tab (the note stays)"),
            ("⌥⌘L  ⌥⌘P", "Language of the note, preview markdown"),
            ("Click [ ]", "Tick or untick a task (markdown)"),
            ("Double-click tab", "Open that note in its own window (also: drag the tab out, or right-click)"),
        ]),
        ("New agent", [
            ("↑ ↓  ↩", "Project step: move and pick (⌘1–9 jumps, ⌘O browses)"),
            ("⌘P  Esc", "Message step: back to the project list"),
            ("⌘↩  ⇧⌘↩", "Start (or create the schedule), plan for later"),
            ("⌥I  ⌥M  ⌥O  ⌥E", "Cycle isolation, mode, model, effort (⌘1–4 sets mode)"),
            ("⌥R  ⌥A", "Past chats, attach files"),
            ("⌥S  ⌥1–4  ⌥C", "Schedule it, pick the repeat, catch up if missed"),
        ]),
        ("Grid", [
            ("← → ↑ ↓", "Move the highlight"),
            ("Return", "Allow a request, or open the message box"),
            ("Delete", "Reject a request"),
            ("Space", "Focus the message box"),
            ("1–9", "Answer a question"),
            ("?", "This list"),
        ]),
        ("Review", [
            ("m", "Mark the file reviewed and go to the next one"),
            ("c", "Mark the commit (or range) reviewed and go to the next"),
            ("r", "Toggle the file's reviewed tick"),
            ("j  k", "Next and previous file"),
            ("n  ]  [", "Next unreviewed commit, next and previous commit"),
            ("f", "One-file stepper"),
            ("a", "Jump to a commit amended since you reviewed it"),
        ]),
        ("Chat", [
            ("⌘L", "Focus the message box"),
            ("⌘F", "Find in the chat (Return and ⇧Return step through)"),
            ("⇧⌘C", "Copy the last reply"),
            ("⇧⌘L", "Read the last reply aloud, or stop reading"),
            ("⌘.", "Cancel the turn"),
            ("⌘D", "Review changes"),
            ("⌃`", "Terminal"),
            ("⌥⌘I", "Hide or show the chat pane"),
            ("⌥⇧⌘↩", "Pop the chat out into its own window"),
            ("Esc", "Back to Overview"),
        ]),
    ]

    /// A fixed size, so the pop-up doesn't grow with the list: the header stays and the list scrolls.
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Keyboard shortcuts").font(Typo.ui(size: 15, weight: .semibold))
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.dashyBorderless).keyboardShortcut(.cancelAction).help("Close (esc)")
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(groups, id: \.0) { title, rows in
                        VStack(alignment: .leading, spacing: 6) {
                            SectionHeader(title)
                            ForEach(rows, id: \.0) { keys, what in
                                HStack(spacing: 10) {
                                    Kbd(keys).frame(width: 120, alignment: .leading)
                                    Text(what).font(Typo.ui(size: 12.5))
                                    Spacer()
                                }
                            }
                        }
                    }
                }
                .padding(20)
            }
        }
        .frame(width: 480, height: 560)
    }
}
