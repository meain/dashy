# Dashy — build plan

Implementation plan for [design/design.md](design/design.md). Each milestone is built, then verified by a separate test pass before moving on. The checklist at the bottom is the to-do list.

## Layout

```
Package.swift
flake.nix                      node + jj/git for the dev shell
scripts/
  install-adapter.sh           npm-installs the pinned adapter into ~/Library/Application Support/dashy/adapter
  bundle.sh                    swift build → build/dashy.app (Info.plist, ad-hoc codesign)
Sources/
  DashyCore/                   no UI imports; everything testable headless
    ACP/
      JSONValue.swift          dynamic JSON for _meta, rawInput, schemas
      Protocol.swift           Codable request/response/notification types (ACP v1)
      Connection.swift         actor: NDJSON framing, id correlation, inbound request dispatch
      AdapterProcess.swift     spawns claude-agent-acp, wires pipes, stderr log, termination
    Agent/
      AgentSession.swift       @MainActor @Observable: transcript, tool calls, plan, usage, config, state
      TranscriptItem.swift     message / thought / tool call / notice / compaction items
      PendingRequest.swift     permission + elicitation (question form / generic form)
      ClientHandlers.swift     fs/*, terminal/* handling for the agent
      AgentTerminals.swift     PTY-less process runner for ACP terminal/* (output buffer, exit)
    Store/
      AgentStore.swift         all sessions, selection, ordering by state, ⌘J, totals, overlap
      Persistence.swift        JSON state in Application Support (open agents, comments, marks, defaults)
      Environment.swift        login-shell PATH resolution, adapter + claude discovery
    VCS/
      VCS.swift                protocol + detection (jj first, then git)
      JJ.swift / Git.swift     log, diff, range diff, evolog interdiff, snapshot, workspace/worktree create/remove
      DiffParser.swift         unified diff → files/hunks/lines
    Review/
      ReviewModel.swift        comment threads (draft/sent/resolved), anchors, review marks, prompt building
  DashyApp/                    SwiftUI app (executable "dashy")
    DashyApp.swift             App, scenes, commands, MenuBarExtra, notifications, dock badge
    Views/…                    Sidebar, Focus, Transcript, Composer, Inspector, Overview, NewAgent,
                               PermissionCard, QuestionCard, FormCard, Review (Changes/History), TerminalDrawer
    Snapshot.swift             `dashy --snapshot <scene> <out.png>` renders views with fixture data (for tests)
  dashy-cli/                   remote-control CLI for the running app, plus a dev harness that drives a real adapter end to end
Tests/DashyCoreTests/          framing, decoding, state derivation, elicitation mapping, diff parser, jj/git
```

## Key decisions

- **macOS 15+, Swift 6 language mode**, SwiftPM only (no Xcode project). `scripts/bundle.sh` wraps the binary in an `.app` so notifications, the Dock badge and the menu bar item work.
- **Persistence is a JSON file** (`state.json` in Application Support) rather than SQLite. The data is small (open agents, comments, review marks, per-project defaults), and a file keeps it dependency-free. It sits behind `Persistence`, so swapping in SQLite later is local.
- **Only dependency is SwiftTerm** (terminal drawer).
- **One adapter process per agent** (later replaced by one shared adapter, see design.md). Subagent traffic arrives on the same connection with a different `sessionId`, and it's routed to child `AgentSession`s nested under the parent.
- **Environment**: GUI apps don't get the nix `PATH`. On launch, run `$SHELL -lc 'printf %s "$PATH"'` once and use that for every child process. Adapter lookup: `DASHY_ADAPTER` env → settings → `~/Library/Application Support/dashy/adapter/node_modules/.bin/claude-agent-acp` → `PATH`. `CLAUDE_CODE_EXECUTABLE` is set to `which claude`, so the agent uses your installed CLI and login.
- **Client capabilities sent**: `fs.readTextFile/writeTextFile`, `terminal`, `elicitation.form`, `session.notices`, `session.compaction`, `session.configOptions.boolean`, `subagents`.
- **Agent state** is derived from the session (pending request → needs you; prompt in flight → working; ended, unseen → unread; seen → idle; process died / refusal → error).
- **Prompt queueing**: the composer always calls `session/prompt`. The adapter queues when a turn is active (`promptQueueing`). `⌘↩` sends `session/cancel` first, then the prompt.
- **Snapshots per turn**: at each prompt, record `jj op log -n1 -T id` or `git rev-parse HEAD` + `git stash create`. These power "last turn" diffs and commit↔turn linking.
- **Testing**: core logic has unit tests (`swift test`). End to end, `dashy-cli` runs a real adapter session (Haiku, tiny prompt) and exercises permissions and questions. UI is checked through `dashy --snapshot`, which renders each scene to PNG with fixture data so a reviewer can look at it.

