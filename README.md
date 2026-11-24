# Dashy

Run many Claude Code agents at once, and only look at the ones that need you.

Dashy is a native macOS app (SwiftUI) that talks to Claude Code over the [Agent Client Protocol](https://agentclientprotocol.com) through [`@agentclientprotocol/claude-agent-acp`](https://github.com/agentclientprotocol/claude-agent-acp), with one shared adapter process and one session per agent. Sessions are ordinary Claude Code sessions in `~/.claude`, so `claude --resume` keeps working.

<img src="https://github.com/user-attachments/assets/05da8ce9-8f81-4848-8e06-00bf296d92cd" alt="Dashy overview: a grid of agent cards with two waiting on a permission and a plan approval, and a focused chat with an inline diff on the right" />

## Why

Your attention is the scarce resource. Agents blocked on you float to the top, and you can answer from wherever you are: the transcript, an overview card, the menu bar or a notification. Overview is the only screen, and starting an agent never takes you away from it.

## Features

- **Overview grid** with Agents, Snoozed, Bookmarks, Schedules and Archived tabs (clicking an archived card reads its transcript in the right pane), State / Project / Sort filters, and a chat pane on the right with Thread, Files and Session tabs (the Session tab has Export… to save or copy the chat as HTML or markdown, with tool calls, subagents, thinking, diffs and redaction switches), model, effort and mode menus, that stays beside Review too and pops out into its own window. Drag the pane's edge to resize it (the width is remembered; double-click the edge to reset it). Empty tabs say why, with Clear filters when filters hide everything. The arrow keys move the highlight through the cards on every tab, Schedules, Archived and archived bookmarks included, and ↩ opens the highlighted schedule or archived transcript in the pane.
- **What finished**: next to "N need you" the header shows a quieter purple "N done" for agents that finished a turn you haven't looked at; clicking it goes to the one waiting longest. ⌘J walks the agents that need you and, once none do, these finished ones.
- **Answer in place**: allow or deny permissions, approve plans and answer Claude's multiple-choice questions straight from the card. A long command shows highlighted with "Show full command", the buttons shorten to Allow / Always / Deny when the pane is narrow (the full option on hover), and a URL request shows its link.
- **Reading the chat**: scrolled up, a "↓ Latest" pill jumps back to the bottom (with a dot when something new arrived); turn-end dividers show the clock time and how long the turn ran; "plan 2/4" in the pane header opens the steps; error banners are selectable, show in full on hover, and a prompt error can be dismissed. The scroll position, loaded history and opened tool cards are kept per agent while Dashy runs.

  <img src="https://github.com/user-attachments/assets/8dc56026-0ef9-44e1-85dd-dfd2ea3e884b" alt="Claude asking two questions with options and a code preview, shown beside the agent grid" />

- **When things go wrong mid-turn**: a working agent with no update for 3 minutes shows a neutral "quiet 6m" pill on its card and on the chat's working line (a long build is quiet too). A prompt that fails with a transient error (overloaded, rate limit, network, timeout) gets a Retry on the error banner that sends it once more; sending anything else drops it. After an adapter crash the "interrupted" row offers a Continue chip that sends a short continue prompt; nothing is sent on its own.
- **Queued messages**: a message typed while the agent works shows dimmed with a "queued" chip until Claude takes it in. Hover for Edit (back into the composer, attachments included) or Remove; both ask for a second click, because the adapter can only drop a queued message by cancelling the running turn (your other queued messages go out again, in order).
- **Plan mode**: start an agent in plan mode and approve, reject or tweak the plan before it writes code.
- **Editing a schedule**: the Schedules pane is the editor, with no sheet. Name, prompt, repeat, missed-run policy, project, isolation, model, mode, effort and the Enabled switch are all editable there. Chips and menus save at once, text half a second after you stop typing, anything invalid (a bad cron, a missing folder) is never saved, and "Saved · Undo" puts the previous values back for a few seconds. The card has a hover pencil, double-click and E for a quick name, prompt and repeat edit; a single click still just selects. A timer run that fails to start, or is skipped because the last run is waiting for you, sends a notification; after 3 failures in a row the schedule pauses itself until you resume it. Archived runs in the pane's run list open their transcript. The health bars remember how each run ended even after it archives itself: green done, red error, orange needed you, grey stopped, taller for a dearer run, with the outcome, duration and cost in the tooltip.
- **Planned agents**: park a task as a card that hasn't started. Edit on the card (or E) makes its prompt editable in place, and in the pane you click the prompt to edit it and use the model, mode and effort pills. Edits save as you type, and a click on a card still just selects it.

- **Notes**: ⇧⌘J opens a scratchpad drawer along the bottom, beside the chat pane, on the note you were last on (⌥⌘J opens it on a fresh note, an empty one is reused) with the caret in it. Each note is a plain file named by a random id in Dashy's own data folder (`notes/`), not in any repo, so it also opens in any editor and changes made there show up. The first line is the title. The note is shown as source with syntax colours (markdown included); the footer's language chip (⌥⌘L, typeable) changes its language, which renames the file's extension, and for markdown and HTML a Preview button (⌥⌘P) shows it rendered (HTML in a web view with scripts off, links open in the browser). A click on `[ ]` ticks a task. The editor speaks vim (Settings → System → Notes turns it off): normal, insert, visual and visual-line modes, motions, `d` `c` `y` with counts and text objects, `.` repeat, `u` and ⌃R, `/` and `?` search with `n` `N` `*` `#`, and yanks go to the system clipboard. The caret is a line in insert mode and a block otherwise, and a new (empty) note opens in insert mode; Esc goes to normal mode. Coming back to Dashy lands in the note if the caret was there when you left. A tab shows its full name on hover and its right-click menu has Copy name. Notes save as you type; ⇧⌘J again closes the drawer (or, when the caret is elsewhere, moves it into the note). Recent and pinned notes are tabs along the top (the × closes a tab, never the note; pin from the footer or the tab's menu; ⌘W closes the tab with the caret in a note); ⌘P searches every note by title and text, markdown notes only by default; add `lang:go` (an extension or language name, repeatable, completes as you type, ↩ or ⇥ picks) for other languages or `lang:all` for every one. Notes whose tab was closed count as archived and are left out of the search; add `state:archived` to search only those (`state:active` is the default; both complete like `lang:`) (reopening one brings it back). The tab strip scrolls sideways with a mouse wheel. A thin strip along the bottom of Overview is always there: "Notes" opens the drawer, the chips open it on a pinned or recent note, + starts a new one. A single note can be popped out into its own window (the footer's ↗, a tab's right-click or double-click, or dragging the tab out of the strip); the drawer keeps it as a tab marked ↗, and both edit the same file. The window has a keep-on-top toggle in its footer. Deleting moves the file to `notes/.trash`. Agents can use the notes too, through the `note_list`, `note_read`, `note_create`, `note_edit` and `note_delete` tools of the `dashy` MCP server (a note can be of any file type, for example html, through the `language` argument).

  <img src="https://github.com/user-attachments/assets/0eeb5bba-2259-4bb9-899b-93cfece80dbf" alt="A plan awaiting approval in the focus pane" />

