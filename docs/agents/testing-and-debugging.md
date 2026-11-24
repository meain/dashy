# Testing and debugging

## Unit tests

- **Run:** `make test` (about 80 tests).
- **Repos:** tests create temp jj and git repos, so jj and git must be on the login PATH.
- **`M4Review*` files:** a reviewer agent wrote these. Keep them `@Suite(.serialized)`.

## UI snapshots (no live UI needed)

- **Commands:** `make snapshot SCENE=<scene>` or `make snapshots` write PNGs to `build/shots/`. Look at them with the Read tool.
- **How it works:** scenes are rendered offscreen from `Fixtures.swift` by `Snapshot.swift`.
- **Scenes:** overview, widgets (the Widgets tab with every block type; widgets-open has all cards open, widgets-gallery only the kv, chips, log, code and links card), notes (the drawer with tabs; notes-strip is the closed drawer with the bottom strip; notes-search has ⌘P open, notes-go a Go note, notes-preview rendered markdown), narrow, markdown (rules, lists, quotes, fences), pinned, plannededit (a planned card in edit mode), tabs (tabs-background, tabs-subagents, tabs-links, tabs-files, tabs-wakeups), switcher, switcher-message, palette (palette-query, palette-confirm), quickstart, quickstart-card, quickstart-link (the quick panel as a `dashy://quick` link opens it), review-multi, review-fold, review-find (Review with the diff search on), review-status (added, deleted, renamed, mode-only and binary files: status badges and empty-diff notes), files, files-peek, newagent-message, newlink (the sheet opened by a `dashy://new` link), bookmarks, snoozed (the Snoozed tab with wake badges), schedules (the Schedules view with runs and detail), newschedule (New Agent sheet with the Schedule section on), scheduleedit (a schedule card in edit mode next to the pane editor), focus (the pane's Session tab), imageviewer (the image viewer over Overview; imageviewer-single has no filmstrip), summary (a "Summarize from here" block waiting for the next message), question, plan, pendingedit (a permission card for an edit that isn't applied yet, cut to 30 lines with "Show all"), longcommand (a permission for a long command: 8 lines, "Show full command", short Allow / Always / Deny labels), urlrequest (a URL request with its link, above a compact permission), newagent, review, history, terminal, menubar (plus menubar-compose, menubar-search, menubar-more with the "+N more" row), nomatch (a filter hiding every card: the message and Clear filters), archived-empty (the Archived tab's empty message), empty (no agents, schedules or board entries: header plus the ⌘N/⇧⌘N welcome), icons (every `Icon` size and colour role in its outlined frame; check here that glyphs match). `IconGuardTests` fails on a bare `Image(systemName:)` in a Button label; add `// icon-ok: <reason>` for a deliberate exception. The snapshot renderer doesn't show the hidden toolbar or our own traffic lights faithfully; check window chrome in the live app.
- **Font overrides:** `DASHY_FONT_SCALE=1.3 DASHY_UI_FONT="Avenir Next" DASHY_MONO_FONT=Menlo`.
- **Capture artifacts (not bugs):** SwiftTerm views draw blank; the terminal scene writes the shell buffer to `<png>.txt` instead. The window renders as inactive.
- **Demo repo:** the review and history scenes build a demo jj repo at `/tmp/dashy-demo-repo`.

## Real agents, headless: `dashy-cli`

Build it with `make cli`, then run `.build/debug/dashy-cli <command>`:
- **`handshake --cwd DIR`:** lists the modes, models and effort options.
- **`prompt "…" [--mode default] [--permission allow|deny|cancel] [--answer first|skip|cancel] [--trace]`:** raw ACP. `--trace` prints the JSON to stderr.
- **`quickask "…" [--mode agent]`:** one pass of the ⇧⌘N helper through `AgentStore.quickAsk` (a throwaway store, real adapter): prints the activity line and answer as they stream, then the outcome (`answer(…)` or `agent(plan)`). `--mode agent` forces an agent, like ⌘↩. Costs a few cents.
- **`session "…"`:** drives `AgentSession` exactly as the app does, and prints entries and subagent children.
- **Remote commands** (`agents`, `new`, `send`, `wait`, `fork`, `delete`, `schedule`…): see remote-control.md.
- **`list` and `resume ID "…"`:** session listing and resume.
- **`preview SESSION_ID --cwd DIR`:** shows the session-log preview.
- **`store` (part of `make e2e`):** 15 PASS/FAIL checks through `AgentStore`. It covers the jj workspace, an agent edit, the diff, a review comment and its fix, archive, and persistence.
- **`control` (part of `make e2e`):** the remote-control socket and schedules against a real agent (start, wait, send, plan, schedule, fork, archive, delete). See remote-control.md.
- **`summarize` (part of `make e2e`):** "Summarize from here" against a real agent. Three replies are all "ok" on purpose, so the anchor quote alone would be ambiguous. It checks the cut, the summary block, that the facts are in the part the agent wrote (not only in the user messages Dashy appends), and that the next message carries the summary once while the chat shows only your text.
- **`compactcheck` (part of `make e2e`):** compaction against a real agent: the cache clock read from the log, the idle trigger with a clock moved forward, the mark, a compaction that sends no message or turn, undo (full history back in a new session), redo, and a second undo after a message. It forces the 1-hour cache so it works on an API-key account too.
- **`shared` (part of `make e2e`):** two agents on the one shared adapter, then a SIGKILL of the adapter. Checks that the working agent reloads by itself and the idle one resumes on its next message. It kills only the adapter pid it started.

The default model is haiku and prompts are tiny (cents). Use scratch dirs under /tmp, never the user's repos.

## Live app

- **Trying a build:** `make app` then `make open` opens it (the user does this). From inside Dashy, use `make debug-open`, which starts a separate Dashy Debug with its own empty state (`dashy-debug` folder) and quits nothing; target it with `DASHY_DEBUG=1 dashy-cli ...` (see AGENTS.md).
- **Reload loop:** `make dev` (needs `entr`) bundles Dashy Debug once if missing, then on every change under `Sources/` rebuilds the debug binary, swaps it into `build/Dashy Debug.app` and relaunches only that instance, detached. It builds into its own `.build-dev` so other builds never invalidate its cache (first build is cold, about 1.5 min; reloads after that take a few seconds). A failed build keeps the running instance. It is a restart, not a hot patch: agents come back from the debug `state.json`, turns in progress stop. `scripts/dev.sh --once` does a single reload.
- **Is it running?** `pgrep -fl 'Dashy.app/Contents/MacOS/dashy'`.
- **Window title:** `osascript -e 'tell application "System Events" to get name of every window of (first process whose name is "dashy")'`.
- **Crashes:** `log show --last 2m --predicate 'process == "dashy"' --style compact`.
- **Agent logs:** the shared adapter's stderr is `~/Library/Logs/dashy/adapter.log` (there is no per-agent log; old `<agent-uuid>.log` files are leftovers). The context menu and palette show "Open Session Log", which opens the agent's Claude session JSONL (`SessionLog.file`), or "Open Adapter Log" for an agent that failed or has no session log yet (`AppModel.logFile`).
- **Screenshots without stealing focus:** `make snapshot SCENE=<name>` and `make snapshots` are both silent: the render window is an `OffscreenWindow` (Snapshot.swift) that overrides `constrainFrameRect`, so AppKit can't pull it from (-4000,-4000) onto a screen, and it is transparent and click-through. Before that, titled windows were clamped on-screen and flashed above the user's windows (the frontmost app didn't change, but a window appeared). Prefer a single scene when you only need one, since `make snapshots` launches the app once per scene. A detached raw launch of `build/Dashy.app/Contents/MacOS/dashy` also leaves the frontmost app alone. The live main window can be captured in the background: find its CGWindowID (a few lines of Swift over `CGWindowListCopyWindowInfo`, matching the owner pid and `kCGWindowIsOnscreen`), then `screencapture -x -o -l <id> /tmp/x.png`, with `dangerouslyDisableSandbox`. It failed with "could not create image from window" until Screen Recording was allowed for the terminal. The menu bar popup is a panel that only opens from a status-item click, so check it with `make snapshot SCENE=menubar`.
- **Performance:** `.build/release/dashy --bench [all]` (build with `swift build -c release --build-system native --product dashy`) times card selection, the Settings font pickers, the New Agent sheet and archiving against your real `state.json`, read-only (no persistence, no adapter). `all` also loads archived agents for a bigger grid; `DASHY_BENCH_ROUNDS` repeats selection, handy with `sample <pid> 10` to see where the time goes. Other agents building make the numbers noisy, so A/B two binaries interleaved. In the live app, `DASHY_PERF=1` logs main-thread busy time after select, archive, ⌘, and the New Agent sheet to `~/Library/Logs/dashy/perf.log`.
- **Bundle-only features:** notifications, the Dock badge and the menu bar item only work from the bundle. `UNUserNotificationCenter` traps without a bundle id; `Notifier` guards against that.

## Sub-agent test passes

The user likes an independent Sonnet "test pass" after each feature. In the brief:
- Name the files, scenes and risks.
- Tell it not to edit Sources/ and not to relaunch the user's running app.
- Tell it to build with its own `--scratch-path`.

Then fix what it finds, re-verify and commit.