## Milestones

Each milestone ends with a test pass by a separate agent (build, unit tests, harness, snapshots) and fixes.

### M1 Scaffold
Package.swift, flake.nix, scripts, `.gitignore`, empty targets that build, adapter install script run once, `swift test` working.

### M2 ACP core
JSONValue, protocol types, NDJSON connection with request/response correlation, inbound request handlers, notifications, adapter process spawn + environment resolution. Unit tests over an in-memory pipe with a fake agent. `dashy-cli` handshake: initialize → session/new → prompt "say hi" → print updates → exit.

### M3 Agent session model
AgentSession: transcript building from chunks (merge by messageId), tool call upsert, plan, usage/cost, modes/config options, session info title, notices, compaction, subagents. Permission and elicitation as pending requests with async resolution. Cancel, prompt, set config. fs + terminal client handlers. State derivation. Unit tests with recorded update fixtures. Harness: real session that hits a permission prompt and answers it, plus an AskUserQuestion round-trip.

### M4 Store, persistence, VCS
AgentStore (create/resume/archive, ordering, ⌘J target, totals, overlap detection), JSON persistence, resume on launch with `session/resume`, session listing for the resume picker. VCS: detection, log, diffs, evolog, snapshots, jj workspace/git worktree create/remove, diff parser. Unit tests against temp jj and git repos.

### M5 App shell + Focus view
App scene, title bar (Focus/Overview toggle, needs-you pill, totals, +), sidebar grouped by state with subagents, transcript (messages with markdown, collapsible tool calls, inline diffs), composer (send, queue, interrupt, mode/model pickers), inspector (plan, changed files, overlap, usage). Snapshot scenes.

### M6 Requests: permissions, questions, forms
PermissionCard (options → buttons, ↩/⌥↩/⌫), QuestionCard (multi-question tabs, numbers, preview pane, Other, skip/cancel), generic FormCard for other elicitations, composer-declines-question behaviour. Snapshot scenes + harness round-trip.

### M7 Overview + New agent sheet
Overview grid ordered by state with inline answering. New agent sheet: prompt, project picker (recents + folder chooser), isolation (same dir / jj workspace / git worktree), mode, model, resume list from `session/list`. Snapshot scenes.

### M8 Review: Changes + History
Changes view (bases: workspace base, last turn, uncommitted), diff renderer (unified), line/range comments, threads with draft/sent/resolved, send review prompt. History view: commit graph for the session revset, select commit or range, review marks, changed-since-review interdiff, comments anchored to change id. Snapshot scenes.

### M9 Terminal drawer
SwiftTerm-backed tabs per session in its cwd, toggle `⌃\``, new tab, pop-out window, agent terminals as read-only tabs, send selection to agent, open in Ghostty.

### M10 Ambient + polish
MenuBarExtra with needs-you list, actionable notifications (permission buttons, question buttons where it fits, reply), Dock badge, ⌘J/⌘N/⌘K/⌘1/⌘2/⌘D shortcuts, archive (with workspace cleanup), error states, settings (adapter path, claude path).

