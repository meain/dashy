# Dashy — design draft

A native macOS window for running many Claude Code agents at once, talking to them over ACP through `@agentclientprotocol/claude-agent-acp`.

This started as a draft and is now built. The screen descriptions below are the original design; the "Current state" section just above "Decisions" lists where the app has moved on (Overview as the only screen, tabs, bookmarks, schedules, plan mode, attachments, remote control).

## Philosophy

- **Attention is the scarce resource, not screen space.** The question the app answers at a glance is "which agent is blocked on me, and what does it want?" Everything is ordered by that, not by creation time or project.
- **Answer without context-switching.** A permission, a plan approval, or a "done, what next?" should be answerable from wherever you are: the overview card, the menu bar, or the notification. You only open an agent when you want to.
- **The app is a view, Claude Code owns the truth.** Sessions live in `~/.claude` like any terminal session. Dashy resumes them with `session/resume`, lists old ones with `session/list`, and never invents its own history format. Quit the app, run `claude --resume` in a terminal, and you keep going.
- **Native and quiet.** SwiftUI, system fonts, light by default, no Electron, no web view for the transcript. Idle agents cost nothing visually. Colour is reserved for state: orange means you, green means working, purple means finished but unread.
- **Keyboard first.** `⌘J` jumps to the next agent waiting on you, `↩`/`⌥↩`/`⌫` answer permissions, `⌘N` starts an agent, `⌘K` filters. Mouse works, but nothing needs it.
- **ACP only.** No PTY scraping or tmux tricks. If ACP can't express something we either use the adapter's `_meta` extensions or skip it. That also means Codex, Gemini and others become a config entry later rather than a rewrite.

## What exists and what we take from it

