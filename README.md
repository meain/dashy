# Dashy

A native macOS window for running many Claude Code agents at once. It talks to Claude Code over the [Agent Client Protocol](https://agentclientprotocol.com) through [`@agentclientprotocol/claude-agent-acp`](https://github.com/agentclientprotocol/claude-agent-acp), with one shared adapter process and one session per agent.

The idea: your attention is the scarce resource. Dashy keeps the agents that are blocked on you at the top, lets you answer permissions and questions from wherever you are (the transcript, an overview card, the menu bar or a notification), and gives you a diff review with comments, a commit-history review and a terminal per session. Sessions are ordinary Claude Code sessions in `~/.claude`, so `claude --resume` keeps working.

Overview is the only screen: tabs for Agents, Schedules, Bookmarks and Archived, with State, Project and Sort filters, a card grid, and a compact chat pane on the right. Agents can be bookmarked (kept across archiving), scheduled, started in plan mode, given images and files (paperclip, paste or drop), rewound, forked, and driven from a script with `dashy-cli`. The menu bar popup (global hotkey ⌃⌥D) lists agents and sends messages without bringing Dashy forward.

Design: [docs/design/design.md](docs/design/design.md). Build plan and status: [docs/plan.md](docs/plan.md).

## Requirements

- macOS 15+ with the Swift toolchain (Xcode or just the CommandLineTools)
- node (the flake's dev shell provides it), `jj` and/or `git`
- a logged-in `claude` CLI; Dashy points the adapter at it via `CLAUDE_CODE_EXECUTABLE`

## Setup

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
.build/debug/dashy-cli session "Reply with ok" --cwd /tmp/scratch   # drive a real agent headlessly
```

Snapshot scenes: `overview`, `narrow`, `bookmarks`, `schedules`, `newschedule`, `scheduleedit`, `focus`, `question`, `plan`, `newagent`, `review`, `history`, `terminal`, `menubar`, `menubar-compose`, `menubar-search`, `empty`.
`dashy-cli` has two kinds of commands. Remote control of the running app: `agents`, `show`, `new`, `send` (both take `--attach`), `wait`, `approve`, `deny`, `fork`, `bookmark`, `archive`, `delete`, `schedule`. Dev harness: `handshake`, `prompt`, `session`, `list`, `resume`, `store`, `control`, `shared`. Run `dashy-cli help`.
Performance: `.build/release/dashy --bench` times the main interactions against your real state (see docs/agents/testing-and-debugging.md).

Notes for this toolchain:

- The default `swiftbuild` backend fails with only CommandLineTools installed, so scripts pass `--build-system native`.
- The macOS 27 SDK implements SwiftUI's `@State` as a macro whose plugin ships only with Xcode. Views use the `@ViewState` alias for the property-wrapper type instead.
- Avoid `.fixedSize(horizontal: false, vertical: true)` on wrapping text inside the split view; it sends AppKit into a constraint-update loop.

## Keyboard

| Keys | Action |
|---|---|
| ⌘N | New agent |
| ⌘J | Highlight the next agent that needs you |
| ⌘K | Filter agents |
| double-click / space | Open the highlighted agent full-window; esc or ⌘[ goes back |
| ⌥⌘I | Toggle the side pane (Overview) / inspector (full window) |
| ⌘D | Review changes |
| ⌘+ / ⌘− / ⌘0 | Text size (fonts are in Settings → Appearance) |
| ⌃\` | Terminal drawer; ⌘T new tab, ⇧⌘T pop out |
| ↩ / ⇧↩ / ⌘↩ / esc | Send / newline / interrupt / cancel turn (composer) |
| ⇧⌘↩ / ⌥⌘↩ / ⇧⌘⌫ | Allow once / always / deny the pending permission |
| 1–9 | Pick an answer to Claude's question (when not typing) |
| m | Mark the selected commit reviewed (History) |

## Layout

```
Sources/DashyCore   ACP client, agent sessions, store/persistence, jj/git, review model (no UI)
Sources/DashyApp    SwiftUI app
Sources/dashy-cli   headless harness for end-to-end checks
Tests/DashyCoreTests
```