### M11 Final verification
Full build + bundle, all unit tests, harness end to end, all snapshots reviewed, the app is launched and a real agent is driven through permission + question + review + terminal flows.

### After M11

Work since the milestones, in the order it landed (details in docs/agents/): versions of a card that run side by side (a rewind, edit, summary, compaction undo or fork keeps what it cut and the old version keeps running; each version is a session of its own, one on screen, the rest detached; branch-icon outline in the pane header, fork to a new card from a message, on-device fork names), the pane header redesign (identity, meters, model/mode capsule, ⋯ menu, context hairline), shared adapter, menu bar popup and hotkey, rewind and subagent sheet, planned agents and the Plan button, attachments, remote control and `dashy-cli`, scheduled agents with a UI, fork and delete, bookmarks, keep-awake, custom notification sound, Overview tabs and filters, new-agent defaults, plan approval, own traffic lights, composer drops, and a benchmark mode. Later: agent tabs (Background, Subagents, Files, Links), multi-repo Review with marks, tags and pins, on-device AI summaries and replies, the phone remote and Android app, the `dashy` MCP server (status, widgets, review comments), the debug instance, the ⌘K switcher, the ⇧⌘P command palette, the ⇧⌘N quick agent (inline answers, or a placeholder card with a countdown that starts an agent), and the per-project direnv environment for agents. Notes: a ⌥⌘J scratchpad drawer of plain markdown files in Dashy's data folder, styled live (converting a note to an agent is left out for now). The phone remote also works over iroh (`iroh/`, Settings → Remote). `dashy://` links (new, send, open) that fill in the New Agent sheet or an agent's message box. Review rail: files listed under the commits, and earlier repo commits shown dimmed when the session made none. Reading replies aloud (Listen, highlight, player, Settings → Voice) on `AVSpeechSynthesizer.write` plus an `AVAudioEngine` time-pitch player. Idle compaction with undo: an idle agent on the 1-hour cache is compacted at 54 minutes, every compaction keeps a mark, and undo forks the full history back (`dashy-cli compact`, `compactcheck`). Vim keys in the notes editor (`VimEngine` in DashyCore, `VimTextView` in the app; on by default, Settings → System → Notes), with ⇧⌘J opening the last note and ⌥⌘J a new one. A Wakeups tab (desktop and phone) for Claude's scheduled wakeups and crons, read from the adapter's tool calls through a per-agent `WakeupDetector` so other agents can be added one by one. Widgets for the narrow right pane: compact one-line metric and progress, full-width tables with state dots, new `stats`, `steps`, `callout`, `kv`, `compare`, `chips` and `log` blocks, metric `since` and `trend`, button `open`, `copy`, `confirm` and `primary`, block ids with insert, remove, row and log patch edits, per-widget `summary`, `pin` and `ttl_minutes`, lint warnings in the tool reply, tickable checklists, cards that fold to a summary line, and a pinned summary or open callout on the Overview card. Audit pass: correctness fixes across Overview, Focus, Review, the control socket and the CLI (flag validation, exit codes 0 to 4, schedules that pause after three failures), polish (Review file-status badges, a "Large diff" fold, the Files tree listed from the VCS with an Ignored chip, a "↓ Latest" pill, the plan popover, turn-end timestamps), the engine bench (`dashy --bench`, `scripts/bench.sh`) and the speed work it drove, and the adapter log rotating at 4 MB with the old per-agent logs removed. Then the per-repo queue (⌥↩, Queue in the New Agent sheet, `--after-free`): a message waits until the repo's other agents have stopped, released one at a time. Then per-agent budgets (dollars and minutes of work, soft stop, per-run limit on schedules). Then the Attention lane in the Session tab, on an activity log of each agent's working and waiting stretches (`activity.jsonl`). Then the context breakdown: the header's context figure opens a popover with what fills the window by kind (estimated from the transcript, fitted to the real total), a jump to the largest item of each, and summarize or compact from there. Then Settings → Health (needed items, project roots and optional macOS permissions with Allow buttons; usage strings for each permission in `scripts/bundle.sh`). Then Share in the file popup: a QR code and an expiring link that open the file, rendered, on a phone or tablet on the same network. Settings revamp: a grouped, resizable sidebar of 13 pages, one row component with help text, More and Show me pictures, changed-dots and reset, and setting-level search over a catalog (docs/agents/architecture.md).

