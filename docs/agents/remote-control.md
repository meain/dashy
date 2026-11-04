# Remote control and schedules

The running app listens on a Unix socket, and `dashy-cli` is the client. Scheduled agents run inside the same app.

## Socket

- **Path:** `~/Library/Application Support/dashy/control.sock`, mode 0600. `DASHY_CONTROL_SOCKET` overrides it. A newer instance replaces the socket, so the latest app wins; the older one only removes the socket on quit if it's still its own.
- **Protocol:** one request per connection. `{"cmd":"agents","args":{…}}\n` → `{"ok":true,"result":…}\n` or `{"ok":false,"error":"…"}\n`. `wait` simply holds the connection open.
- **Code:** `DashyCore/Control/ControlSocket.swift` (server, client, `ControlService`) and `ControlHandler.swift` (commands, on the main actor against `AgentStore`). `AppDelegate` owns the `ControlService`.
- **No app, no control:** the CLI can't edit `state.json` itself (the app would overwrite it), so every command needs Dashy running.
- **Debug instance:** `DASHY_DEBUG=1 dashy-cli ...` talks to Dashy Debug (`dashy-debug/control-debug.sock`); `DASHY_CONTROL_SOCKET` overrides the path.

## Commands

`dashy-cli help` is the reference. The CLI binary is also in the bundle: `build/Dashy.app/Contents/MacOS/dashy-cli`.

- **`agents`, `show`:** `state` is one of needs-you, error, working, starting, done, idle, planned, archived. `show` includes pending requests with option ids and the last N messages.
- **`new`, `send`:** both wait until the prompt has actually gone out (the agent may have to start first), so a following `wait` never sees a half-started agent as idle. `--wait` blocks until the turn ends. `--attach PATH` (repeatable) adds `Attached file: <abs path>` lines to the message; the CLI makes paths absolute, the app rejects missing files. Files only, never inline images, since the image encoding lives in the app target.
- **`wait`:** returns on end of turn, on needs-you (pass `attention: false` over the wire to ignore that), or on timeout. Exit codes: 0 done, 1 failed, 3 needs you, 4 timed out.
- **`approve`, `deny`:** permissions only. A question or form is answered by `send`, which declines it and sends the text (same as typing in the composer).
- **`env`:** `env AGENT` prints the agent's direnv state (also shown by `show`). `--allow` runs `direnv allow` for a blocked or denied `.envrc`, `--reload` re-reads the environment, `--skip` turns direnv off for that project. Each action restarts the agent and waits until it is up. Checked live in the debug instance with a denied `.envrc` that `use flake`s `api-server`: blocked, then `--allow` made `kargo` resolve from the nix shell, then a touched `.envrc` showed stale, `--reload` cleared it and `--skip` dropped back to the login PATH.
- **`fork`:** copies the whole conversation into a new agent next to the original (`session/fork` with no fork point, then the normal resume path). The fork shares the original's folder, so archiving it never removes a workspace.
- **`btw`:** `btw AGENT "question" ["follow-up" ...]` asks a throwaway fork of the agent's session (no tools, no agent record) and prints the answers. Nothing reaches the agent. The fork reads the session log as last saved, so a turn still running may be missing its newest steps.
- **`delete`:** only for archived agents (normal or planned). Drops the record, its review comments and marks, and clears a schedule's link to it. Claude Code's own log stays in `~/.claude`.
- **A remote start never moves the highlight** in the window.
- **Agent references:** id, id prefix (4+), exact title, then unique title substring. The adapter can retitle an agent after its first turn, so scripts should keep the id from `new`.

## Schedules