- **Review**: diff with line comments you can send back to the agent (a Comments list under the commits and files lists every comment on the commits in scope, resolved ones too, and a click scrolls the diff to it), a commit-history review and a file browser, for both jj and git, including workspaces. Each file header has a folder button that opens the file in the Files tab (which has Open in editor). Review remembers where you were per agent while Dashy runs: the tab, commit, file, folds and scroll positions of the diff, the file tree and the open file survive switching tabs and going back to Overview. File headers and the file list show A / D / R badges, "old → new" for renames, a mode pill, and a one-line note when a diff has no lines (pure rename, mode change, empty file). Discard asks first and keeps threads you already sent (only the unsent reply goes). The comment composer has Copy lines, and a diff line's context menu copies it. Errors show the meaningful line (full text on hover) with Retry and dismiss. On jj, ticks and comments made on the working copy stay with the change after the agent commits it. The Files tab keeps unsaved edits per file (an orange dot in the tree), reloads a clean open file when a turn ends, and when the agent changed a file under your edits it says "Changed on disk" and offers Reload from disk or Overwrite instead of saving over it.

  <img src="https://github.com/user-attachments/assets/7c23fb43-b29f-4e06-9757-a708b730acb3" alt="Full-window diff review with a pending inline comment and a Send review to agent button" />

