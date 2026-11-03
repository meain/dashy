# Code map and UI model

## Layout

```
Sources/DashyCore/          no UI; testable headless
  ACP/                      JSONValue, Protocol (v1 types + adapter extensions), Connection (actor), ACPClient, AdapterProcess
  Agent/AgentSession.swift  @MainActor @Observable per agent: transcript, tools, plan, usage, config, pending requests, state, preview
  Agent/AgentRuntime.swift  the one shared adapter process + connection; routes by sessionId; subagents become children
  Agent/Transcript.swift    TranscriptEntry, ToolCallState (diffs cached when content changes)
  Agent/MarkdownHTML.swift  markdown to inline-styled HTML for the rich-text clipboard (Views/CopyActions.swift sets string, HTML and RTF flavours)
  Agent/Elicitation.swift   AskUserQuestion (QuestionForm) + GenericForm
  Agent/SessionLog.swift    Claude Code session-log previews
  Agent/ClientHandlers.swift fs/* and terminal/* for the agent
  Store/AgentStore.swift    agents, create/resume/archive, isolation, comments, review marks, send()
  Store/Persistence.swift   state.json + AppSettings
  Store/Schedule.swift      Schedule (+ per-schedule event history), cron and interval specs; Scheduler.swift runs the due ones and lists a schedule's runs
  Store/ScheduleDraft.swift The Repeat choices (once, hourly, daily, weekdays, custom) as a spec string, and back
  Control/                  Unix-socket server, client and the command handler (see remote-control.md)
  Remote/                   phone remote server, devices and the `dashy-iroh` sidecar runner (see remote-protocol.md); the Rust sidecar lives in `iroh/`
  Store/Environment.swift   login PATH, adapter/claude discovery, paths
  Store/ProjectEnv.swift    per-project direnv environment (below)
  VCS/                      Shell, DiffParser, LineDiff (Myers), JJ/Git
  Review/ReviewModel.swift  comments (draft/sent/resolved), marks, ReviewPrompt
Sources/DashyApp/           SwiftUI app, executable "dashy"
  DashyApp.swift            @main Entry (--snapshot), AppDelegate, scenes, menu commands
  AppModel.swift            UI state (see below)
  Theme.swift, Typography.swift, KeyRouter.swift   look, fonts, bare-key shortcuts
  Views/RootView.swift      Overview, or the expanded agent; window chrome (HiddenWindowTitle, WindowDragRegion, HeaderTrafficLights drawn by us in every view); the system toolbar and lights are always hidden. Full-window views share `ExpandedTopBar` (ReviewView.swift)
  Views/OverviewView.swift  OverviewHeader (filter + count + new-agent capsule), pills and modes, card grid, the hover CardComposer (state-based quick replies + QuickReply) on cards, ArchivedCard, pane resize handle
  Views/ScheduleViews.swift Schedule cards, detail pane, editor sheet, Repeat fields, missed-run pills, health bars, run chip
  Views/NewAgentSheet.swift Two-step keyboard-driven new-agent sheet: a project picker (`ProjectIndex` ranks recents + a ~/dev scan), then the message with setting tokens, ⌥-key cycling, a ⌥R past-chats panel and a ⌥S "When" strip (typed spec via `ScheduleDraft.apply(typed:)`, catch-up). A local key monitor maps keys to `KeyAction`s
  AwakeKeeper.swift         IOKit assertions that stop idle sleep (and, by default, display sleep and the screensaver) while agents work (Settings → Power)
  Views/AgentPane.swift     right pane = compact Focus
  Views/FocusView.swift     full-window agent view (+ InspectorView), StatusBanner, PendingStack
  Views/RequestCards.swift  permission / question / form / url cards
  Review/TouchedRepos.swift  which directories an agent touched (tool-call paths, Bash `cd`/`git -C`/`jj -R`); `AgentSession.touchedDirectories`
  Views/ReviewView.swift, ReviewModel.swift   one Review screen over every touched directory: a rail per repo with the commits on top (the session's, then dimmed earlier commits at and behind the base, `VCS.history`, "Show more") and the scope's files below a draggable divider (`RailFileList`), a file tree for the scope (Commit / Range / All), the diff per commit with comment threads, a one-file stepper (`f`) and a send sheet. `ReviewState` holds `RepoReview`s (commits, lazily loaded diffs) and the scope. Marks: `ReviewMark` per commit (repo + jj change id, amended shows "changed" and an interdiff) and `FileMark` per file in a commit, keyed by a fingerprint of that file's diff (so a new base or new content both make it stale). Comments and marks carry `repoRoot`; nil (older data) is adopted to the agent's own repo on first open. Directories without jj/git use diffs rebuilt from tool calls. Keys: `m` mark file + next, `c` mark commit + next, `r` toggle file, `n`/`]`/`[` commits, `j`/`k` files, `a` jump to amended. RepoBrowser.swift is the Files tab (tree of the current working copy + a syntax-coloured NSTextView editor, ⌘S saves, line gutter with comment dots, ⌘⌥M comments on the selected lines into a threads rail using working-copy anchors, `VCS.listFiles`)
  Views/TerminalDrawer.swift SwiftTerm shells; TerminalManager keeps the NSViews alive per agent
  Ambient.swift             notifications (actions), Dock badge, Settings (Appearance, menu bar hotkey, notification sound)
  NotificationSound.swift   resolves/plays the custom notification sound (system name or file path)
  MenuBarController.swift   NSStatusItem + non-activating NSPanel (not MenuBarExtra/NSPopover: the hotkey must open it and take typing without activating Dashy), label with pending count
  MenuBarView.swift         popover: search, agent list, ⌘↩ message field; OpenWindowBridge
  HotKey.swift              Carbon global hotkey (default ⌃⌥D, stored in AppSettings), formatter, recorder
  Fixtures.swift, DemoRepo.swift, Snapshot.swift   fixtures + offscreen renderer
Sources/dashy-cli/main.swift headless harness
```

## UI model

- **One screen:** Overview is the only screen. No Focus tab and no sidebar. The window has no title bar: the list column has its own header (`OverviewHeader`) and the chat pane runs the full window height.
- **Selection:** `AgentStore.selectedId` is the highlighted card and the agent the right pane shows. `AppModel.overviewCursor` proxies it.
- **Full window:** when `AppModel.expandedId` is set, that agent fills the window (`FocusView`, or `ReviewView` when `reviewOpen`). Esc or ⌘[ calls `collapse()`.
- **Navigation calls:**
  - `focus(a)` highlights the agent and focuses the pane's composer. The menu bar and notifications use it.
  - `expand(a)` opens it full-window (double-click or space).
  - `toggleReview()` opens Review full-window.
- **⌘K switcher:** a floating panel over the window (`Views/SwitcherView.swift`, state in `AppModel` under "⌘K switcher"), not a filter: it never touches `AppModel.filter` (that is ⇧⌘F now) and works from the grid, a composer or a full-window agent. Rows come from `rankedAgents(matching:)`, shared with the menu bar popover; with an empty query the previous agent (`navBack`) leads, so ⌘K ↩ swaps back. ⌘↩ on a row (as in the menu bar popover) locks it as a chip and the field becomes its message (the shared draft): ↩ sends and goes there, ⌘↩ sends and stays, ⌥↩ goes with the text left in its composer, Esc steps back. While open, `KeyRouter.modalOpen` swallows menu ⌘-chords (⌘W, ⌘J, ⌘]) except text editing, ⌘K, ⌘Q and ⌘↩. Closing happens before `focus(a)` runs (next runloop turn) so the composer doesn't fight the panel's field. Snapshot scenes: `switcher`, `switcher-message`.
- **⇧⌘N quick start:** a floating panel (`Views/QuickStartView.swift`, state in `AppModel` under "⇧⌘N quick start") with one field. ↩ runs `QuickStart.resolve` (`Store/QuickStart.swift`): a headless `claude -p --model haiku --no-session-persistence` call, run from the temp dir, that gets the task, the user's defaults (Settings), and every recent or scanned repo with its remote `owner/repo` and jj/git. Repos whose remote matches a link in the task are flagged. The only tool is Bash, limited by `--allowedTools` to read-only `gh pr view/list`, `gh issue view` and `gh repo view`, with a 25 cent budget and a 60s timeout, so it can look a pull request up (size, branch) to pick the model and write up to three lines of `context`. It answers JSON; `QuickStart.parse` checks every field against the real folders and allowed values (an unknown value, or jj asked for on a git-only repo, falls back to the default or what the repo has; a bad folder falls back to the link match, else the panel shows an error and keeps the text). A field left at "default" stays nil so `AgentStore.create` applies the Settings default. The agent is a normal one (prompt = the typed text plus the context), created without moving the selection; the helper itself never appears. Esc while it works cancels. Snapshot scene: `quickstart`.
- **Menu bar popover:** the icon or the global hotkey opens it. `AppModel.menuQuery/menuCursor/menuComposeTarget` are separate from the window's selection. Up/Down move the cursor, ↩ opens the agent in Dashy, ⌘↩ swaps the search field for a message field, ↩ there sends (⌘↩ interrupts) and closes the popover, Esc goes back. Shows at most `menuLimit` non-archived, non-subagent agents; the message goes through `AgentStore.send` and the shared draft.
- **Loading a session:** while `AgentSession.isReplaying` (a resumed session replaying its history through `session/load`), the transcript, Overview card, pane stats, inspector and menu bar card show "Loading session…" instead of streaming each message, which flickered. They reveal the finished state when the replay ends. New views that read transcript data should gate on `isReplaying` the same way.
- **Drafts:** each agent has its draft in `AppModel.drafts`, shared by the card's QuickReply and both composers. If the agent couldn't start, the text comes back via `AgentStore.onSendFailed`.
- **Being watched:** `AppModel.isShowing(s)` decides whether you're looking at an agent. It drives unread marking and suppresses notifications.
- **States:** needsYou, error, working, connecting, unread (finished, unseen), background and idle, in that sort order. **Background** is idle with a shell, task or subagent still running (`hasBackgroundWork`); it has a yellow dot and only replaces the grey idle one, so an unread agent stays purple. The Inspector lists them with a Stop button each (and Stop all); the Background and Subagents tabs (below) do the same.
- **Agent tabs:** under the title (`AgentPane`, and `FocusView` above its inspector) `AgentTabBar` shows Thread plus a tab for each kind of thing the agent has, only once it has something (`AgentSession.tabItems()`; the bar is hidden while Thread is all there is). `AppModel.agentTabs/openSubagent/openProcess` hold the open tab, subagent and process per agent. Code is in `Views/AgentTabs.swift`.
  - **Widgets:** what the agent put up through the `dashy` MCP tools (`widget_set`, `show_file`; see remote-control.md), newest change first, in `Views/WidgetsTab.swift`. Native blocks only; a button sends its text to the agent as a message.
  - **Background:** a table of `AgentSession.backgroundProcesses` (running and finished; the model keeps them oldest first, the table shows the newest on top) and the selected one's output in `ProcessLog`, with filter, errors only, follow and copy. The output comes from the file the adapter reports as `outputFilePath` on its task updates (`LogTail` polls it while the view is on screen; there are no timestamps or levels in the file, so levels are guessed from words). Older adapters report no file, and the tab says so.
  - **Subagents:** a list; opening one shows its thread in place (the same `TranscriptView` as the sheet, which stays behind "Open as sheet"). It is read-only: the adapter cannot prompt a subagent (see acp.md), so the composer keeps talking to the main agent.
  - **Files and Links:** changed files with Review, and links grouped by the Settings rules. Each link shows once, placed by its last mention (`LinkIndex.items`: latest transcript title, mention count, last turn). Titles and PR/ticket state come from `LinkLookup` (`gh`, `jira`, `confluence`, a plain page fetch; paths and switches in Settings → Links), cached in `AgentStore.linkMeta`. A looked-up `gh`/`jira`/`confluence` title beats the transcript's; a weak one ("#1410") loses to any lookup. Else the short label guessed from the URL.
  - **Settings** is a sidebar of pages (`SettingsPage` in `Ambient.swift`), each a grouped `Form`.
- **Overview tabs and filters:** the header always shows the Agents, Schedules, Bookmarks and Archived tabs. State, Project and Sort follow, each only where it applies (Schedules has only Project). Project lists the projects of the open tab, so Archived offers archived projects. Sort is `AgentStore.Sort` (manual, status, last updated, newest, project, name); every sort is stable, so ties keep the manual order. The pills wrap on narrow windows (`FlowRow`, separators only between items on one row).
- **New agent defaults:** a new agent starts from Settings defaults (`AppSettings.defaultModel/Mode/Effort/Isolation`). Nothing is remembered per project any more, so the sheet only prefills the project folder.
- **Plan approval:** a request is a plan card (`PendingRequest.isPlanApproval`) when its tool call is `switchMode` or `ExitPlanMode`, or, because the adapter drops those for our AIR client, when an option id starts with `exit-plan-` or `rawInput.plan` is set. On a plan card (Overview and chat) only Approve and Reject show. Approve sends the auto-accept option (never "clear context" or "bypass"); the other allow options sit behind "More", which also has "Open plan in browser" (writes the plan to a temp `.md` and opens it in Firefox). A **Plan** button on the New Agent sheet starts the agent in plan mode (separate from "Plan for later", which stores a prompt).
- **On-device AI:** `Summarizer` (`Agent/Summarizer.swift`) asks Apple's on-device model (FoundationModels, macOS 26+, Apple Intelligence on) for the one-line card summary, notification text, suggested reply chips and workspace names. Every call returns nil when the model is missing, refuses or is slow, so each caller keeps a plain fallback. Three switches in Settings → Replies & AI (`AppSettings.onDeviceSummaries/Names/Replies`); summaries and names default on, replies off. Nothing leaves the Mac.
- **Review details:** diffs are syntax-highlighted (`CodeHighlighter`), with a wrap/no-wrap toggle, a way to expand past the hunks (`DiffExpansion`), and generated files (lockfiles, `.pb.go`, `*_generated.*`; `GeneratedFiles`) dimmed. The rail remembers its width, the chat beside the review hides with a header button (remembered), repos fold (`FoldSet`), ticking a file advances to the next unreviewed one (`ReviewOrder`), and short jj and git ids have a copy button. Agents can leave comments (`comment_on_code`) and open a commit (`review_commit`) from the `dashy` MCP.
- **Cards:** compact cards show a context-used ring, icon actions and the hover composer. The quick-reply chips (`ChipPrompt`) have prompts editable in Settings.
- **Attachments:** the New Agent sheet's first message and the chat composer can carry images and files (paperclip, drop, paste; `Views/Attachments.swift`). Drops onto the composer text go through the same handler as paste, because `NSTextView` takes drops before a SwiftUI `.dropDestination` (files used to paste as a path and images were refused); the target highlights while dragging. "Plan for later" and schedules stay text-only. The sheet's session list is titled "Past chats".
- **Overview modes:** `AppModel.overviewMode` is agents, schedules, archived or bookmarks (the tabs). Agents started by a schedule (`record.scheduleId`) are ordinary agents in the agents mode; the schedules mode lists only the schedules (filterable by project); the runs of the selected one are in its pane. `selectedScheduleId` drives the right pane in that mode.
- **Archived agents** are `AgentRecord`s in `store.archived`. Overview shows them behind the "Archived" pill, and they count towards the toolbar total.
- **Subagents** are child `AgentSession`s (`isSubagent`). Their requests bubble up to the parent's `allPending`.

## Project environment (direnv)

- **Source:** `ProjectEnv` runs `direnv export json` in the agent's folder when an `.envrc` exists at or above it. Only direnv is supported, so `use flake` and `use nix` come for free. stdin is `/dev/null` and inherited `DIRENV_*` is stripped first, because a leaked `DIRENV_DIFF` makes direnv report only a delta.
- **Filtering:** unsets, `DIRENV_*`, `SHELL`, `HOME`, `TMPDIR`, `PWD`, `TERM` and `NIX_BUILD_TOP` are dropped. The project's PATH goes in front of the login PATH, so `claude`, `jj` and `gh` still resolve.
- **Where it applies:** every `session/new`, `load` and `fork` (`AgentRuntime.sessionTools`), resolved before the serialised `session/new` queue so a cold build doesn't hold up other agents. Also `Shell.run` and agent terminals, from the cache only (they never wait), so Dashy's own git and jj hooks see it once an agent in that project has loaded it. The tool binary itself is still found on the login PATH.
- **Cache:** per `.envrc` folder, valid until a file in `DIRENV_WATCHES` (base64url of zlib JSON) changes mtime. Concurrent loads share one direnv run. A cold nix shell took 77s in testing; the timeout is 300s.
- **State on the agent:** `AgentSession.envState` (`off`, `loading`, `loaded`, `blocked`, `failed`, `stale`). The Focus banner offers Skip while loading, Allow (runs `direnv allow`, never automatic) when blocked, Retry on failure and Reload when stale. Staleness is checked at each turn end. A failure or block never stops the agent: it starts without the env.
- **Settings:** `direnvEnv` (nil = on) and `direnvOffRoots`, under Settings → Project environment.
- **Check:** `dashy-cli session "<prompt>" --cwd <project>` prints `env: loaded(vars: N)`, `blocked(...)` or `off`.
