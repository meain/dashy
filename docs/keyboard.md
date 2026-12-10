# Keyboard

The full list is in Settings → Shortcuts: search by action or key, click a key to record a new one (Esc cancels, × unassigns, ↺ restores the default), and conflicting keys are marked red with a Conflicts filter. Menu keys, Review's and the grid's bare keys and the New agent sheet's ⌥ keys are rebindable (a clash only counts within one place); arrows, Return, Esc, digits and vim stay fixed.

| Keys | Action |
|---|---|
| ⌘N | New agent |
| ⌘J | Highlight the next agent that needs you; when none does, the next finished agent you haven't read |
| ← → ↑ ↓ / ↩ | Move the highlight through the cards of any Overview tab (Schedules, Archived and archived bookmarks too); ↩ opens the highlighted schedule or archived transcript in the pane, and on an agent allows its request or opens the message box |
| ⌘1–⌘9 / ⌘[ ⌘] | Go to the nth card / the previous or next card. On Agents this selects the agent and focuses its message box; on Bookmarks, Schedules and Archived it moves that tab's highlight like the arrow keys |
| ⇧⌘J | Notes drawer: open on the note you were last on; if the drawer is open but not focused it focuses the note, otherwise it closes. Inside: the 🔍 button (or "Find note with filters…" in ⇧⌘P, no key) opens the notes-only picker with `lang:` and `state:` filters, ⌥⌘L language, ⌥⌘P preview, ⌘W close tab, ⌘[ ⌘] previous or next note |
| ⇧⌘N | New note: opens the drawer on a new note (an empty one is reused); with the drawer open it starts another |
| ⌘K, ⌘P | Go to an agent, open or edit a note (Tab edits it in the preview, Esc back), change a setting (⌘↩ flips it or steps its value, ↩ opens its page), or start a task: type, ↩ goes or opens, ⌘↩ turns the field into a message for the highlighted agent (↩ send and go, ⌘↩ send and stay, ⌥↩ open in composer); empty ↩ = previous agent. With no match, ↩ lets the helper answer or start a card, ⌘↩ always starts an agent, ⌘⇧↩ always answers inline, ⇧↩ new line; ⌥⌘↩ starts a task even when something matches |
| ⇧⌘F | Filter agents |
| double-click / space | Focus the highlighted agent's message box in the pane |
| E | Edit the prompt of the highlighted planned agent in place on its card; ⌘↩ done, ⎋ cancel. In the Schedules tab it edits the selected schedule's name, prompt and repeat on its card |
| ⌥⌘I | Toggle the chat pane (Overview and Review) |
| ⌥⇧⌘↩ | Pop the chat out into its own window |
| ⌘D | Review changes |
| ⌘-click / F12 | In the Files tab editor: peek the definition of the identifier (⌥←/⌥→ next candidate, ↩ open it, ⎋ close); ⌃- goes back after opening. ⇧F12 or ⇧⌘-click lists usages. On a laptop keyboard F12 needs fn |
| ⌘+ / ⌘− / ⌘0 | Text size (fonts are in Settings → Appearance) |
| ⌃\` | Terminal drawer (drag its grip to resize; the height is remembered; the Review header's terminal button opens it too); ⌘T new tab, ⇧⌘T pop out |
| ↩ / ⇧↩ / ⌘↩ / esc | Send / newline / interrupt / cancel turn (composer) |
| ↩ / ⌘↩ after `!command` | Run the shell command and send the output to the agent / add it to the context only (composer) |
| ⌥↩ | Queue: send once no other agent in the repo is busy (composer); in the New Agent sheet, create it queued |
| ⌥O (New Agent sheet, message step) | Cycle the model, or for a long list (opencode) open the searchable picker: type to filter, ↑↓ move, ↩ pick, click ☆ to star |
| ⌥P (New Agent sheet, message step) | Cycle the agent (Claude Code, opencode, a custom ACP agent). Only shown once more than one is on in Settings → Providers; switching resets model, mode and effort to that agent's defaults and swaps its Past chats |
| ↩ / ⇧↩ / ⌥↩ / ⇧⌘↩ (New Agent sheet, message step) | Start the agent (or create the schedule) / newline / queue it / plan for later; ⌘↩ still starts too |
| ↑ / ↓ (empty composer) | Step back / forward through the messages you sent to this agent; ↓ past the newest empties it, and typing leaves recall |
| `/btw question` (composer) | Ask a side question in a modal; a throwaway fork answers (it can read files, search and run read-only commands, never change anything), follow-ups work, esc closes, "Send to agent" shares the thread. A bare `/btw` opens the card without asking; "Past (N)" in the card reopens earlier chats, and a follow-up continues one |
| ⇧⌘↩ / ⌥⌘↩ / ⇧⌘⌫ | Allow once / always / deny the pending permission |
| 1–9 | Pick an answer to Claude's question (when not typing) |
| m / r / M | In Review: mark the current file reviewed and go to the next unreviewed one / toggle the file's tick / mark the commit (or range) reviewed and move on |
| J / K / n / N / [ / ] / f / a | In Review: next / previous file, next / previous unreviewed commit, previous / next commit, stepper (one file at a time), jump to a commit amended since you reviewed it |
| } / { / j / k | In Review: next / previous hunk across files (opens a folded file it lands in; skips generated and reviewed files left folded), line cursor down / up |
| v / c / z / ) / ( | In Review: start or drop a line range at the cursor, comment on the cursor line (or range), fold / unfold the cursor's file, next / previous comment thread |
| ↩ / ⌘↩ / ⇧↩ (comment box) | Send now / add to review / newline |