- **Menu bar popup** (global hotkey ⌃⌥D) lists agents and sends messages without bringing Dashy forward.

  <img src="https://github.com/user-attachments/assets/ac8f028c-dcd6-4ede-a556-9afb12234e84" alt="Menu bar popup listing agents with their state and pending requests" width="240" />

- **⌘K switcher** jumps to any agent by typing, swaps back to the previous one on an empty ↩, and ⌘↩ turns the field into a message to the highlighted agent.
- **⇧⌘P command palette** lists every action with its key binding (panes, tabs, settings pages, archive, snooze, tag, fork, notes, text size), and notes to open and agents to go to; empty shows recent ones. Overview's filters and sort are rows too: "Filter: Needs you" (each State), "Filter: Project → …" and "Filter: Tag → …" (typed, for the projects and tags present), "Sort by: …" and "Clear filters"; the one in use says so and picking it again clears it. ↩ runs, ⌘↩ makes a note titled with what you typed, destructive rows ask for a second ↩.
- **⇧⌘N quick agent**: type a question or a task (a GitHub link works) and press ↩. A small helper (a hidden haiku session on the shared adapter over ACP, nothing saved, read-only tools) decides. A simple question, including "is this PR merged?", is answered right in the panel with web, `gh` and read-only shell lookups (like "how many archived agents?") and its sources, streaming into a small live area that collapses into the answer; ask again for a follow-up, or ⌘↩ to turn it into an agent. A task becomes a placeholder card in the grid: the helper picks the folder (matching a link to a repo's remote), keeps your defaults unless the task asks for more (opus for search-heavy work, plan mode, a jj workspace for a review) and adds a few lines of context, then the card counts down (Settings → "Quick agent waits", default 10s) with chips to change folder, model, mode, effort and isolation (an edit pauses the clock), Start now or Cancel, and starts a normal agent in the same slot without moving the highlight. ⌘↩ always makes the card, ⌘⇧↩ always answers inline (never a card), ⇧↩ adds a line.
- **Agent tabs** under the title appear once there is something to show: Widgets, Background (running shells with live output), Subagents (a tree of read-only threads, nested helpers included; a divider in the parent's thread marks where each one finished or failed, and a click opens it), Wakeups (what the agent scheduled to wake itself with Claude's `ScheduleWakeup` and `CronCreate`, with a countdown and, for crons, Cancel; a wakeup also puts a "wakes in ~4m" chip on the idle card and a divider in the thread where it fired; the phone has the same tab), Files (changed files, plus a syntax-highlighted editor with line comments; the file list filters by name or, with the Content toggle, searches inside files with ripgrep, with case and regex options, and opens a match at its line; ⌘-click or F12 on an identifier peeks its definition in a box over the editor, found by text rules for Go, Swift, TypeScript/JavaScript, Python, Kotlin, Nix and shell, and ⇧F12 lists its usages) and Links (PRs, tickets and URLs from the chat, with titles and status looked up through `gh`, `jira` and `confluence`).
- **Message board** (the Board tab, ⇧⌘6, with an unread count that also shows on the Dock badge): background and scheduled agents post what you can read later with `board_post` (a one-sentence summary, a markdown body, links, up to three buttons on a decision, a `key` so a repeat post replaces the last one, `board_update` to edit an entry in place without losing its thread, fyi posts expire after 14 days) and the post stays after the agent is archived or deleted. The list is grouped by day with Unread and Done filters, and the entry opens in the right pane with its thread and a reply box (the ↗ pops the content out into a window with a keep-on-top pin and an Open in Board icon; `- [ ]` lines in the body are boxes you can tick, saved with the entry and sent to nobody). Your reply is sent to the agent that posted, which is brought back from the archive if needed (a deleted one gets a new agent in the same project with the entry as context, and Fork does the same on demand); it answers with `board_reply`, or its last message is attached when it forgets. Posting and archiving are separate calls: an agent that is finished calls `archive_when_done` itself. Arrow keys move through the list, `e` marks done, and hovering a row shows done and read/unread buttons. `dashy-cli board` lists, reads, replies to, marks and forks entries from the terminal.
- **Agents can talk back through the `dashy` MCP server**: a live status line and tag on their card, desktop notifications, widgets (compact cards for progress, steps, stats, tables, checklists, callouts and buttons, folded to a one-line summary) and rendered reports in the Widgets tab (each widget pops out into a window with a keep-on-top toggle that stays live with its card), review comments on your diff, a request to open a commit in Review, and `open_file` / `show_comment` to take you to a file or one of their comments in the Review's Files tab (HTML pages they write render there; with several repos in the review the Files tree has a repo menu). The Files tree folds away, and you can create files (`+` or right-click) and move files or folders to the Trash from it. It lists what the repository tracks plus untracked files, leaving out ignored ones (build output, dependencies); the Ignored chip lists every file on disk instead (up to 20,000, with a notice when there are more). Folders without jj or git list everything.
- **Project environment**: agents start inside the project's direnv environment (nix flakes, `use nix`, anything in the `.envrc`), so their commands see the same tools as your shell. A blocked `.envrc` is offered an "Allow", a changed one a "Reload", and Settings can turn it off globally or per project.
- **Project roots** (Settings → Agents): the folders the New Agent project picker and the phone's project list scan for git and jj repos, two levels deep each (default `~/dev`; add `~/worksapces` or anywhere else). Missing folders are skipped.
- **Multi-repo review**: Review covers every directory an agent touched, with per-file and per-commit "reviewed" marks that go stale when the diff changes, syntax highlighting, wrap toggle, expand beyond hunks, generated files (lockfiles, vendored folders, `linguist-generated` from `.gitattributes`) folded and labelled, files changing more than 1,500 lines folded behind a "Large diff — Show" row, and a find field over the diff text (`/`, ⌥⌘F; ⌘G and ⇧⌘G step through matches). Paired removed and added lines mark the words that changed (in Review and in the chat's edit cards, which get syntax colours too). "Ignore whitespace" in the Review header re-diffs without whitespace-only changes (remembered; ticks mean the same in both modes). The diff refreshes quietly during a long turn (every 12 s once the agent has run a tool that could change files) and when Dashy comes to the front, keeping your place and never while you write a comment; the header says when it was last read. A keyboard path covers hunks, a line cursor, ranges, comments, folds and threads (see Keyboard).
- **Pins and tags**: pin agents to a section at the top of Overview, and label cards with a coloured tag.
- **On-device AI** (Apple Intelligence, optional): one-line card summaries, notification text, suggested replies and workspace names. Nothing leaves your Mac.
- **Read replies aloud**: "Listen" under an agent message (or ⇧⌘L for the last reply) speaks it with a macOS voice. The sentence being read gets a soft wash and the word a chip, the chat scrolls along (until you scroll by hand), and a player above the composer has pause, previous and next sentence, a progress bar, a speed chip and stop. Settings → Voice picks the voice (every voice has a ▶ preview; Enhanced and Premium ones are the ones you download in System Settings), the speed from 0.5× to 3× (changes while it reads, pitch kept), the highlight, follow-along and whether code blocks are skipped or announced. Paths, links and hashes are shortened when read; it all runs on the Mac.
- **Keep awake** while agents or their background tasks work, with the display kept on if you like.
- **Idle compaction with undo**: an idle agent on the 1-hour prompt cache is compacted 54 minutes after its last request, so your next message reads a summary instead of rewriting the whole history. The card shows "compacts in 2m" in the last ten minutes, then "compacted · Undo"; the chat row shows the sizes (152K → 13K) and the summary. Undo forks the full history back into a new session (Redo goes back), and files are never touched. Also in the agent menu (Compact Now, Undo, "Don't Compact This Agent When Idle"), `dashy-cli compact`, and Settings → Agents.
- **Phone remote**: an Android app and a web client over WebSocket (Settings → Remote, `dashy-cli remote pair`), reachable away from home over iroh (end-to-end encrypted, public relays, no setup; `iroh/`) or Tailscale. "iroh only" in Settings → Remote binds the listener to 127.0.0.1 so nothing travels unencrypted (LAN and Tailscale access stop). Photos and files from the phone are saved in `/tmp/dashy-remote-uploads/` (owner-only), so a restart clears them. The Android app keeps several paired instances (for example your normal Dashy and the debug one), each with a name you choose, and switches between them from the Agents header. The thread shows your messages in bubbles and the agent's as plain text; tool calls are named lines while the agent works and fold into one summary row once it replies (tap to open the calls, tap a command for its output). The web client has the message board too (the ✉ button on the home screen, with the unread count): list, read an entry with its thread and decision buttons, reply (which wakes the agent) and mark done; the Android app doesn't have it yet. See [docs/agents/remote-protocol.md](docs/agents/remote-protocol.md).
- **Snooze** (moon button on a card, or right-click): hide an agent from Agents until its next message, for 1 or 3 hours, until tomorrow 9:00, next Monday 9:00 or a custom time. It keeps running; a permission request or the time wakes it. The Snoozed tab (⇧⌘2) only appears while something is snoozed.
- **A terminal per session** (context menu or ⌃`), bookmarks that survive archiving, scheduled agents (cron, `every 30m`, last-Friday style specs), images and files (paperclip, paste, or drop anywhere on the agent pane), rewind, summarize from here fork and `/btw` side questions, inline markdown images (a line of only `![alt](path-or-url)` renders as a picture that opens in the image viewer, in agent and user messages) and ` ```mermaid ` diagrams (`make mermaid` installs mermaid.js), an image viewer (click any image in the thread: zoom with pinch or ⌘-scroll, drag to pan, ←/→ through the thread's images, ✕ or Esc to close), and a Copy button on every message (markdown plus rich text on the clipboard) and on code blocks.
- **Code in replies**: fenced code blocks get syntax colours and a small language label when the fence names a language the highlighter knows (```` ```ts ````, ```` ```golang ````, ```` ```shell ````...; others stay plain), coloured off the main thread once a streaming block stops changing. File paths in inline code (`Sources/Foo.swift:42`, `a/b.go:10:3`, `x.rs#L42`, absolute or `~/`) that exist under the agent's working directory or its repo are links: a click opens the file in the Review's Files tab at that line.
- **`dashy://` links** from bookmarks, HTML reports or notes: `dashy://new?project=…&prompt=…` opens the New Agent sheet filled in, `dashy://quick?prompt=…` opens the ⇧⌘N quick-agent panel with the text filled in (↩ lets the helper pick the folder, ⌘↩ starts an agent), `dashy://send?agent=…&text=…` puts the text in that agent's message box, `dashy://open?agent=…` selects it. A link never starts or sends anything by itself; you press ↩. `dashy-cli link new|quick|send|open` prints correctly encoded ones. See [docs/agents/links.md](docs/agents/links.md).
- **`dashy-cli`** to drive the running app from scripts: `agents`, `new`, `send`, `wait`, `approve`, `fork`, `compact`, `btw`, `schedule` and more, including everything the phone can do (`set`, `rename`, `rewind`, `summarize`, `unarchive`, `note`, `new --resume`).
- **One model, mode and effort list** for the New Agent sheet, the quick agent, links, the phone and the CLI. A model or effort level the adapter reports that Dashy doesn't know yet is added to all of them (and remembered for the next launch), so a new model shows up without an update.

Design: [docs/design/design.md](docs/design/design.md). Build plan and status: [docs/plan.md](docs/plan.md). Notes for contributors and agents: [AGENTS.md](AGENTS.md) and [docs/agents/](docs/agents/).

## Install

Grab `Dashy-<version>-macos-arm64.zip` from the [latest release](https://github.com/meain/dashy/releases/latest), unzip it and move `Dashy.app` to `/Applications`. The app is ad-hoc signed, so clear the quarantine flag once:

```sh
xattr -dr com.apple.quarantine /Applications/Dashy.app
```

Then install the pinned ACP adapter (needs node):

```sh
git clone https://github.com/meain/dashy && cd dashy && ./scripts/install-adapter.sh
```

## Requirements

- macOS 15+ on Apple silicon
- node, for the adapter, and `jj` and/or `git`
- a logged-in `claude` CLI; Dashy points the adapter at it via `CLAUDE_CODE_EXECUTABLE`

## Build from source

Needs the Swift toolchain (Xcode or just the CommandLineTools).

```sh
nix develop                 # node, jj, git
./scripts/install-adapter.sh # pinned claude-agent-acp into ~/Library/Application Support/dashy/adapter
./scripts/bundle.sh          # builds build/Dashy.app (use `release` for an optimised build)
open build/Dashy.app
```

Running from the bundle matters: notifications, the Dock badge and the menu bar item need a bundle identifier.

## Development

```sh
./scripts/test.sh                                   # unit tests (swift-testing)
swift build --build-system native                   # everything
.build/debug/dashy --snapshot focus /tmp/focus.png   # render a scene with fixture data
.build/debug/dashy-cli session "Reply with ok" --cwd /tmp/scratch   # dev harness: drive a real agent headlessly
```

Snapshot scenes: `overview`, `widgets` (`widgets-open`, `widgets-gallery`), `notes` (`notes-strip`, `notes-search`, `notes-go`, `notes-preview`), `narrow`, `markdown` (rules, numbered and task lists, quotes, tilde fences), `chatcode` (a highlighted code block with its language label and inline-code file links), `pinned`, `plannededit`, `bookmarks`, `board` (`board-away`), `snoozed`, `schedules`, `newschedule`, `scheduleedit`, `focus`, `imageviewer` (`imageviewer-single`), `tabs` (`tabs-background`, `tabs-subagents`, `tabs-links`, `tabs-files`, `tabs-wakeups`), `summary`, `queued` (quiet pill and dimmed queued messages), `retry` (Retry banner and the Continue chip), `compaction`, `question`, `plan`, `pendingedit`, `longcommand`, `urlrequest`, `reading`, `voice`, `settings-remote` (Settings → Remote with iroh only on, and the Project roots list), `newagent`, `newagent-message`, `newlink`, `review`, `review-multi`, `review-fold`, `review-find`, `review-cursor` (the keyboard cursor on a hunk, with word-level marks), `review-status`, `files`, `files-peek`, `terminal`, `switcher`, `switcher-message`, `palette` (`palette-query`, `palette-confirm`, `palette-filter`), `quickstart`, `quickstart-card`, `quickstart-link`, `menubar`, `menubar-compose`, `menubar-search`, `menubar-more` (the "+N more" row), `nomatch` (Nothing matches with Clear filters), `archived-empty`, `archived` (archived cards with one highlighted and its transcript), `empty`, `icons` (every icon size and colour role).
`dashy-cli` has two kinds of commands. Remote control of the running app: `agents`, `show`, `new` (`--resume SESSION_ID` continues a Claude Code session), `send` (both take `--attach`; an archived agent says to `unarchive` it), `wait`, `approve`, `deny`, `stop`, `begin`, `set` (`--model`, `--mode`, `--effort` on a live agent), `rename`, `rewind` (`--entry ID` or `--turn N`, default the last message), `summarize` (`--entry ID` or `--turn N`), `unarchive`, `note` (`list`, `read`, `create`, `edit`, `delete`, `pin`, `archive`), `fork`, `compact`, `btw`, `bookmark`, `pin`, `board`, `tag`, `env`, `archive`, `delete`, `schedule`, `link` (`new`, `quick`, `send`, `open`), `ping`, `remote`. Dev harness: `handshake`, `prompt`, `session`, `quickask`, `list`, `resume`, `store`, `control`, `shared`, `compactcheck`, and `rewind` and `summarize` without an agent. Run `dashy-cli help` (a bare `dashy-cli` prints it too). An unknown command or a flag the command doesn't take is an error (exit 2), not ignored. Errors go to stderr, also with `--json`, and the exit codes (0 done, 1 failed, 2 usage, 3 needs you, 4 timed out) are the same with `--json`. `--wait` on `new`, `send` and `fork` takes `--timeout SECONDS` like `wait` (default 600). An unknown `--model`, `--mode` or `--effort` is refused instead of quietly running on the default.
Performance: `.build/release/dashy --bench` times the main interactions against your real state (see docs/agents/testing-and-debugging.md).

Notes for this toolchain:

- The default `swiftbuild` backend fails with only CommandLineTools installed, so scripts pass `--build-system native`.
- The macOS 27 SDK implements SwiftUI's `@State` as a macro whose plugin ships only with Xcode. Views use the `@ViewState` alias for the property-wrapper type instead.
- Avoid `.fixedSize(horizontal: false, vertical: true)` on wrapping text inside the split view; it sends AppKit into a constraint-update loop.

## Keyboard

The full list is in Settings → Shortcuts.

| Keys | Action |
|---|---|
| ⌘N | New agent |
| ⇧⌘N | Quick agent: ↩ answers a question inline or starts a task as a card, ⌘↩ always starts an agent, ⌘⇧↩ always answers inline, ⇧↩ new line |
| ⌘J | Highlight the next agent that needs you; when none does, the next finished agent you haven't read |
| ← → ↑ ↓ / ↩ | Move the highlight through the cards of any Overview tab (Schedules, Archived and archived bookmarks too); ↩ opens the highlighted schedule or archived transcript in the pane, and on an agent allows its request or opens the message box |
| ⇧⌘J | Notes drawer: open on the note you were last on; if the drawer is open but not focused it focuses the note, otherwise it closes. Inside: ⌘P find, ⌥⌘N new, ⌥⌘L language, ⌥⌘P preview, ⌘W close tab, ⌘[ ⌘] previous or next note |
| ⌥⌘J | Notes drawer on a new note (an empty one is reused) |
| ⌘K | Go to an agent: type, ↩ goes, ⌘↩ turns the field into a message for the highlighted agent (↩ send and go, ⌘↩ send and stay, ⌥↩ open in composer); empty ↩ = previous agent |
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
| ↑ / ↓ (empty composer) | Step back / forward through the messages you sent to this agent; ↓ past the newest empties it, and typing leaves recall |
| `/btw question` (composer) | Ask a side question in a modal; a throwaway fork answers, follow-ups work, esc closes, "Send to agent" shares the thread |
| ⇧⌘↩ / ⌥⌘↩ / ⇧⌘⌫ | Allow once / always / deny the pending permission |
| 1–9 | Pick an answer to Claude's question (when not typing) |
| m / r / c | In Review: mark the current file reviewed and go to the next unreviewed one / toggle the file's tick / mark the commit (or range) reviewed and move on |
| j / k / n / [ / ] / f / a | In Review: next / previous file, next unreviewed commit, previous / next commit, stepper (one file at a time), jump to a commit amended since you reviewed it |
| } / { / J / K | In Review: next / previous hunk across files (opens a folded file it lands in; skips generated and reviewed files left folded), line cursor down / up |
| v / i / z / ) / ( | In Review: start or drop a line range at the cursor, comment on the cursor line (or range), fold / unfold the cursor's file, next / previous comment thread |

## Layout

```
Sources/DashyCore   ACP client, agent sessions, store/persistence, jj/git, review model (no UI)
Sources/DashyApp    SwiftUI app
Sources/dashy-cli   remote-control CLI for the running app, plus a dev harness for end-to-end checks
Tests/DashyCoreTests
```
