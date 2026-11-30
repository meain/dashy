---
title: Popup terminal, not tied to a project
status: deferred
created: 2026-11-30
updated: 2026-11-30
area: terminal, menu bar, hotkeys
summary: A global-hotkey shell that belongs to no agent or project, for one-off commands that don't deserve a card.
decision: none yet (suggested option C, a floating panel; D as a possible follow-up)
effort: medium
---

# Popup terminal

Shells in Dashy only exist inside an agent's drawer (`ShellTab`, kept per agent by `TerminalManager`), always start in that agent's project, and are out of reach when Dashy isn't in front. For a quick `curl | jq`, a `jj st` in a repo with no agent, or a scratch script in `/tmp`, you have to start an agent first or leave for another terminal app.

## Direction

Option C: a floating, non-activating panel opened by a second global hotkey (suggested ⌃⌥T, next to the menu bar's ⌃⌥D), built from the same pieces as the menu bar popover (`MenuBarController`'s `PickerPanel` and Carbon hotkey) and the existing SwiftTerm `ShellTab`. Shells are keyed globally instead of per agent, stay alive when the panel hides, and start in a scratch directory. Chips offer the Dashy-only actions: send selection to an agent (reusing the drawer's flow), cd to a project via `ProjectIndex`, pop out to a window, reset.

Esc has to reach the shell, so the panel closes with the hotkey or ⌘W.

## Use cases

- Quick lookups: `curl | jq`, `dig`, `az` or `kubectl` one-liners.
- `jj` or `gh` in any repo without an agent running there.
- Scratch scripts and `nix shell` in `/tmp`.
- Dashy housekeeping: `dashy-cli`, `make link`, tailing logs.
- "Run in popup" on a command an agent suggested.
- Send selected output to an agent as context.
- `ssh` hops that survive hiding the panel.

## Options considered

- A, today: drawer only. Needs an agent, fixed cwd.
- B, drop-down from the top edge: familiar, but covers the screen and feels like a second terminal app.
- C, floating panel (suggested): small, centred, persistent shells, Dashy actions.
- D, `>` command mode in the menu bar popover: cheapest, but not a tty (no ssh, less, sticky cd). A good follow-up that promotes to C with ⌘↩.

Comparison table, mock-ups and pros and cons: [options.html](options.html).

## Open questions

- Start directory: `/tmp/dashy-scratch` (suggested) or `~`.
- Hotkey default and where it is rebound (Settings → System).
- Whether Reset kills one tab or all shells (suggest one tab).
- Later: `dashy-cli term "cmd"` and a `dashy://term?cmd=…` link that only pre-fills, never auto-runs, per the links trust rules.
