# Dashy

**Run many Claude Code agents at once, and only look at the ones that need you.**

A native macOS app (SwiftUI). macOS 15+, Apple silicon. Install takes about 5 minutes: [jump to Install](#install).

<img src="https://github.com/user-attachments/assets/05da8ce9-8f81-4848-8e06-00bf296d92cd" alt="Dashy overview: a grid of agent cards with two waiting on a permission and a plan approval, and a focused chat with an inline diff on the right" />

## Why

Your attention is the scarce resource. Agents blocked on you float to the top, and you answer from wherever you are:

| Where | What you do there |
|---|---|
| Overview card | Allow a permission, approve a plan, answer a question |
| Chat pane | Read, reply, review the diff |
| Menu bar (⌃⌥D) | Send a message without bringing Dashy forward |
| Notification | Allow or deny |
| Phone | Everything above, over iroh or Tailscale |

Overview is the only screen. Starting an agent never takes you away from it.

## What you get

<table>
<tr>
<td width="50%" valign="top">

**Answer in place**<br>
Permissions, plans and multiple-choice questions straight from the card.

<img src="https://github.com/user-attachments/assets/8dc56026-0ef9-44e1-85dd-dfd2ea3e884b" alt="Claude asking two questions with options and a code preview, shown beside the agent grid" />

</td>
<td width="50%" valign="top">

**Plan mode**<br>
Approve, reject or tweak the plan before any code is written.

<img src="https://github.com/user-attachments/assets/0eeb5bba-2259-4bb9-899b-93cfece80dbf" alt="A plan awaiting approval in the focus pane" />

</td>
</tr>
<tr>
<td width="50%" valign="top">

**Review**<br>
Diff with line comments you send back to the agent. jj and git, workspaces, multi-repo.

<img src="https://github.com/user-attachments/assets/7c23fb43-b29f-4e06-9757-a708b730acb3" alt="Full-window diff review with a pending inline comment and a Send review to agent button" />

</td>
<td width="50%" valign="top">

**Menu bar popup**<br>
List agents and reply from anywhere (⌃⌥D).

<img src="https://github.com/user-attachments/assets/ac8f028c-dcd6-4ede-a556-9afb12234e84" alt="Menu bar popup listing agents with their state and pending requests" width="240" />

</td>
</tr>
</table>

### At a glance

| Area | Highlights |
|---|---|
| Overview | Agents, Board, Bookmarks, Schedules and Archived tabs; State, Project and Sort filters; pins and tags |
| Chat pane | Thread, Files and Session tabs; model, effort and mode menus; pop-out window; Focus mode |
| Starting work | ⌘K switcher, ⇧⌘P palette, quick agent, planned agents, queue behind a repo |
| Over time | Schedules (cron, `every 30m`), snooze, Later, wakeups, budgets |
| Versions | Rewind, edit, summarize, fork; versions run side by side |
| Context | Breakdown of what fills the window, idle compaction with Undo |
| Agents talk back | Widgets, message board, notes, notifications through the `dashy` MCP server |
| Away from the desk | Android app and web client; read replies aloud; keep awake |
| Scripting | `dashy-cli`, `dashy://` links |

All of it, one entry per feature: [docs/features.md](docs/features.md).

## Install

Time: about 5 minutes.

1. Download `Dashy-<version>-macos-arm64.zip` from the [latest release](https://github.com/meain/dashy/releases/latest), unzip it and move `Dashy.app` to `/Applications`.
2. Clear the quarantine flag (the app is ad-hoc signed):

   ```sh
   xattr -dr com.apple.quarantine /Applications/Dashy.app
   ```

3. Install the pinned ACP adapter (needs node):

   ```sh
   git clone https://github.com/meain/dashy && cd dashy && ./scripts/install-adapter.sh
   ```

Needs:

- macOS 15+ on Apple silicon
- node (for the adapter), and `jj` and/or `git`
- a logged-in `claude` CLI; Dashy points the adapter at it via `CLAUDE_CODE_EXECUTABLE`

## How it fits together

```mermaid
flowchart LR
    A[Dashy app<br>SwiftUI] -->|ACP| B[claude-agent-acp<br>one shared process]
    B --> C1[Session: agent 1]
    B --> C2[Session: agent 2]
    B --> C3[Session: agent N]
    C1 & C2 & C3 --> D[(~/.claude sessions)]
    P[Phone / web] -->|WebSocket, iroh or Tailscale| A
    CLI[dashy-cli] -->|control socket| A
```

Sessions are ordinary Claude Code sessions, so `claude --resume` keeps working. Protocol: [Agent Client Protocol](https://agentclientprotocol.com) via [`@agentclientprotocol/claude-agent-acp`](https://github.com/agentclientprotocol/claude-agent-acp).

## Docs

| Read | For |
|---|---|
| [docs/features.md](docs/features.md) | Every feature in detail |
| [docs/keyboard.md](docs/keyboard.md) | All shortcuts (also in Settings → Shortcuts) |
| [docs/development.md](docs/development.md) | Build from source, Android app, tests, snapshot scenes, `dashy-cli` |
| [docs/agents/](docs/agents/) | Architecture, ACP, remote control, phone protocol (for contributors and agents) |
| [docs/design/design.md](docs/design/design.md) | Product design and decisions |
| [docs/plan.md](docs/plan.md) | Build plan and status |
| [CHANGELOG.md](CHANGELOG.md) | What changed in each release |
| [AGENTS.md](AGENTS.md) | Rules for contributors and agents |

## Layout

```
Sources/DashyCore   ACP client, sessions, store, jj/git, review model (no UI)
Sources/DashyApp    SwiftUI app
Sources/dashy-cli   remote-control CLI plus a dev harness
Tests/DashyCoreTests
```
