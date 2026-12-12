# Design proposals

Ideas that have been thought through and mocked up but are not being built yet. Each proposal keeps its reasoning and mockups so it can be picked up later without redoing the research.

## Rules

- This folder changes only with the user's explicit approval. Never add or edit a proposal here on your own, and don't let a new proposal land here as a side effect of other work. Draft in `.martifacts` and ask first.
- When a proposal is built, update its status and link the commit; don't delete it.

## Layout

One folder per proposal, named in lowercase with hyphens:

```
docs/design-proposals/
  index.md                  this file
  <proposal-name>/
    proposal.md             the proposal itself
    <anything else>         supporting files: HTML mockups, write-ups, screenshots links, research
```

## proposal.md

Starts with YAML frontmatter, then a brief explanation (a page at most): the problem, the chosen direction, what was rejected and why, and open questions. Detail goes in the supporting files, which `proposal.md` links to by relative path.

```yaml
---
title: Short name of the proposal
status: proposed        # proposed | accepted | deferred | in-progress | done | rejected
created: 2026-11-30
updated: 2026-11-30
area: transcript        # the part of Dashy it touches
summary: One sentence on what it is and why.
decision: Which option was picked, or "none yet".
effort: low             # low | medium | high
---
```

Statuses:

- proposed: written up, no decision yet
- accepted: direction agreed, not started
- deferred: agreed it is good, parked on purpose
- in-progress: being built
- done: shipped (say where in the body)
- rejected: decided against (keep the reason)

Supporting files follow the repo rules: HTML mockups are light mode, images go to the Media issue rather than the repo, and headings in markdown are not numbered.

## Proposals

- [reply-to-selection](reply-to-selection/proposal.md): quote one or several selections from the transcript and reply to them (deferred)
- [popup-terminal](popup-terminal/proposal.md): a hotkey-summoned shell not tied to any agent or project, for one-off tasks (deferred)
- [backlog-tasks](backlog-tasks/proposal.md): link agents to backlog tasks (grouping on agents suggested), so splits, in-progress and done stop being manual (deferred)