- **Model:** `Schedule` (`Store/Schedule.swift`), persisted in `state.json` as an optional field so older files still load. Each run creates a new agent titled `<name> · <date>`, with `AgentRecord.scheduleId` set.
- **Specs:** `every 30m` (minimum a minute), `hourly`, `daily 09:00`, `weekdays 09:00`, or five-field cron (`*`, lists, ranges, `/step`; day-of-month and weekday both set means either; 7 is Sunday; `L` as the day is the last day of the month, `5L` the last Friday, `5#1` the first Friday, and those combine with AND). Times are local.
- **Timer:** `AgentStore.startScheduler()` checks every 20 seconds. `cursor` is the time up to which runs are handled; the next run is the first match after it.
- **Missed runs:** if the app was closed and a run is more than 5 minutes late, it's skipped (`lastResult` says so) unless the schedule has `catchUp`, which runs it once at launch.
- **Overlap:** a run is skipped while the previous agent is still working or waiting on you.
- **Permissions:** scheduled agents use the schedule's mode (or the default). One that hits a permission shows up as needs-you like any other.
- **History:** each schedule keeps its last 60 events (started, skipped, failed) in `history`, shown as the health bars and run list.
- **UI:** a "Schedules" tab in Overview, exclusive like Archived (paused schedules show as a pill): it lists only the schedules (the Project filter applies; State and Sort don't). The runs are ordinary agents, so they show in the Agents tab like any other, marked with a clock. Selecting a schedule shows its detail and run history in the right pane. Create from the New Agent sheet (its Schedule section has an on/off switch; off means a one-off run) or the "New schedule" card; edit from the pane (Edit: name, prompt, timing, isolation, mode, model, effort). The missed-run choice is two pills.
- **CLI:** `schedule edit` (like every schedule command, takes a name or an id prefix of 4+ characters; `schedule ls` shows ids) changes only the flags passed (name, prompt, when, project, isolation, model, mode, effort, catch-up; `default` clears model, mode or effort), `schedule runs NAME`, `agents --schedule NAME`.

## Agent tools (`dashy` MCP)

`MCPServer.swift` lists the tools and maps each to a control command (`AgentToolCommands.swift`); the agent id is always the caller's. Other tools:

- **Look around:** `whoami`, `list_agents`, `show_agent` (read-only).
- **Card:** `set_status` (one live line on the card, cleared at turn end unless `keep`), `set_tag`, `notify` (desktop notification, click opens the agent; for things a person should look at now).
- **`open`:** switches the caller's own tab to thread, widgets or files without moving the window; `agent` and `review` select the agent or open its Review and do move it.
- **Widgets tab:** `widget_set`, `widget_patch`, `widget_remove`, `widget_list` and `show_file`. A widget (`Agent/Widgets.swift`, stored on the `AgentRecord`, shown by `Views/WidgetsTab.swift`) is a list of native blocks: markdown, progress, metric, checklist, table, links, code, file and buttons. Nothing in it runs script, and a button sends its `action` text to the agent as a message. Limits are in `WidgetLimits` (12 widgets per agent, 30 blocks each, 100 list items, 200 table rows, 6 buttons); over-limit or unknown input is refused with a message the agent can fix. `show_file` renders markdown or text inline, shows images, and gives HTML a button that opens it in the browser. The tab only appears once the agent has a widget.

Review tools: `list_comments` (`comment.ls`), `reply_to_comment` (`comment.reply`) and `comment_on_code` (`comment.add`: path, line, optional end_line and repo, text). A `comment_on_code` note is a `ReviewComment` with `author = "Claude"` and state `sent`, anchored to the working-copy file (quoted lines read from disk), so it shows in the reviewer's diff as a thread from the agent that you can reply to or resolve. `review_commit` (`review.show`: commit as a change id, commit id or unique prefix of 4+ characters, or `@` for the working copy; optional repo) opens the agent's Review on that commit: the command checks it against the repo's log, then `AgentStore.onShowCommit` has `AppModel` open the review and hand an `AppModel.ReviewPick` to the `ReviewState`, which reloads and selects it. Every notes tool is capped in length; a note outside the repo, on a missing file or past the last line is refused.

## Testing

- **Unit:** `ControlTests` (handler and socket on fixture agents), `ScheduleTests` (specs, cron, due logic, persistence), `DeleteTests`.
- **Real agent:** `dashy-cli control` (part of `make e2e`) hosts the socket in-process and drives a haiku agent through start, wait, send, show, plan, schedule, fork, archive and delete.

## `dashy://` links

A third way in next to the CLI and the phone: `Info.plist` (`scripts/bundle.sh`) registers the `dashy` scheme, `AppDelegate.application(_:open:)` hands each URL to `AppModel.handleLink`, and `LinkRouter` (`Control/LinkRouter.swift`, tested in `LinkRouterTests`) parses it. Dashy Debug registers `dashy-debug://` instead (`URL_SCHEME` in `make debug-app`) so it never takes the primary's links. The link carries the whole definition; nothing is stored in Dashy.

- **`dashy://new?prompt=…`** (also `project`, `isolation` same|jj|git, `mode` default|acceptEdits|plan|auto, `model`, `effort`, `title`): opens the New Agent sheet pre-filled, on the message step when `project` exists, otherwise on the project step. A banner says it came from a link and calls out a folder that is missing or new to you, and any permission mode other than plan or default. You start it yourself (⌘↩).
- **`dashy://send?agent=…&text=…`**: selects the agent and appends the text to its message box (agent as id, id prefix of 4+, title or unique title part). A banner above the box says it came from a link, with Clear. You press ↩ to send.
- **`dashy://open?agent=…[&tab=thread|widgets|files]`**: selects the agent.
- **Building links:** `dashy-cli link new "prompt" [--project DIR] [--isolation …] [--mode …] [--model …] [--effort …] [--title …]`, `link send AGENT "text"` and `link open AGENT [--tab …]` print the encoded URL (`LinkRouter.url(for:)`, which refuses anything `parse` would refuse). It doesn't need the app running, and prints `dashy-debug://` under `DASHY_DEBUG=1`. There is no signing.
- Prompt and text are capped at 8000 characters, other fields at 500. Unknown values, a missing agent or an ambiguous one show the error alert and do nothing. `dashy://pair` stays the Android pairing link and is refused on the Mac.
- **Why it only pre-fills:** any web page or report can open a link, and an agent runs tools on the Mac, so a link can't start or send on its own. The rejected alternatives (signed links, presets, plan-only auto-start) are in the mockup reports under `.martifacts/url-*.html`.
- Encode values (`%20`, `%2F`, `%26`); `%25s` is a literal `%s`.
## Keeping the Mac awake

`AwakeKeeper` holds an IOKit `PreventUserIdleSystemSleep` assertion while any agent is working or has background tasks running (shells, async tasks, subagents) and Settings → Power is on (`AppSettings.keepAwakeWhileWorking`). A green "awake" pill (no count) in the list header shows whenever an agent is working or has background tasks, even with the setting off; it is only a label, and the setting is turned off in Settings → Power. By default it also holds a `PreventUserIdleDisplaySleep` assertion (`AppSettings.keepScreenOnWhileWorking`, nil = on, its own checkbox in Settings → Power), which keeps the display on and the screensaver off; turn it off to let the screen sleep. Closing the lid still sleeps the Mac, and it can't wake a sleeping Mac for a schedule. A schedule can only run while Dashy is awake and open (see "Missed runs" above).

## Phone remote

A second server inside the app serves the Android app and a web client over a WebSocket (Settings → Remote, `dashy-cli remote pair`). It runs a small allowlist of the commands above plus review, repo browsing and file editing. Away from home it goes over iroh through the bundled `dashy-iroh` sidecar (`dashy-cli remote pair` prints the `iroh link`). See [remote-protocol.md](remote-protocol.md) for the protocol and security rules, and [remote-tailscale.md](remote-tailscale.md) for using it away from home.

## Bookmarks and archive order

- **Bookmark:** `AgentRecord.bookmarked` marks a chat to come back to. It survives archiving, so you can bookmark, archive, and still find it. The star is next to every card title (outline until bookmarked), in the pane header, the context menu and Agents → Bookmark Agent (⇧⌘B). The "★ Bookmarks" pill (a mode, like Archived) lists open bookmarks and, below them, archived ones. An archived bookmark can't be deleted until the bookmark is removed.
- **Pin:** `AgentRecord.pinned` lists an open agent in a Pinned section above the grid in the Agents tab (full cards, collapsible, with a run-time badge). Pinned cards keep the manual order whatever the sort, and the State/Project/Tag/search filters still apply. Archiving unpins. Pin from the title icon, the context menu or Agents → Pin Agent (⇧⌘P); `dashy-cli pin AGENT [--off]`, and `pinned` in `show` and the JSON list.
- **CLI:** `dashy-cli bookmark AGENT [--off]` (works on archived agents too), `agents --bookmarked`. `show` and the JSON list include `bookmarked`.
- **Archive order:** archiving stamps `archivedAt`, and the Archived and Bookmarks lists sort newest-archived first. Older archives without a stamp fall back to their last activity.