| Tool | Shape | Worth taking | Worth avoiding |
|---|---|---|---|
| [Conductor](https://www.conductor.build) | Mac app, worktree per workspace | Diff + checks next to the chat | Local sessions die with the app |
| [Claude Code desktop](https://claude.com/resources/articles/claude-code-desktop-redesign) | Sidebar of sessions, worktrees | Status filters, auto-archive on PR merge | Worktrees pile up on disk |
| [cmux](https://github.com/manaflow-ai/cmux) | Native Swift terminal | Blue ring + "jump to latest unread" | Terminal-only, no structured state |
| [Warp](https://www.warp.dev) | Agent panel | Typed notifications (Request / Complete / Error) and an inbox | — |
| [Nimbalyst](https://github.com/nimbalyst/nimbalyst) / [Vibe Kanban](https://github.com/BloopAI/vibe-kanban) | Electron / Rust+web, kanban | Kanban as a secondary view | Kanban as the main view gets heavy |
| [Claude Squad](https://github.com/smtg-ai/claude-squad) | Go TUI on tmux | Sessions outlive the UI | `autoyes` |
| [Zed](https://zed.dev/docs/ai/external-agents) / [Toad](https://github.com/batrachianai/toad) / [agent-shell](https://github.com/xenodium/agent-shell) | ACP clients | Proof the adapter is solid | One session at a time |
| [Aizen](https://github.com/vivy-company/aizen) | Swift, ACP, GPL | Closest prior art | — |

Nobody does these well yet, and they're where Dashy can stand out:

- Answering permissions inline from a list or notification, with the actual command or diff shown.
- Warning when two agents in the same repo touch the same files.
- Context and cost per agent. (A daily total needs per-day snapshots of each agent's running cost; the adapter only reports the session total, so Dashy doesn't show one.)
- Cleaning up worktrees and workspaces when an agent is archived.

## Screens

### Focus

![Focus view](shots/01-focus.png)

A sidebar grouped by state: **Needs you**, **Working**, **Idle**. Subagents nest under their parent, since the adapter routes child traffic on its own `sessionId`. Each row shows a context meter only once usage gets high.

The transcript in the middle collapses tool calls to one line by default and expands edits into a diff, built from ACP's `diff` content (`oldText`/`newText`). A pending permission sits at the bottom of the transcript as a card, with option buttons mapped one to one from the ACP `options[]` (`allow_once`, `allow_always`, `reject_once`). The composer queues prompts mid-turn, which the adapter supports through `promptQueueing`. `⌘↩` interrupts instead.

The inspector on the right shows the plan (ACP `plan` updates), the files changed, the overlap warning, and the context and cost meters (`usage_update`).

### Overview

![Overview grid](shots/02-overview.png)

A card per agent, with blocked agents first. Each card shows a live tail of the last few tool calls, plan progress, and cost and context. You can answer requests right on the card: arrow keys move between cards, and `↩` allows the selected request. Plan-mode exit shows up as an approval with the mode choice built in, since the adapter sends it as a permission request whose options switch the mode.

### Start an agent

![New agent sheet](shots/03-launch.png)

A spotlight-style sheet. You type the prompt first and pick project, isolation, mode and model after. The defaults remember your last choice per project. Isolation can be a new jj workspace, a new git worktree, or the same directory. Below that is a list of existing Claude Code sessions for the project, pulled from `session/list`, so you can bring a session you started in a terminal into Dashy.

### Review and comment on diffs

![Diff review with comments](shots/05-review.png)

Press `⌘D` from any agent to open its changes. The diff comes from the VCS, not just the agent's edit tool calls, since the agent also changes files through shell commands, formatters and codegen. You can compare against three bases:
- **Workspace base**: `jj diff -r <base>..@` or `git diff <base>`.
- **Last turn**: only what the agent changed since your last prompt. Dashy snapshots at each prompt (a `jj` op id, or a git stash/tree hash).
- **Uncommitted**.

Comments work like a GitHub review:
- Press `c` on a line, or drag over a range, to write a comment.
- Comments collect as a pending review until you press `⇧⌘↩`. That sends them as one prompt, with `path:line`, the quoted lines, and your comment for each.
- If the agent is mid-turn, the prompt queues.
- "Send now" sends a single comment straight away.

Sent comments stay on the diff as threads and move through these states:
- **Draft**: written but not sent yet.
- **Sent**: delivered to the agent. After a turn ends, the thread notes whether its lines changed or the hunk is gone (*outdated*). It also shows the agent's reply when that can be matched to the comment.
- **Resolved**: you mark it with `r` or the Resolve button. The thread collapses to a single line that can be expanded, and stays anchored and visible.

Resolution is always manual. Changed lines are only a hint, because the agent can change a line without fixing the issue. A resolved thread can be reopened, and replying to it starts a new round. The file list and review bar count only unresolved threads. Comments are kept in Dashy's own store, keyed by session.

Edit diffs shown inline in the transcript can be commented on the same way.

### History: review commits, not just a blob

![Commit history review](shots/08-history.png)

The review screen has a **Changes | History** toggle. History shows the commit graph for the session's directory. The default scope is the commits this agent made: `base..@` limited to commits created during the session. A revset or range field widens it, for example `trunk()..@` or all of `main..@`. The working copy is the top node, so "uncommitted" is just one more thing you can select.

- **Selecting:** click a commit to see its diff, using the same file list, diff view and comment threads as Changes. Shift-click a second commit to see the combined diff of the range.
- **Turn link:** each commit shows which turn created it. Dashy records the jj op id or git HEAD at every turn boundary, so a commit can be traced to the prompt that produced it, and back.
- **Review marks:** mark a commit reviewed with `c` (`m` marks the current file and moves to the next unreviewed one, `r` toggles its tick). If the agent later amends, squashes or rebases it, the mark changes to *changed since review*. The default view of that commit is then an interdiff of only what changed since you reviewed it, taken from `jj evolog`. "Full commit" switches back to the whole thing. `e` opens the commit's evolution list, so you can compare any two versions.
- **Comment anchors:** in jj repos, comments are tied to the change id plus the version of the commit at the time you wrote them, so they follow the change through rewrites. When the agent gets a comment, the prompt names the commit, e.g. `In rmtx "Switch consumers to AuditV2", consumer.go:64 …`, so it knows which commit to amend.
- **Git repos:** commits are matched across rewrites using `git range-diff` and patch-id. Comments whose commit can't be matched are kept and marked *outdated*.
- **Navigation:** `J`/`K` move between files, `n` to the next unreviewed commit, `[`/`]` to the previous/next commit. Within the diff, `}`/`{` step through hunks across files (a folded file opens when a step lands in it; generated and reviewed files left folded are skipped) and put a line cursor (an outline) on the hunk's first changed line; `J`/`K` move it a line, `v` starts a range there that the moves grow, `i` opens the comment composer on the cursor line or range, `z` folds or unfolds the cursor's file, and `)`/`(` step through comment threads in list order. A click moves the cursor too. The keys live in one table (`ReviewKeymap`) so they are easy to change. The review bar shows how many commits are reviewed and how many threads are open across the whole stack.
- **Read-only:** Dashy doesn't rewrite history itself. Squash, reorder and split stay with you or the agent. A comment such as "squash kpwo into yvsn" is the intended way to ask for it.

### Terminal per session

![Drop-down terminal](shots/06-terminal.png)

`⌃\`` toggles a terminal drawer for the selected agent, starting in that session's `cwd`. The `cwd` is the worktree or jj workspace path when the agent is isolated, otherwise the project directory. The drawer behaves like this:
- Shells stay alive while you switch agents, so each agent keeps its own tabs and scrollback.
- `⌘T` opens another tab, and `⇧⌘T` pops the drawer out into its own window.
- Commands the agent runs through ACP `terminal/create` show up as read-only **agent** tabs in the same drawer, so its long `go test` run is watchable live.
- "Send selection to agent" sends the selected output as a prompt.
- "Open in Ghostty" opens the same directory in your real terminal.
- The sidebar shows a small `▣ n` on agents that have open shells.

### Questions (AskUserQuestion)

![AskUserQuestion card](shots/07-question.png)

When Claude calls its AskUserQuestion tool, the adapter turns it into an ACP `elicitation/create` form, but only if the client advertises `elicitation.form`. Otherwise it disables the tool completely, so we must advertise it.

The form arrives as a JSON schema:
- Each question is a `question_<n>` field: a `oneOf` enum for single-select or an `anyOf` array for multi-select.
- Every option has a `title` and `description`, plus an optional `preview` under `_meta["_claude/askUserQuestionOption"]`.
- Each question also has a free-text `question_<n>_custom` field for "Other".

Dashy recognises this shape and renders it as a native card rather than a generic form:
- Number keys pick an option.
- `⇥` moves to the next question.
- The preview pane shows the focused option's code or mockup.
- Skip sends `decline`: Claude is told you skipped and carries on.
- Esc sends `cancel`, which aborts the tool call.
- Typing in the main composer instead declines the questions and sends your message. That matches what you'd naturally do in the CLI.

An open question puts the agent in **Needs you**, exactly like a permission does, so `⌘J`, the menu bar and the Dock badge all count it. On an Overview card a single question can be answered with number keys. A notification gets option buttons only for a single single-select question with three options or fewer, plus a Reply field for "Other". Anything bigger says "Open to answer".

MCP servers that ask for input through elicitation use the same path. Those get a generic form renderer, because their fields aren't in the question shape.

### When Dashy is in the background

![Menu bar and notifications](shots/04-ambient.png)

A menu bar item shows the count of agents waiting on you. Notifications are actionable, using `UNNotificationCategory` actions, so you can allow or deny without opening the app. The Dock badge counts only blocked agents.

## Agent states

The state is derived from ACP traffic rather than stored:

- **Needs you**: a `session/request_permission` or `elicitation/create` (AskUserQuestion, MCP input) is outstanding.
- **Working**: a `session/prompt` is in flight with no request outstanding.
- **Unread**: the turn ended (`stopReason: end_turn`) and you haven't looked yet. It shows purple and moves to Idle once viewed.
- **Idle**: the turn ended and you've seen it.
- **Error**: the adapter keeps crashing (an agent that was working when it died), a session failed to start, or the turn ended in `refusal` or `max_tokens`.

## Architecture sketch

```
SwiftUI views ──▶ AgentStore (@Observable, MainActor)
                     │  one Agent per session
                     ▼
                ACPConnection (actor)  ── NDJSON over stdin/stdout ──▶ claude-agent-acp (node)
                     │                                                    │
                     ├─ client handlers: request_permission, fs/*, terminal/*
                     └─ routes session/update by sessionId                ▼
                                                               claude (your installed CLI)
                                                               ~/.claude transcripts
```

- **ACP client**: a thin Swift layer we own, with Codable message types, NDJSON framing, and request-id correlation. The three community Swift SDKs (wiedymi/swift-acp, aptove/swift-sdk, rebornix/acp-swift-sdk) are young and their quality is unverified. The protocol surface is small enough that owning it beats tracking someone else's port, but I'll look at wiedymi's before deciding.
- **Process model**: one adapter process for the whole app, started at launch, with one session per agent. This replaced one process per agent, which gave isolation (a crash or hang only hit that agent, it could be killed alone, env could differ per agent) at about 35–100 MB of node each. We gave up the isolation because the node process is small next to the `claude` child each session spawns anyway, and a shared process starts agents faster and lists sessions without spawning another one. Costs:
  - A crash takes every agent's running turn with it. Agents that were working or waiting on you reload through `session/load`; the rest resume on their next message. Three crashes in a minute stop the automatic reloads.
  - A hung agent can't be killed on its own. Stopping one only sends `session/close`.
  - One log (`~/Library/Logs/dashy/adapter.log`) and one stderr tail for all agents.
  - Per-agent env would need the adapter's `_meta.claudeCode.options.env` on `session/new`. Not used today.
  - Changing the adapter or claude path in Settings applies on the next launch.
- **Claude binary**: set `CLAUDE_CODE_EXECUTABLE` to your installed `claude`. The adapter otherwise uses the CLI bundled in its own SDK package, which would give you a different version and settings from your terminal. Login is shared through `~/.claude`.
- **Client capabilities**: advertise `fs` and `terminal`, so the agent's commands run in PTYs that we own and can show in the drawer. Advertise `elicitation.form`, which AskUserQuestion needs. Also advertise `session.notices`, `session.compaction` and `subagents`.
- **Terminal emulator**: [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT, mature, pure Swift). Decided.
- **Comments and snapshots**: review comments, review marks and per-turn VCS snapshots (jj op id or git HEAD) live in the same SQLite store as the session metadata.
- **VCS layer**: a `VCS` protocol with jj and git implementations that shell out to the CLIs, using `jj log -T` with a JSON template and `git log --format`. It provides log, diff for a commit or range, evolog/interdiff and snapshot. jj is the first-class implementation.
- **Persistence**: a small SQLite store for dashy-only metadata: which sessions are open, their workspace path, archived flag, and per-project defaults. Transcripts stay in `~/.claude`.
- **Overlap detection**: collect `locations[]` and diff paths from tool calls per agent, keyed by the repo root, and warn when two agents in the same repo intersect within a time window.
- **Build**: a SwiftPM package plus a small script to bundle it as an `.app`, with a `flake.nix` that provides node and the pinned adapter.

## Why ACP rather than the Claude Agent SDK directly

The SDK is TypeScript and Python only, so a Swift app can't call it directly either way. It would need a Node or Python sidecar and a protocol between that sidecar and Swift. The adapter is exactly that: a Node sidecar on top of the SDK (`@anthropic-ai/claude-agent-sdk` 0.3.x) that speaks a protocol which is already specified. So the real choice is between ACP and a sidecar with a home-grown protocol.

What ACP costs us:
- **Feature lag.** New Claude Code features land in the SDK first, and the adapter has to map them. It's very active (0.94.0, published yesterday), but there will be windows where a feature exists in the CLI and not in Dashy.
- **Lossy mapping.** ACP is a lowest common denominator. Things the SDK exposes and ACP doesn't model:
  - hook events
  - per-message token and cost breakdown (ACP has an aggregate `usage_update`)
  - in-process custom tools (ACP only passes external MCP servers)
  - programmatic permission rules (the SDK's `canUseTool` logic)
  - structured output
  - fine-grained SDK options
  Some of these can be reached through `_meta.claudeCode.options` passthrough, but that's adapter-specific, not ACP.
- **A third party in the loop.** It's a community-governed adapter (Apache-2.0), not an Anthropic package. Its behaviour isn't ours to control. For example, it uses its bundled `claude` binary unless `CLAUDE_CODE_EXECUTABLE` is set. Upgrades can change behaviour, so we pin the version.
- **Payload size.** Diffs arrive as full old/new file text, which is heavy for big files. Only the JetBrains-specific extension sends patches.
- **Two layers to debug.** When something breaks, it could be Dashy, the adapter, or the SDK.

What ACP buys us:
- A specified protocol with someone else maintaining the mapping to Claude Code.
- Codex, Gemini, Copilot and other agents become a config entry later.
- Sessions, permissions, plans, questions and subagents already modelled.

Escape hatches:
- `_meta.claudeCode.emitRawSDKMessages` makes the adapter forward raw SDK messages alongside the ACP updates, so we can read anything ACP drops.
- In Swift, everything sits behind an `AgentBackend` protocol. If ACP becomes limiting, a small custom Node sidecar using the SDK directly can replace the adapter without touching the UI.

Recommendation: start with ACP, pin the adapter, and keep the escape hatches.

## Not in v1

- Agents other than Claude. The architecture allows them, but they aren't in v1 scope. Where an agent has its own feature Dashy shows (scheduled wakeups first), a per-agent detector reads it from ACP traffic, so other agents are added one detector at a time instead of through UI changes.
- Cloud or remote agents, PR and CI status, merging from the app.
- Kanban view.
- Editing files in the app. "Open in editor" and "Open in terminal" cover it.

## Current state

Where the shipped app differs from the screens above:

- **One screen:** the sidebar and Focus tab are gone. Overview has Agents, Schedules, Bookmarks and Archived tabs, then State, Project and Sort filters. The right pane is a compact Focus for the highlighted agent and runs the full window height; double-click opens it full-window. The window has no title bar, so Overview draws its own traffic lights.
- **Cards:** compact, with a context-used ring, icon actions, your last message and the agent's last reply (markdown), and a hover composer with quick-reply chips whose prompts are editable in Settings.
- **New agents:** start from the defaults in Settings (model, mode, effort, isolation) instead of remembering the last choice per project. A Plan button starts the agent in plan mode; "Plan for later" stores the prompt. Images and files can be attached by paperclip, paste or drop, here and in the chat composer.
- **Plan approval:** Approve (sends auto-accept) and Reject; the other allow options sit behind More.
- **Bookmarks:** a star on every card keeps a chat findable across archiving. Archiving has an undo toast.
- **Schedules:** timer-driven prompts (interval, daily, weekdays or cron). Each run is an ordinary agent marked with a clock. The Schedules tab lists schedules, and the right pane shows the selected one's history.
- **Rewind and fork:** every rewind, edit, summary, compaction undo or fork inside a card is a version of that card (the one you leave is kept, listed in an outline under the branch icon in the header, and can be shown again); fork to a new card copies the conversation up to a message into a new agent that links back. Subagent threads open in a sheet.
- **Summarize from here:** on an agent message, next to Resume from here. The agent writes a summary of everything after it, that part is cut like a rewind, and the summary shows in the chat. It goes to the agent in front of your next message, as a block of its own; your message stays a separate bubble.
- **Menu bar:** a popup with a card per agent (finished first, then running), search, and a message field, opened from the global hotkey without activating Dashy.
- **Remote control:** the running app serves a Unix socket and `dashy-cli` drives it (agents, new, send, wait, approve, fork, bookmark, archive, delete, schedule).
- **Power and sound:** an optional keep-awake assertion while agents work, and a custom notification sound.
- **Resumed sessions** show "Loading session…" while their history replays.

## Decisions

- **Terminal**: SwiftTerm.
- **Surviving quit**: no helper in v1. Quitting stops running turns, and sessions resume on relaunch. The ACP layer is kept movable so a launchd helper can own it later.
- **Isolation default**: same directory. A jj workspace or git worktree is opt-in per agent at launch, with jj picked automatically when the repo has `.jj`.
- **Process model**: one shared adapter process for all agents (see above).
- **Review comments**: they stay on the diff after they're sent. You resolve them manually, and resolved threads collapse.
- **Adapter delivery**: `flake.nix` provides node and a pinned `@agentclientprotocol/claude-agent-acp`. Dashy looks for it on `PATH`, or at a path set in settings.

- **One screen**: Overview only — no Focus tab or sidebar. The right pane is a compact Focus for the highlighted agent (controls, transcript, requests, composer, terminal); double-click a card to open it full-window, esc to come back.
- **Name**: Dashy.
