---
title: Keep backlog tasks and agents in sync
status: deferred
created: 2026-12-03
updated: 2026-12-14
area: overview, agents, mcp
summary: Link agents to backlog tasks so splits, in-progress state and completion stop being manual bookkeeping, without making agents need a task.
decision: none yet. B (task as a grouping on agents) is suggested; no letter picked.
effort: medium
---

# Keep backlog tasks and agents in sync

## Problem

The backlog is a Markdown checklist in the Obsidian vault and most work starts as a Dashy agent from one of its lines. That leaves five gaps:

- Drift: a task shrinks or splits mid-work (look into the pentest items, two turn out closed, one remains), and the list has to be edited by hand.
- No in-progress state: a line is open or done, so there is no sign that work has started.
- Ticking done is manual, after the work ends.
- Several agents can work on one task, and only the titles hint at it.
- Most agents need no task at all (quick research and a reply). Tasks must stay optional and agent-first must stay the fast path.

An earlier prototype, Slate (`~/dev/src/slate`, its own server and SQLite), was a second source of truth and did not feel right.

## Direction (suggested, not decided)

B: an optional `task` on an agent, kept apart from the free-form `tag`. Agents with the same task sit together under a task header in the Agents grid (it builds on the planned Project/Status group headers); agents without one stay in a "No task" group, which is today's grid.

- Task state is derived: working if any agent works, needs you, or "ready?" when an agent proposes done. Only the user marks it done.
- A card's Task menu handles drift: move to another task, new task from this agent, split the remainder into a new task, detach.
- Agents get MCP tools to read their task, attach themselves, comment, link a PR or Jira ticket and propose done. They never create other tasks, start agents or tick done.
- A task stores only a title, an optional vault note path and its done state. Notes stay in the vault.

## Alternatives

- A, file-first: `Backlog.md` stays the one list, with `[/]` for in progress, a stable `^id` per touched line and one `backlog_update` MCP tool; the agent proposes done on the Board and the user ticks. Smallest build, but it cannot show several agents on one task, and Obsidian and an agent writing the same file can collide.
- C, a Tasks tab: a sixth Overview mode with lists, dates and nested agents. It is the closest to Slate and ends up as a list manager that needs the backlog skills rewritten. It could later be a view over B's data.

## Open questions

- Which letter. B is suggested and the advisor agreed.
- Archived-only tasks vanish from the grid unless done is stored somewhere (Archived tab or a small task list).
- Whether `Backlog.md` is retired, exported to, or kept as the source, and what then happens to `## Before` and the weekly report.

## Cheapest experiment (about a day, nothing built)

Agents started from a backlog line call `set_tag` with that line's text, and the existing Tag pill groups them. A card shows one tag chip, so this stands in for B's task label without being it.

## Files

- [options.html](options.html): the three options mocked up on the real card and header
- [tasks-mode-options.html](tasks-mode-options.html): an earlier page that only compared where Tasks could live (superseded)
