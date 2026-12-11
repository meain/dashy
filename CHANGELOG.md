# Changelog

## 3.0.0

Dashy now runs more than Claude. OpenCode is a first-class provider, and the pieces around it (models, modes, defaults, health, schedules, the phone, the CLI) all understand which agent a card is for. 44 changes since 2.0.0.

### Highlights

- **Multiple providers**: pick Claude or OpenCode per agent. Each provider has its own runtime, model/mode/effort lists, defaults, and a Health row that checks its path, version and sign-in.
- **OpenCode permission modes**: Manual, Accept edits, Plan and Allow all, defined in the process config (Allow all stays off the phone). Quick helper runs read-only.
- **One permission vocabulary**: Manual, Accept edits, Plan, Full access and Auto (Claude only), mapped to the right Claude mode or OpenCode agent. The top level is "Bypass permissions" for both.
- **Provider-aware everywhere**: new agents, schedules, `dashy://new` links, the `dashy` MCP tools and `dashy-cli` all take a provider; options are validated per provider.
- **Searchable model picker**: long model lists get search, stars and recents on the Mac sheet, Settings and Android. `list_agent_options` lets an agent see what `new_agent` accepts.

### Working with agents

- Agent choice on the New Agent sheet and on the phone, with agent badges and an Agent filter on cards. An explicit Claude request is kept.
- Schedules and the quick agent follow their provider and model, with a routing prompt per provider.
- New Agent sheet: ↩ starts, ⇧↩ inserts a newline, like the composer.
- Effort is its own menu segment in the model capsule; a setting can hide it, and it always shows when the agent supports it.
- Claude's level names in the mode menu, in the same order as the sheet; no agent name on Overview cards.

### Review, chat and polish

- Review comments pane collapses to a rail (opens collapsed) and is resizable; the Files tree is resizable too.
- Resolved comment rows on one line; Enter sends comments.
- Follow-up threads in chat cards, with a multi-line reply box (Enter sends). Review and agent-message chat cards.
- Wide ⌘K with a live preview; answer questions and plan approvals from the ⌘K preview.
- Custom snooze picker with a week strip, month view and time chips.

### Performance

- Faster chat open: newest entries load first on open and on agent switch.
- Cached header layout per width and shared measured text heights.
- Faster session log reads.

### Fixes

- OpenCode tool calls normalised so reads, edits and commands render like Claude's.
- OpenCode "build" agent hidden from mode lists (it only appears while a session is on it).
- Switching to a folder added with `+` works.
- Transcript text and output collapsed to one accessibility element.
- Widget table cells wrap and rows stack when narrow.


## 2.0.0

The biggest release since 1.0: agents that run in parallel versions, a command palette and switcher, a message board, notes, a full Android app and a rebuilt Settings. Roughly 630 changes since 1.0.0; these are the ones you will notice.

### Highlights

- **⌘K and ⇧⌘P**: one box for agents, notes and new tasks, and a command palette with every action, filters and sort.
- **Quick agent**: type a question or task; a small helper answers inline or sets up a card (folder, model, mode) with a countdown.
- **Versions run side by side**: rewind, edit, summarize and fork keep what they cut, and each version keeps working while you look at another.
- **Message board**: background and scheduled agents post results you read later, with decision buttons and replies that wake the agent.
- **Notes**: a scratchpad drawer with tabs, search, vim keys, markdown/HTML preview and pop-out windows. Agents can use them too.
- **Android app**: pair your phone and do nearly everything the Mac does, over iroh (end-to-end encrypted) or Tailscale.
- **Settings revamp**: grouped sidebar, one-sentence help on every setting, "Show me" pictures, search, and a Health page.
- **Welcome tour**: a fresh install offers a guided tour run by an agent in its own scratch folder.

### Working with agents

- Plan mode, planned agents with a start time, and a Later section for snoozed and timed agents.
- Queue a message behind the repo's other agents (⌥↩).
- `!command` runs a shell command from the composer, with a live output card and Cancel.
- Focus mode folds each run of tool calls into one quiet line.
- `/btw` side questions in a throwaway fork, with read-only tools.
- Budgets per agent and per schedule run; idle compaction with Undo; a breakdown of what fills the context.
- Retry on transient errors and a Continue chip after an adapter crash.
- Quick replies you can edit, a chat rail with a tick per message, and "Next finished" with ⌘J.

### Review and files

- Diff review with word-level marks, a keyboard path through hunks and comments, find in diff, ignore whitespace and multi-repo support.
- Files tab: content search with ripgrep, peek definition and find usages, create and delete files.
- File popup from chat, a Share QR code for phones, and comments on selected text in rendered HTML and markdown.
- Syntax colours in chat code blocks; file paths in replies are links.
- Inline images and mermaid diagrams (bundled renderer, nothing to install), with an image viewer.

### Agents talk back

- `dashy` MCP server: status line, tags, notifications, widgets, inline `widget_show`, board, notes, review comments, `open_file`, `new_agent`, `send_agent_message`.
- A bundled `dashy` plugin and skill, so every agent knows how to use all of it without editing your own config.

### Scripting and remote

- `dashy-cli` reaches parity with the phone: `fork`, `versions`, `board`, `note`, `budget`, `compact`, `btw`, `schedule`, `link` and more, with stable exit codes.
- `dashy-cli debug` drives the Dashy Debug instance from inside the app.
- `dashy://` links for new, quick, send and open; nothing runs until you press ↩.
- Rebindable keyboard shortcuts with conflict detection.

### Under the hood

- Faster Review, chat streaming and launch; a freeze watchdog (off by default) records what the window was doing during a stall.
- Docs split into `docs/features.md`, `docs/keyboard.md` and `docs/development.md`, and a project site.

## 1.0.0

First release.
