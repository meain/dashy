import SwiftUI

/// Every keyboard shortcut: the Shortcuts page in Settings.
struct ShortcutsPage: View {
    /// Menu-level keys come from `Shortcut` and Review's bare keys from `ReviewKeymap`, so this page can't drift from
    /// what is bound. Rows with a range or a context ("⌘1–⌘9", "Esc  i a o") stay literal.
    private var groups: [(String, [(String, String)])] {
        func l(_ s: Shortcut...) -> String { s.map(\.label).joined(separator: "  ") }
        typealias R = ReviewKeymap
        func k(_ c: Character) -> String { R.label(c) }
        func pair(_ a: Character, _ b: Character) -> String { "\(k(a))  \(k(b))" }
        return [
        ("Agents", [
            (l(.newAgent), "New agent"),
            (l(.quickAgent), "Quick agent: ask or type a task (a link works). ↩ answers inline or starts a card, ⌘↩ always an agent, ⇧↩ new line"),
            (l(.archive), "Archive the agent on screen (a working one archives when its turn ends)"),
            (l(.undoArchive), "Undo archive (repeat for earlier ones)"),
            ("⌘1–⌘9", "Go to the nth card of the open tab (Snoozed, Bookmarks, Schedules and Archived too)"),
            (l(.previousCard, .nextCard), "Previous and next card of the open tab"),
            (l(.historyBack, .historyForward), "Back and forward through agents you visited"),
            (l(.nextNeeding), "Next agent needing you; when none does, the next finished one you haven't read"),
            (l(.goToAgent), "Go to an agent: type, ↩ go, ⌘↩ message it (then ↩ send and go, ⌘↩ send and stay)"),
            (l(.filter), "Filter the grid"),
            ("⇧⌘1–⇧⌘6", "Agents, Snoozed, Bookmarks, Schedules, Archived, Board"),
            (l(.palette), "Command palette: every action with its key binding, plus notes to open and agents to go to (↩ run, ⌘↩ new note with the typed title). Pin lives here"),
            (l(.bookmark), "Bookmark or unbookmark the agent on screen"),
        ]),
        ("Notes", [
            (l(.notes), "Open the notes drawer on the note you were last on; with the caret elsewhere it focuses the note, again to close (notes save as you type)"),
            (l(.newNote), "New note: opens the drawer on a new note (an empty one is reused); inside the drawer it starts another"),
            (l(.findNote), "Find a note by title or text (↩ open, ⌘↩ new note with that title)"),
            ("⌘W  ⌘[ ⌘]", "Close the tab (the note stays), previous or next note"),
            ("⌥⌘L  ⌥⌘P", "Language of the note, preview markdown"),
            ("Esc  i a o  /", "Vim in a note: Esc for normal mode, i a o to type, / to search, u to undo (off in Settings → System)"),
            ("Click [ ]", "Tick or untick a task (markdown)"),
            ("Double-click tab", "Open that note in its own window (also: drag the tab out, or right-click)"),
        ]),
        ("New agent", [
            ("↑ ↓  ↩", "Project step: move and pick (⌘1–9 jumps, ⌘O browses)"),
            ("⌘[  Esc", "Message step: back to the project list"),
            ("⌘↩  ⇧⌘↩", "Start (or create the schedule), plan for later"),
            ("⌥I  ⌥M  ⌥O  ⌥E", "Cycle isolation, mode, model, effort"),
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
            ("\(k(R.markAndNext))", "Mark the file reviewed and go to the next one"),
            ("\(k(R.markCommit))", "Mark the commit (or range) reviewed and go to the next"),
            ("\(k(R.tickFile))", "Toggle the file's reviewed tick"),
            (pair(R.nextFile, R.previousFile), "Next and previous file"),
            (pair(R.lineDown, R.lineUp), "Line cursor down and up"),
            (pair(R.nextUnreviewedCommit, R.previousUnreviewedCommit), "Next and previous unreviewed commit"),
            (pair(R.nextCommit, R.previousCommit), "Next and previous commit"),
            (pair(R.nextHunk, R.previousHunk), "Next and previous hunk across files"),
            ("\(k(R.comment))  \(k(R.range))", "Comment on the cursor line, start or drop a line range"),
            ("\(k(R.stepper))", "One-file stepper"),
            ("\(k(R.amended))", "Jump to a commit amended since you reviewed it"),
            ("\(k(R.find))  \(Shortcut.findDiff.label)", "Find in the diff (↩ and ⇧↩ step through matches, Esc clears)"),
            (l(.nextMatch, .previousMatch), "Next and previous match in the diff"),
        ]),
        ("Chat", [
            (l(.focusComposer), "Focus the message box"),
            (l(.findChat), "Find in the chat (Return and ⇧Return step through)"),
            (l(.copyReply), "Copy the last reply"),
            (l(.readAloud), "Read the last reply aloud, or stop reading"),
            (l(.cancelTurn), "Cancel the turn"),
            (l(.review), "Review changes"),
            (l(.terminal), "Terminal (\(Shortcut.popOutTerminal.label) pops it out, ⌘T new tab)"),
            (l(.sidePane), "Hide or show the chat pane"),
            (l(.popOutChat), "Pop the chat out into its own window"),
            (l(.biggerText, .smallerText, .actualSize), "Text size"),
            ("Esc", "Back to Overview"),
        ]),
        ]
    }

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
