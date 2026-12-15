---
name: dashy
description: >
  How to use and operate Dashy, the macOS app you are running in: what it renders (images, mermaid
  diagrams, inline widgets, widget tabs, the message board, notes), and how to control it with the `dashy` MCP
  tools and `dashy-cli` (list, start, message, fork, wait on and archive agents, schedule agents, start one
  later, build dashy:// links). Use when the user asks about Dashy, wants an agent started, scheduled, forked or
  checked on, wants a result shown as a widget, diagram or board post, or says "in Dashy".
---

# Dashy

Dashy is a native macOS app that runs many Claude Code agents side by side. You are one of them. The user may be
watching several at once, so finish clearly and say what you need from them.

## What the chat renders

- **Images:** a line that is only `![alt](src)` shows the image. `src` is an `https://` URL, a `file://` URL or an absolute path (`~` works). Clicking it opens a viewer. Inline `![]()` inside a sentence stays text.
- **Diagrams:** a ` ```mermaid ` block renders as a diagram (flowchart, sequence, state, class, ER, gantt and so on), also opens in the viewer. For a flow, architecture or data path, a diagram reads better than ASCII art.
- **Markdown:** tables, lists and code blocks. For boxes the user can tick, use a widget checklist.
- **Inline widgets (`widget_show`):** a structured block in the chat at this point in the conversation: a table with states, metrics, steps, a callout, buttons. Shown once, never updated. Use it when markdown isn't enough, and it is the best way to ask a decision: buttons whose `action` is sent back to you as the user's reply.
- **Widgets tab (`widget_set`, `widget_patch`, `widget_remove`):** state you will change or the user comes back to: a pipeline of steps, a progress bar, a checklist, a metric with a sparkline. Give it a stable `id` and a short `summary`, then update it with `widget_patch` rather than resending. The pane is narrow: about 4 blocks, tables of 3 columns. A `callout` is for something that needs the user and also shows on your Overview card.
- **Files (`show_file`):** a longer markdown, HTML or image report you wrote, shown in the Widgets tab.
- **Live status (`set_status`) and tags (`set_tag`):** one short line on your card ("Running tests 3/12") while a long task runs. `snooze`/`unsnooze` hide an agent (default: you) in Later until a time or its next message, and bring it back. `notify` posts a desktop notification, only for something a person should look at now.
- **Message board (`board_post`, `board_update`, `board_reply`):** results of background or scheduled work that someone reads later. The entry outlives the chat, so make it stand alone (one-sentence summary, a body that leads with the point). A reply from the user wakes you with the entry id: answer with `board_reply`. Call `archive_when_done` after posting if nothing else is pending.
- **Notes (`note_*`):** the user's scratch notes drawer. Create one when asked to jot something down.
- **Review (`comment_on_code`, `review_commit`, `open_file`, `list_comments`, `reply_to_comment`):** the diff review. Answer each review comment that arrives in a prompt with its bracketed id through `reply_to_comment`. Flag a line with `comment_on_code` sparingly.

The `dashy` MCP tool descriptions list every parameter and block type; this skill covers when to use what.

## Other agents (MCP tools)

- `whoami` gives your id, title, project and schedule. `list_agents` shows who else is running (check it before starting overlapping work). `show_agent` reads another agent's state and last messages. `send_agent_message` hands work to one (it can answer you with the same tool).
- `new_agent` starts a fresh agent with its own context. The prompt must stand alone. It returns once the prompt has gone out; pass `wait` to block for its last reply, or have it message you back. Call `list_agent_options` for the valid `model`, `mode` and `effort` values instead of guessing. Options: `project`, `isolation` (same, jj, git), `model`, `mode`, `effort`, `title`, `tag`, `budget`, `budget_minutes`, `attach`, and at most one of `plan`, `after_free`, `at`. Don't start agents the user didn't ask for or that duplicate running work.

## dashy-cli

Remote control of the running app over a Unix socket, so **Dashy must be running** (`dashy-cli ping`). Run it with `dangerouslyDisableSandbox: true` from Claude Code: the sandbox blocks the socket. It is `dashy-cli` on PATH (`make link` installs it), or `Dashy.app/Contents/MacOS/dashy-cli` inside the app. `dashy-cli help` prints the full reference. Other `dashy-cli` commands (`handshake`, `prompt`, `session`, `store`, `shared`, `rewind`, `control`) are a developer test harness that starts real agents and costs money; don't use them for remote control.

```sh
dashy-cli agents [--all] [--state needs-you|working|idle|done|error|planned]
dashy-cli show AGENT [--tail 6]            # state, pending requests (with option ids), last messages, changed files
dashy-cli new "prompt" --project DIR [--isolation same|jj|git] [--model M] [--mode MODE] [--effort E] [--title T] [--tag TEXT] [--plan | --after-free | --at WHEN] [--budget USD] [--budget-minutes N] [--attach FILE]... [--wait]
dashy-cli send AGENT "text" [--interrupt] [--after-free] [--attach FILE]... [--wait]
dashy-cli wait AGENT [--timeout 600]       # blocks until done / needs you / timeout
dashy-cli approve AGENT [--always] [--request ID] [--option ID]
dashy-cli deny AGENT [--request ID]
dashy-cli stop AGENT                       # cancel the running turn
dashy-cli begin AGENT [--plan]             # start a planned agent (--plan: in plan mode)
dashy-cli fork AGENT ["prompt"] [--title T] [--wait]   # copy the conversation into a new agent
dashy-cli forks AGENT [--tree]             # cards made from AGENT with fork
dashy-cli bookmark AGENT [--off]           # keep a chat findable: survives archiving; delete refuses bookmarked
dashy-cli pin AGENT [--off]                # Pinned section at the top of Overview
dashy-cli tag AGENT ["text"]               # label on the card; no text removes it
dashy-cli archive AGENT [--remove-workspace]
dashy-cli delete AGENT [--remove-workspace]            # archived agents only
dashy-cli schedule add NAME --when "weekdays 09:00" --project DIR "prompt" [--isolation ..] [--model ..] [--mode ..] [--catch-up]
dashy-cli schedule edit NAME [--name N] [--prompt P] [--when SPEC] [--project DIR] [--model ..] [--mode ..] [--effort ..] [--catch-up|--no-catch-up]
dashy-cli schedule ls | runs NAME | rm NAME | run NAME | pause NAME | resume NAME
dashy-cli agents --schedule NAME           # only that schedule's runs
dashy-cli link new|quick|send|open ...     # print a dashy:// URL (below)
```

Add `--json` for machine-readable output. A `-` as the prompt or text reads stdin (use it for long or multi-line text).

- **AGENT** is an id, id prefix (4+ chars), exact title or part of the title. Keep the id printed by `new`: the adapter can retitle an agent after its first turn.
- **States:** needs-you, error, working, starting, done, background, idle, planned, archived.
- **Exit codes** of `wait`, `new --wait`, `send --wait`: 0 finished, 1 error, 3 needs you (permission or question pending), 4 timed out.
- **Schedule refs:** every `schedule` subcommand takes a name or an id prefix (4+ chars). `schedule edit` changes only the flags you pass, and `default` clears model, mode or effort.

## Patterns

- **Delegate and collect:** `dashy-cli new "…" --project DIR --title "x" --wait` runs the agent and prints its final reply. For several in parallel, start each without `--wait` (save the ids), then `wait` on each.
- **Handle blocked agents:** `wait` exits 3 when an agent needs input. `show AGENT` lists the pending request. For a permission, `approve` or `deny`. For a question, answer in words with `send AGENT "…"`, which declines the form and sends your text. Only approve what the user would approve: show them the command first unless they've said to go ahead.
- **Triage:** `dashy-cli agents --state needs-you` shows who is blocked.
- **Try an alternative:** `fork AGENT "try approach B instead"` leaves the original untouched. The fork shares the original's folder, so for risky edits start the original with `--isolation jj|git`.
- **Isolated work:** `--isolation jj` or `git` gives the agent its own workspace or worktree. `archive --remove-workspace` cleans it up.
- **Plan first:** `new --plan` creates an agent without starting it; review it, then `begin AGENT` (or `begin AGENT --plan`).
- **Start later (once):** `new "prompt" --project DIR --at WHEN` creates a planned agent and starts it at WHEN, even if Dashy was closed then. WHEN: `+90m`, `+20h`, `"in 3 days"`, `"tomorrow 09:30"`, `monday`, `18:30`, `"2026-12-17 09:00"` (a day alone means 09:00). Don't use `schedule` for a one-off (it repeats) or a background `sleep` (it gets killed).
- **Queue behind busy work:** `--after-free` starts the agent once no other agent in the same repo is busy; `send AGENT "text" --after-free` queues a message the same way. It returns at once with where it is in the queue.
- **Spend caps:** `--budget USD` and `--budget-minutes N` stop a run softly.

## Scheduled agents

A schedule runs a prompt on a repeat inside the app. Each run is a new agent titled `NAME · date`, an ordinary agent marked with a clock. The Schedules tab lists the schedules and the selected one's runs.

- **`--when`:** `every 30m`, `hourly`, `daily 09:00`, `weekdays 09:00`, or a cron expression (`0 9 * * 1-5`). Local time. Cron also takes `L` for the last day of the month (`0 18 L * *`), `5L` for the last Friday and `5#1` for the first Friday; don't fake month-end with `28-31`. A plain day plus weekday (`1-7 * 5`) means either, so use `#` for "first Friday".
- **Prompt:** it must stand alone, since a run starts with no memory of the last one. For output someone reads later, tell it to `board_post` (with a `key` so a recurring report replaces the old one) and `archive_when_done`.
- **Mode:** a run uses the schedule's mode, so a prompt that hits a permission shows up as needs-you. Prefer read-only prompts, and set `--mode` explicitly.
- **Caveats:** runs only happen while Dashy is open and the Mac is awake (Dashy can hold off idle sleep while agents work, but not lid-close sleep, and it can't wake the Mac). A run is skipped while the previous one is still going, and missed runs (app closed) are skipped unless `--catch-up`. `schedule run NAME` tests one now. Each schedule keeps its last 60 events; `schedule runs NAME` shows them.

## dashy:// links

A `dashy://` link in an HTML report, note or bookmark can act in Dashy. Always build them with `dashy-cli link`, never by hand (it percent-encodes and refuses values the app would reject).

- `link new "prompt" [--project DIR] [--isolation ..] [--mode ..] [--model ..] [--effort ..] [--title T]` opens the New Agent sheet pre-filled.
- `link quick "prompt"` opens the quick-agent panel filled in; once the user presses ↩ the repo is picked from the text (a PR URL works). Use it when the repo depends on the value.
- `link send AGENT "text"` puts text in an agent's message box (your own id comes from `whoami`), good for follow-up buttons in a report.
- `link open AGENT [--tab thread|widgets|files]` selects an agent.
- A link only pre-fills; the user always presses the key themselves. Text caps at 8000 characters, so long prompts belong in a file the prompt points to.
- For a bookmark that takes a value, write `%s` in the prompt or title, then `sed 's/%25s/%s/g'` the output.
- Never put a `dashy://` link in anything that leaves the machine (PR descriptions, tickets, chat messages, committed docs): it means nothing to others and exposes agent ids and local paths. GitHub and Jira strip them from rendered markdown too.

## Rules

- `new`, `send`, `fork`, `delete` and `schedule add` change state in the user's running app. Confirm first when the user didn't clearly ask for that exact action. `delete` is permanent (it also drops the agent's review comments).
- To get rid of, replace or clean up an agent, `archive` it. Run `delete` only when the user explicitly asks for permanent deletion. "Remove" or "get rid of" means archive.
- For tests of Dashy itself, use a small model and tiny prompts; real agents cost money.
- A remote start doesn't move the highlight in the app window, so tell the user the title and id of what you started.
- If `ping` says Dashy isn't running, tell the user. Don't launch the app yourself: quitting or relaunching it kills their running agents.