## Checklist

- [x] M1 Scaffold
- [x] M1 test pass
- [x] M2 ACP core
- [x] M2 test pass (fixed: SIGPIPE ignored, stopReason errors surfaced, ordered terminal output)
- [x] M3 Agent session model
- [x] M3 test pass (fixed: subagent_update wire format + routing, prompt errors → error state, pending cleared at turn end, start guard, cancel-before-interrupt ordering)
- [x] M4 Store, persistence, VCS
- [x] M4 test pass (fixed: Shell deadlock under concurrency, git/user-config diff quirks, jj base fallback, JJ-COMMIT-DESCRIPTION in interdiff, git last-turn untracked files, root-commit ranges)
- [x] M5 App shell + Focus view
- [x] M5 test pass (fixed: shortcut collisions → KeyRouter, fixedSize constraint loops, composer IME/esc, drafts per agent, form edge cases, cached diffs)
- [x] M6 Requests: permissions, questions, forms
- [x] M6 test pass (combined with M5)
- [x] M7 Overview + New agent sheet
- [x] M7 test pass (fixed: per-project defaults, session list timeout/cancel, overview columns + cursor)
- [x] M8 Review: Changes + History
- [x] M8 test pass (fixed: stale loads, `m` on amended commits, no comments on range diffs, flattened lazy diff rows, reply/delete)
- [x] M9 Terminal drawer
- [x] M9 test pass (fixed: terminal view in two places when popped out, dead shells restart, LANG)
- [x] M10 Ambient + polish
- [x] M10 test pass (fixed: notification categories, stale notifications cleared, badge/menu count agree)
- [x] M11 Final verification — 48 unit tests; `dashy-cli store` end to end with a real agent (jj workspace → edit → review comment → fix → archive); all snapshot scenes; Dashy.app launches and quits cleanly
- [x] Message board: the `board_*` and `archive_when_done` MCP tools, `PersistedState.board`, the Board tab with threads and replies that wake the poster (see docs/agents/remote-control.md). CLI and phone commands exist too. Open: snooze.
- [x] Later: planned agents start at a time (`plannedStartAt`, hidden in a folded Later section until 5 minutes before, started through the repo queue, workspace made at start), the Snoozed tab replaced by that section, the quick agent reading a time from its text, `dashy-cli new --at`. Not built: snooze "Then send", shell conditions (for snoozes and schedules), the `later_add` MCP tool.
- [x] OpenCode permission modes: Dashy's levels as injected agents (`OpenCodeModes`), no Always for OpenCode, phone keeps Bypass permissions on the Mac, quick helper on the read-only level. Spike and plan in `.martifacts/opencode-permission-modes.md`.
- [x] Providers: opencode and custom ACP agents next to Claude (per-provider runtimes, options, tool normaliser, capability gating, Settings → Providers, ⌥P in the New Agent sheet, Agent filter, quick-agent provider, `--provider`). Spike notes and design in `.martifacts/OpenCode-acp-spike.md` and `providers-design.md`. Not built: phone, web and Android, instructions delivery for opencode, a Session-log preview for it, an opencode e2e target.
- [x] Calmer look: no borders or shadows on cards, boxes, chips and buttons (a quiet `Palette.surface` fill instead; outlines stay only for selection, focus, drop targets and errors), fainter dividers (`Divider` in Theme.swift shadows SwiftUI's), card actions only on hover or selection, unselected Overview pills without a fill. One soft shadow stays on floating panels (palette, switcher, popups). No feature removed.
