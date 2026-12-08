# Changelog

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
