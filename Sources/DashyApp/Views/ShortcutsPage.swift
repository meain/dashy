import SwiftUI

/// Every keyboard shortcut: the Shortcuts page in Settings.
struct ShortcutsPage: View {
    private let groups: [(String, [(String, String)])] = [
        ("Agents", [
            ("⌘N", "New agent"),
            ("⇧⌘N", "Quick agent: ask or type a task (a link works). ↩ answers inline or starts a card, ⌘↩ always an agent, ⇧↩ new line"),
            ("⌘W", "Archive the agent on screen (a working one archives when its turn ends)"),
            ("⇧⌘W", "Undo archive (repeat for earlier ones)"),
            ("⌘1–⌘9", "Go to the nth card of the open tab (Snoozed, Bookmarks, Schedules and Archived too)"),
            ("⌘[  ⌘]", "Previous and next card of the open tab"),
            ("⌥⌘←  ⌥⌘→", "Back and forward through agents you visited"),
            ("⌘J", "Next agent needing you; when none does, the next finished one you haven't read"),
            ("⌘K", "Go to an agent: type, ↩ go, ⌘↩ message it (then ↩ send and go, ⌘↩ send and stay)"),
            ("⇧⌘F", "Filter the grid"),
            ("⇧⌘1–⇧⌘6", "Agents, Snoozed, Bookmarks, Schedules, Archived, Board"),
            ("⇧⌘P", "Command palette: every action with its key binding, plus notes to open and agents to go to (↩ run, ⌘↩ new note with the typed title). Pin lives here"),
        ]),
        ("Notes", [
            ("⇧⌘J", "Open the notes drawer on the note you were last on; with the caret elsewhere it focuses the note, again to close (notes save as you type)"),
            ("⌥⌘J", "Open the drawer on a new note (an empty one is reused); again to close"),
            ("⌘P", "Find a note by title or text (↩ open, ⌘↩ new note with that title)"),
            ("⌥⌘N  ⌘W  ⌘[ ⌘]", "New note, close the tab (the note stays), previous or next note"),
            ("⌥⌘L  ⌥⌘P", "Language of the note, preview markdown"),
            ("Esc  i a o  /", "Vim in a note: Esc for normal mode, i a o to type, / to search, u to undo (off in Settings → System)"),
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
            ("← → ↑ ↓", "Move the highlight (also through schedules and archived cards)"),
            ("Return", "Allow a request, or open the message box; on a schedule or archived card, open it in the pane"),
            ("Delete", "Reject a request"),
            ("Space", "Focus the message box"),
            ("1–9", "Answer a question"),
        ]),
        ("Review", [
            ("m", "Mark the file reviewed and go to the next one"),
            ("c", "Mark the commit (or range) reviewed and go to the next"),
            ("r", "Toggle the file's reviewed tick"),
            ("j  k", "Next and previous file"),
            ("n  ]  [", "Next unreviewed commit, next and previous commit"),
            ("f", "One-file stepper"),
            ("a", "Jump to a commit amended since you reviewed it"),
            ("/  ⌥⌘F", "Find in the diff (↩ and ⇧↩ step through matches, Esc clears)"),
            ("⌘G  ⇧⌘G", "Next and previous match in the diff"),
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(groups, id: \.0) { title, rows in
                    VStack(alignment: .leading, spacing: 6) {
                        SectionHeader(title)
                        ForEach(rows, id: \.0) { keys, what in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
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
}
