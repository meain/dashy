# Remote protocol (dashy-remote/1)

How a phone talks to the running app. The transport is a WebSocket on a TCP port served by the app. It is reached directly on the LAN or Tailscale, or over iroh (see "iroh" below), which carries the same bytes. Code: `DashyCore/Remote/`, `iroh/`.

## Transport

- `GET /` serves the web client, `GET /ws` upgrades to a WebSocket. One port, default 7878.
- One JSON object per WebSocket text frame. Only private-network peers (RFC1918, Tailscale CGNAT, loopback, link-local, ULA) are accepted.
- State sync, not replay: after a reconnect the client calls `agents` and `open` again.

## iroh (away from the local network)

`iroh/` is a small Rust crate that builds `dashy-iroh`, a byte pipe between iroh streams and TCP sockets (ALPN `dashy-remote/1`). It knows nothing about the protocol, so the WebSocket handshake, `pair`, `hello` and the tokens run end to end through it. iroh gives QUIC with end-to-end encryption, hole punching, and the public n0 relays and discovery as fallback, so no port forwarding or Tailscale is needed.

- Mac: `RemoteIroh` (`DashyCore/Remote/RemoteIroh.swift`) runs `dashy-iroh listen --key <data folder>/iroh.key --target 127.0.0.1:<remote port>` while the remote is on and Settings → Remote → "Also reach it from anywhere (iroh)" is on (default). Each iroh stream becomes one loopback TCP connection to the server, so the server sees a loopback peer. The key file keeps the endpoint id stable. The binary is bundled as `Contents/MacOS/dashy-iroh` (`make app` builds it; `make iroh` builds it alone), or found through `DASHY_IROH_BIN` or `iroh/target/{release,debug}`. The sidecar prints JSON status lines (`starting`, `ready`, `peer`, `error`) and exits when its stdin closes.
- Phone: the app runs `dashy-iroh connect --node <endpoint id>` (packaged as `libdashy_iroh.so`, built by `scripts/build-iroh-android.sh`, which looks for the NDK under `$DASHY_ANDROID_SDK` or `~/Android/sdk-dashy`), which listens on a loopback port and dials the Mac per connection. The WebSocket client connects to `ws://127.0.0.1:<port>/ws`. The client races the two routes: the one that worked last (saved per instance, LAN on a first run) starts first, the other joins 300 ms later or at once if the first fails, and the first socket to open wins. Timings are logged under the tag `DashyConnect`.
- Pairing link: `dashy://pair?node=<endpoint id>&code=<code>&lan=<url>&name=<mac>[&debug=1]` (`debug=1` only from a debug instance, whose remote port defaults to 7879 so it can run next to the primary one; the QR in Settings → Remote when iroh is online; `dashy-cli remote pair` prints it as `iroh link`). The older `http://host:port/#pair=<code>` link still works. `remote` status has `iroh: {online, id, error}`.
- Trust: anyone who knows the endpoint id can reach the `hello`/`pair` gate, the same as anyone on the LAN. Pairing codes are single use with five tries, and every other command needs a token.
- iroh only (`AppSettings.remoteIrohOnly`, Settings → Remote, default off): the listener binds 127.0.0.1 (`RemoteServer.localEndpoint`, plus a loopback check on accept), so only the sidecar reaches it and LAN and Tailscale access stop. Toggling restarts the listener. `RemoteHost.urls()` is then empty, so the QR, the pairing link (no `lan=`) and `remote` status (`irohOnly: true`, no `link`) advertise no LAN address; pairing waits for iroh to be online.

## Frames

- Request: `{"id": 7, "cmd": "send", "args": {...}}`
- Reply: `{"id": 7, "ok": true, "result": {...}}` or `{"id": 7, "ok": false, "error": "..."}`
- Event: `{"event": "agents", "data": {...}}`

## Auth

The first request must be one of these, anything else gets an error and the socket is closed.

- `hello {protocol: 1, token}` → `{protocol, host, debug, device: {id, name}}`. `debug` is true for a debug instance (`DashyPaths.isDebugInstance`); the phone marks it with an orange DEBUG badge. `pair` replies with `debug` too.
- `pair {code, name}` → `{token, deviceId, host}`. The code is shown on the Mac (Settings → Remote), is single use and expires in 5 minutes. Five wrong tries burn it. The token is kept by the phone; the Mac stores only its hash.

After either succeeds the server sends an `agents` event.

## Commands (allowlist)

- `agents {}` → `{agents: [AgentCard]}`
- `open {agent, limit?}` → `{agent: AgentCard, entries: [Entry], total, hasMore, meta: Meta}`; subscribes this connection to `thread` events for that agent (one open agent per connection). Default limit 80 newest entries.
- `history {agent, before, limit?}` → `{entries, hasMore}`: entries with index `i` lower than `before`.
- `close {}` → stops thread events.
- `send {agent, text, interrupt?, images?: [{mime, data, name?}]}` → `{agent: AgentCard}`. Attachments are base64, at most 4 and 10 MB each; the Mac saves them in `/tmp/dashy-remote-uploads/` (`/tmp/dashy-debug-remote-uploads/` for the debug instance; `RemoteUploads`) and adds "Attached file" lines. The folder is created 0700 and files 0600 (never following or replacing an existing path); a folder there that is a symlink, belongs to someone else or is open to group or others fails the send with an error rather than being written into. Builds before this saved to `remote-uploads/` in the app-support folder, which is left as it is. With `name` (a picked file, not a photo) the saved file keeps that name after an id prefix. Answering a question or form is also `send` (it declines the question and sends the text).
- `stop {agent}`: interrupts the turn.
- `resume {agent}`: starts a paused agent (`meta.paused`: no live session, e.g. after the Mac app restarted) without sending a message; sending one also resumes it.
- `approve {agent, request?, option?}` and `deny {agent, request?}`: permissions only. No "always allow" from the phone: `approve` without `option` picks allow-once.
- `start {project, prompt, plan?}` → `{agent: AgentCard}`. `project` must be one of the paths from `projects`.
- `projects {}` → `{projects: [{path, name}]}`: recent and indexed projects.
- `archive {agent}`, `bookmark {agent, on}`, `fork {agent}`.
- `ping {}`.
- `agents {archived: true}` → `{agents: [AgentCard]}` of archived agents (state `archived`, newest first; read-only, no thread).
- `schedules {}` → `{schedules: [Schedule]}`; `schedule {name, action}` with action `pause`, `resume` or `run` (run starts a run now and returns at once). Schedule: `id, name, spec, enabled, prompt, project, next?, lastRun?, lastResult?, lastAgent?`.
- `files {agent}` → `{files: [{path, added, removed, isNew}]}`; `diff {agent, path}` → `{path, added, removed, lines: [{t, text}]}` where `t` is `+`, `-`, space, or `@` (hunk header), at most 600 lines, all of the agent's edits to that file in order.
- `stop-process {agent, id}`: stops one background process listed in `meta.background`.
- `wakeup-cancel {agent, id}`: asks the agent to cancel one cron listed in `meta.wakeups` (`cancellable`); it takes one turn, and `cancelling` is true until the agent confirms.
- `set {agent, option, value}`: changes a picker listed in `meta.config` (mode, model, effort); returns the card.
- `quick-replies {}` → `{replies: [{id, label, prompt, when}]}`, the Mac's quick-reply chips with the user's wording.
- `notes {query?, language?, state?}` → `{notes: [{id, title, language, preview, chars, modified, pinned, archived}]}` (newest edit first, at most 100; `state` is `active` or `archived`, an archived note being one whose tab was closed, and both are returned when it is left out); `note.read {id}` → the same fields plus `text`; `note.add {text, language?}` → `{id, title, language}`; `note.edit {id, text? | find+replace? | append?, language?}`; `note.rm {id}` (moves the file to `notes/.trash`); `note.pin {id, on}`; `note.archive {id, on}` (closes or reopens the tab; a pinned note must be unpinned first). These are the same commands the `note_*` MCP tools use (`ControlHandler.noteCommand`), so a note is limited to 100,000 characters and `id` may be a prefix of 3 or more characters. Edits made on the Mac show up on the next `notes` call.
- `board {status?, limit?}` → `{board: [{id, title, summary, kind, key, source, status, replies, posted}], unread}` (newest activity first, at most 50; `status` is `unread`, `read` or `done`, all of them when left out; `unread` counts unread entries that aren't done); `board.read {id}` → the same fields plus `body` (markdown), `links`, `buttons [{label, text}]`, `thread [{author: user|agent, text, date}]` and `poster` (`live`, `archived` or `gone`); `board.reply {id, text}` (audited; the Mac's reply box path: the reply is stored, the poster is woken, from the archive if needed, and a deleted one gets a new agent with the entry as context; it never waits for the agent, so the answer shows on a later `board.read`; `text` is required; a decision's button just sends its `text` through this); `board.mark {id, done?, unread?}` (audited). `id` may be a prefix of 4 or more characters. They map to the control commands `board.ls`, `board.read`, `board.say` and `board.mark` (`Control/BoardCommands.swift`); the `agent` argument is not forwarded, so the phone always sees every source. There is no board event: the web client polls `board` every 8 seconds (and `board.read` while an entry is open) and the home screen's ✉ badge shows `unread`.
- `open` and `history` also accept the id of a subagent from `meta.subagents` (read-only thread).

`agent` is the id from AgentCard.

### Review (what the Mac's Review screen shows)

- `review.repos {agent}` → `{repos: [{root, name, kind: jj|git|none, error?, commits: [{id, commitId, shortId, subject, author, date, isWorkingCopy, state: new|partial|reviewed|changed, files?, done?}]}]}`. Commits are oldest first. `files` and `done` are present once that commit's diff has been loaded (`review.commit`). The repos are built like the Mac's Review (`VCSDetector.detected(_:for:)`), so in a git repo with no remote where the agent commits on `main` its commits are listed from the session start (see sessions-and-vcs.md). A directory without a repository lists one pseudo commit `tool-edits` rebuilt from the agent's edits.
- `review.commit {agent, repo, commit}` → `{commit, body, files: [{path, status, added, removed, isBinary, reviewed}]}`.
- `review.diff {agent, repo, commit, path, ignoreWhitespace?}` → `{path, status, added, removed, isBinary, reviewed, truncated, lines: [{t, old?, new?, text}]}`, `t` is `+`, `-`, space or `@` (hunk header). At most 3000 lines. With `ignoreWhitespace` the Mac re-diffs the commit with `--ignore-all-space` (cached per commit, as the Mac's Review toggle does) and adds `ignoresWhitespace: true` and `whitespaceOnly` (every change in the file is whitespace, so `lines` is empty); `added`/`removed` count what is shown, while `reviewed` and `review.mark` keep using the full diff's fingerprint. The phone's diff has this under ⋯ → Ignore whitespace, and a local find bar (🔍) that highlights matching lines and steps through them.
- `review.mark {agent, repo, commit, path?, reviewed}`: a file mark, or the whole commit when `path` is omitted (like the Mac's commit tick).
- `review.comments {agent}` → `{comments: [Comment]}`; Comment: `id, state: draft|sent|resolved, hint, body, createdAt, anchor: {repo, path, start, end, oldSide, change?, commitId?, subject?, quoted}, replies: [{id, author, text, date}]`.
- `review.comment {agent, repo, commit?, path, start, end?, oldSide?, quoted?, body}` → `{comment}` (a draft). `commit` is omitted for files as they are now (working copy, Files tab).
- `review.comment.edit {id, body?, resolved?, reply?}` and `review.comment.delete {id}`.
- `review.send {agent, ids?}`: sends the drafts (all of the agent's, or `ids`) to the agent as one message → `{sent}`.

### Files (the repo browser)

- `fs.list {agent, repo?}` → `{repo, files: [path], truncated}` (the folder as it is on disk: ignored and untracked files included, only `.git`, `.jj` and `node_modules` left out; capped at 20000).
- `fs.search {agent, repo?, query, case?, regex?}` → `{repo, hits: [{path, line, text, ranges: [[start, end]]}], files, truncated}`: the Files tab's content search (ripgrep, `grep` without it) in the repository's folder, read-only so not audited. The query goes as an argument after `--`, never through a shell; `.git`, `.jj` and `node_modules` are skipped, and at most 200 hits come back (`truncated` says the list was cut). `ranges` are character offsets in `text` (cut at 300). The phone shows it as the Content toggle (with Case and Regex chips) in the file browser and opens a hit at its line.
- `fs.read {agent, repo?, path, raw?}` → `{path, size, binary, tooLarge?, text?, etag?, data?}` (text files up to 1 MB). With `raw`, any file up to 8 MB comes back as base64 in `data` (images, "open in another app").
- `fs.image {path}` → `{path, size, binary, data?, tooLarge?}`: an image anywhere on the Mac, for markdown images on the phone that live outside the agent's repositories (a screenshot, `/tmp`). Not tied to an agent. The path must be absolute or start with `~/`, no `..`; symlinks are resolved, nothing inside a hidden folder, a regular file of at most 8 MB, and the bytes must be a PNG, JPEG, GIF, WebP or BMP. The phone tries `fs.read` through the agent's repos first and falls back to this, so Board, Notes and quick ask (which have no agent) show absolute-path images too.
- `fs.resolve {agent, paths: [text]}` → `{resolved: {text: {repo?, path?, abs, line?, outside?}}}`: which inline-code spans from a reply are files, decided by the Mac's chat-link rules (`PathRef.parse` then `PathRef.resolve` under the agent's cwd and repo; at most 200 spans). A repository file has `repo` and a repo-relative `path`; an absolute or `~/` file elsewhere has `outside: true` (same path rules as `fs.file`). Spans that aren't files are left out. The phone sends the spans that have a `/` or an extension, caches hits and asks about a miss again after 20 s, and underlines the hits; a tap opens the viewer at `line`.
- `fs.file {path}` → `{path, size, binary, tooLarge?, text?}`: a text file anywhere on the Mac, read-only (up to 1 MB), for chat links with `outside: true`. Absolute or `~/` path, no `..`, symlinks resolved, nothing inside a credentials folder (`.ssh`, `.gnupg`, `.aws`, `.kube`, `.azure`, `.docker`, `.password-store`, `Keychains`); other hidden folders such as `.martifacts` are allowed, as for the Mac's chat links (`fs.image` still refuses every hidden folder).
- `fs.asset {base, ref}` → `{size, mime, data?, tooLarge?}`: one file an HTML report refers to by a relative URL, so the phone's HTML viewer shows its images, stylesheets and scripts (it only fetched the HTML). `base` is the report's absolute path (same rules as `fs.file`); `ref` is the relative URL (query and fragment dropped, `%xx` decoded). The asset must lie inside the report's own folder: no absolute `ref`, no `..`, symlinks resolved and a link out of the folder refused, nothing inside a credentials folder, a regular file of at most 10 MB (`tooLarge` beyond). `mime` comes from the extension (`RemoteReview.assetMime`). The phone loads the report with a fake `https://report.dashy.invalid/r/` base URL, answers those requests from `shouldInterceptRequest` through this command (GET only, anything else on that host gets 403/404, other hosts go to the network as before), and keeps up to 40 MB in memory per open report. Scripts in the report run as before, with file access off.
- `fs.write {agent, repo?, path, text, etag?}` → `{etag}`. Paths are confined to the agent's repositories: no `..`, no symlink out, nothing in `.git` or `.jj`. With `etag`, the write is refused if the file changed since it was read.

### Widgets (what agents publish with `widget_set` / `widget_patch`)

- `widgets {agent}` → `{widgets: [Widget]}`: the live (unexpired) widgets in the Mac's order, pinned first, then newest first. `open` also returns `widgets`, and while a thread is open the `widgets` event keeps it current.
- `widget.check {agent, widget, block, index, on}` → `{widgets: [Widget]}`: tick (`on: true`) or untick a row. `block` is the block's `index` or `id`. For a `checklist` block `index` is the item; for a `markdown` block it is the line number (0-based, the block's `text` split on `\n`) of a `- [ ]` / `- [x]` line. Asking for the state a row already has does nothing. A checklist with `notify: true` also sends the agent "Ticked “<row>” in widget “<title>”" (Unticked when off), as a tick on the Mac does. Uses `AgentStore.toggleWidgetItem` / `toggleWidgetLine`.
- Buttons need no command. `action`: `send {agent, text: action}`; `open`: open the http(s) link on the phone; `copy`: put the text on the phone's clipboard. A button with `confirm: true` must be confirmed on the phone first (the Mac arms it on the first press and acts on the second).

### Quick ask (the Mac's ⇧⌘N helper)

The same hidden haiku helper as the Mac's quick-agent panel (`QuickStart.prepare` + `AgentStore.quickAsk`: read-only tools, nothing saved, permissions refused), picking from the phone's `projects` list. Code: `Remote/RemoteQuickAsk.swift`. Jobs belong to the device that made them and are dropped after 30 minutes (at most 20 kept).

- `quickask {text, previous?}` → QuickAsk (state `working`), at once. `previous` is the id of an answered ask, for follow-ups ("and China?").
- `quickask.read {id}` → QuickAsk. The connection that asked also gets a `quickask` event (QuickAsk) on every change, so polling is only needed after a reconnect.
- `quickask.agent {id}` → QuickAsk (state `starting`), at once: starts a normal agent (no countdown). A `task` uses the helper's pick; any other state (an answer, a failure, still working) asks the helper for a pick first, like ⌘↩ on the Mac, and an answer is passed on as "A quick answer was already given". The project must be in `projects` and a mode the phone can't pick falls back to the default, as with `start`. Ends `started` with `agent` set (the new agent also arrives in the `agents` event), or `failed`.
- `quickask.cancel {id}`: stops it and forgets it.
- `quickask` and `quickask.agent` are audited.

### Managing agents and starting them

- `options {provider?}` → `{provider, providers: [{id, name}], modes, models, efforts, isolations: [{value, name}], defaults: {mode, model, effort, isolation}}` for that agent (the Mac's default agent when `provider` is left out). `providers` lists the agents that are on and is empty while only Claude is, so a client shows no agent choice until then. For a non-Claude agent the lists are whatever its sessions reported (modes are its own, not the four phone modes; for OpenCode they are Dashy's levels with the display names, without Bypass permissions, which stays on the Mac like bypassPermissions, and `set`, `start`, `begin` and schedules refuse it) and `hasModes` and `hasEfforts` say whether the agent has them at all. `starred` and `recent` list the models starred on the Mac and the last picked for that agent (the phone shows them first on a long list's search page), `model.star {provider?, model, on?}` stars or unstars one (a toggle when `on` is left out) and returns `{starred}`, and a `start` with a model notes it as recent. Models and efforts come from the shared `AgentOptions` list (so a model the adapter reported shows up), modes are the four phone modes.
- `start {provider?, project, prompt, plan?, planOnly?, isolation?, model?, mode?, effort?, title?, resume?}`: `plan` starts in plan mode, `planOnly` stores the prompt without starting ("Plan for later"), `resume` is a session id from `past-chats` (which also takes `provider`). `provider` is the agent to run on (the Mac's default when left out; naming `claude` is kept even when another agent is the default); a Claude start still limits `mode` to the phone modes, another agent takes its own modes. `mode: "default"` is Manual (the id `options` lists for it); only a missing or empty mode takes the Mac's default mode. For `model` and `effort`, "default" means the Mac's default, as in the New Agent sheet (`RemoteSession.startChoices`). A `resume` of a session another agent already has is refused with that agent's title and short id (fork it, or unarchive it when archived), and a resume that fails leaves no agent behind.
- `past-chats {project}` → `{chats: [{sessionId, title, updated}]}`.
- `pin {agent, on}`: Pin to Top (AgentCard `pinned`); the phone lists pinned agents first, in a "📌 Pinned" section, in every sort. `unread {agent, on}`: Mark as Unread (`on: true`, an idle agent only: back to `done` until it is looked at on the Mac) or Mark as Read (`on: false`). Both run the control commands of the same name and return the card; the phone's card ⋯ menu has them, plus Tag….
- `snooze {agent, until}` and `unsnooze {agent}`: the Mac's Snooze (`store.snooze`/`unsnooze`). `until` is `message` (its next message), `done` (end of its turn), `1h`/`3h` (any `<n>m`/`<n>h`), `tomorrow`/`monday` (9:00 on the Mac's clock) or a future ISO time. Audited; both return the card, whose `snoozed` is `{kind: date|message|done, until?}` while snoozed. The phone's card ⋯ menu has Snooze… (a sheet of the presets) and snoozed agents fold into a Later row at the bottom of Agents (tap to unfold, Wake now per agent).
- `btw {agent, text, chat?}` (audited) starts a /btw side question and returns `{chat}` at once, because an answer takes a while and a phone's commands run one at a time. `chat` continues an earlier side chat (capped at 12 questions), otherwise a new one starts. It is the Mac's `SideChat` (a throwaway fork of the agent's session, tools run without a card to approve them, as for `dashy-cli btw`), saved on the agent so the Mac lists it under Past too. `btw.get {agent, chat}` and `btw.list {agent}` (newest first, running ones included) return `{chat}` / `{chats}` where a chat is `{id, title, createdAt, updatedAt, answering, turns: [{question, answer, askedAt, error?, tools: [{id, kind, title, subject, failed}]}]}`. The phone offers `/btw` in the composer's slash list, shows the chat as a card above the composer (tool rows, answer, Past, New) and polls `btw.get` about every 1.2 s while `answering`.
- `shell {agent, text, keep?}` (audited) runs a `!command` from the composer; `text` is the whole prompt with its leading `!`. It is the Mac's own runner (`AgentStore.runShell`: zsh in the agent's folder, 120 s limit, the agent gets the command, folder, exit code and a capped output, `\!` is not a command and goes through `send` as a literal `!`). `keep: true` is the Mac's ⌘↩ (run, keep the output for the next message, no turn). It answers `{running: true}` at once; the run shows up as an entry with `shell: {command, cwd, exitCode, seconds, output (last 20 KB), totalLines, truncated, timedOut, kept}` (a user turn carrying its output, or a `notice` with `kept: true`). `shell.status` returns `{enabled}` for this phone so the composer can show SHELL enabled or disabled. Trust model: the command runs arbitrary code on the Mac as the user, so the Mac decides everything and the phone is never trusted. It is off for every device until the Mac's Settings → Remote turns on "Shell commands" for that device (`RemoteDevice.shellEnabled`, stored in `remote.json`, read fresh on every call, so a revoke or a switch-off applies at once, and no protocol command can change it). It is refused for a subagent thread, for an agent without an existing folder, for text that isn't `!command`, and while another shell command runs on that agent. Every run is written to `remote-audit.log` with the device name, the folder and the full command (4000 characters, control characters flattened to spaces), and so is every refusal (`shell REFUSED (reason)`); turning the switch on or off is logged as `Mac`. The phone shows the composer amber with a SHELL tag, a menu with "Run, keep output for next message", and when the switch is off a disabled SHELL tag with a hint to turn it on at the Mac.
- `context.breakdown {agent}` → `{used, size, canCompact, rows?, suggestion?}`: the Context row's sheet (`ContextBreakdown`, built when asked for since it reads the files the agent read). `used`/`size` are the adapter's tokens; `rows` (none before any usage) are `{kind, title, tokens, count, top?: {label, tokens, count}}` in Mac order (`rest`, `files`, `commands`, `edits`, `subagents`, `lookups`, `chat`) and every figure in them is an estimate, shown with "≈". `suggestion {entry, label}` is the Mac's "Summarize from before <label>" and is only sent while the Mac would offer it (`canSummarize`); the phone shows it when the largest item holds 8% or more of the window and sends it as `summarize {agent, entry}`. `compact {agent}` (audited) starts a compaction (resuming the agent if needed) and returns `{agent}` at once, the card's chip then says `compacting`; a failure lands in the Mac's error banner. `compact.undo {agent, id?}` and `compact.redo {agent, id?}` (audited) wait for the new session and return `{agent}`. They go through the control `compact` command (`action` undo/redo).
- `send {…, afterFree: true}` and `start {…, afterFree: true}` hold the message (or the new agent's start) until no other agent in the agent's repo is busy, as the Mac's ⌥↩ does (`AgentStore.sendWhenFree` / `startWhenFree`). The card then has `queued: {place, waitingOn: [title], held, text?}`. `queue.release {agent}` sends it now and `queue.cancel {agent}` → `{text, agent}` takes it back (the text goes to the composer). Both audited. The phone's Send button opens "Queue when repo is free" on a long press; the thread shows a banner with Send now and Cancel and the card an amber "queued · 1st" pill. Not to be confused with `queue.edit` below, which is a message the adapter holds inside the agent's own turn.
- `queue.edit {agent, entry}` → `{text}` and `queue.remove {agent, entry}`: take back a message you sent while the agent worked (Entry `queued: true`, set on a user entry the adapter still holds; the entry is re-sent when it is taken in). Both run the control command `unqueue` (`AgentSession.withdrawQueued`), which cancels the running turn and sends the other queued messages again in order, as on the Mac; refused when the message is no longer queued. Audited. The phone dims a queued bubble with a "queued" chip, Edit (puts the text in front of the composer draft) and a Remove that asks a second tap. Attachments aren't handed back, only the text.
- `begin {agent, mode?}`: starts a planned agent. `rename {agent, title}`, `tag {agent, tag}`, `unarchive {id}`, `delete {id}` (archived and not bookmarked only).
- `versions {agent}` → the agent summary plus `versions` (outline order: `id`, `label`, `kind`, `depth`, `current`, `turns`, `parent`, `gone`, `activity` and `detail` for a version that is running), `switch {agent, version}` and `branch {agent}` (both return the same shape). `rewind {agent, entry, kind: "fork"}` makes a new version at a message and leaves the current one running; `fork {agent, entry?}` copies the conversation (up to `entry`) into a new card. The thread `meta` carries `versionCount` and `versionsActivity` (what the background versions are doing: working, needs you, finished, error) for the versions icon. When another version of the card comes on screen (a switch, rewind or fork, from the phone or the Mac) the open thread is re-sent whole (`reset: true`) and the phone keeps getting updates for the new one. The Android app has the versions sheet and the message actions; the web client doesn't use them yet.
- `rewind {agent, entry}` → `{text}` (the user text that was cut) and `summarize {agent, entry}`; `entry` is an Entry `id`. Both change the conversation, so the phone asks first. `set`, `rename`, `unarchive`, `rewind` and `summarize` check and audit here, then run the control command of the same name (`Control/AgentManageCommands.swift`), the one `dashy-cli` uses.
- `retry {agent}`: the error banner's Retry, which resends the messages whose prompt failed with a transient error (overloaded, rate limit, network), once; `meta.canRetry` says it is offered and the phone puts the button on the newest `error` entry. `continue {agent}`: the Continue chip, which sends "Continue from where you were interrupted." while `meta.continueEntry` (the id of the "Adapter exited… interrupted" row) is set. Both are audited and run the control commands of the same name (`AgentStore.retryFailedPrompt`, `continueInterrupted`); each fails when nothing is offered, so a double tap sends once.
- `export {agent, format?: markdown|html, tools?, truncateOutput?, subagents?, thinking?, diffs?, redact?}` → `{text, format, name}`: the chat as one file, rendered by `ChatExport` exactly as the Mac's export popover does (every switch left out keeps the Mac's default: all on, redaction off; `html` by default). `name` is the file name the Mac would suggest. Audited; over 12 MB fails with a hint to turn off tool calls or subagents. The phone's thread menu has Export…, a sheet with the switches (its defaults: markdown, tool calls and diffs on, subagents and thinking off, redact on), Share… (the Android share sheet with the file) and Copy.
- `schedule.add`, `schedule.edit`, `schedule.rm`, `schedule.runs`: the same arguments as `dashy-cli schedule` (name, prompt, when, project, isolation, model, mode, effort, catch-up); `project` must come from `projects`.

## Events

- `agents {agents: [AgentCard]}`: the whole list, whenever any card changes.
- `thread {agent, entries: [Entry], total, reset, meta?}`: entries are upserts by `id`, ordered by `i`. If `reset` is true, replace everything held for that agent. `meta` is present only when it changed.
- `widgets {agent, widgets: [Widget]}`: the open thread's whole widget list, whenever it changes (its own change flag, so a busy meta doesn't resend widgets). An expiry shows up within the 15 s resync.
- `quickask` QuickAsk: to the connection that asked, on every change (streamed text, activity, state).
- **How they're produced** (`RemoteHost.tick`, `RemoteSession.publishThread`): change-driven, not a fixed tick. Each card, the agent list and an open thread's window (last 60 entries) and meta are built under Observation tracking (`ChangeFlag` in `RemoteChanges.swift`); a change to anything they read sets the flag and wakes the publisher, which rebuilds only flagged cards and re-encodes only window entries whose inputs (entry, tool call, subagent link) changed. Publishes are at least 250 ms apart, so a streaming agent still goes out at most four times a second; an idle Mac does nothing while a phone is connected. A full rebuild and compare runs every 15 s as a backstop for state Observation can't see. What is sent is the same as before.

## Shapes

AgentCard

```
id, title, state, project, cwd, turn, cost, pending (count), bookmarked, pinned, snoozed? ({kind, until?}), compaction? ({kind: compacting|soon|undo|redo, at? (soon: the idle compaction time, which the phone counts down to in the last 10 minutes), id? (undo/redo: the mark)}), updated (ISO 8601),
tag?, model?, mode?, lastMessage? (the agent's last reply on one line), lastUser? (your last message on one line), error?, schedule?,
activity (one line: what it is doing now), context (0..1 used fraction),
nextWakeup? ({title, due?}: the soonest pending wakeup, so an idle agent that will wake itself isn't read as finished),
widgetSummary? ({text, tone?, callout, progress?}: the Overview card's widget line, `AgentRecord.widgetHighlight`: the first callout
  (callout true, tone defaults to warn), else "<pinned widget title>: <summary>" with that widget's first progress block as progress 0..1),
pendingRequests: [Request]
```

`state` is one of needs-you, error, working, starting, done, background, idle, planned.

Request

```
id, kind: "permission" | "question" | "form" | "url", summary, plan (bool, plan approval),
options?: [{id, name, kind}]        (permission; kind is allow_once, allow_always, reject_once, reject_always)
command?: full shell command         (permission on a Bash-like tool)
detail?: path or other key argument (permission)
questions?: [{question, options: [label]}]   (question)
url?
```

Entry

```
i (index), id, kind: user | agent | thought | tool | notice | compaction | summary | turnEnd | error,
text, turn, date (ISO 8601), tool? (kind == tool), wakeup? (true on the notice that marks where a wakeup fired)
```

Tool

```
id, title, kind (read, edit, execute, search, ...), status (pending, in_progress, completed, failed),
command?, description?, paths: [string], exitCode?, output? (last 4000 chars),
diffs: [{path, added, removed, lines: [{t: "+" | "-" | " ", text}]}]  (lines capped at 80 per file)
subagent?: id from meta.subagents (on the thread's row for a subagent)
widget?: Widget (a `widget_show` call, read from the call's input; the phone draws it in the thread instead of a tool row, and never folds it into a run)
```

Meta

```
state, title, activity, context, cost, mode?, model?,
plan: [{content, status}], background: [{id, title, state, canStop}],
wakeups: [{id, kind: wakeup|cron, state: pending|fired|cancelled|expired, title, prompt? (not for loop sentinels), due? (ISO, read from the adapter's text so good to a few seconds), firedAt?, expires?, schedule?, recurring, cancellable, cancelling, fired (count), reply? (first line of the agent's reply after it fired)}],
subagents: [{id, label, state}], paused (bool), sessionId, changedFiles: [string], pendingRequests: [Request],
suggestedReplies: [string], commands: [{name, description}] (slash commands),
config: [{id, name, category, current, options: [{value, name}]}],
links: [{url, title?, count}],
canRetry (bool: `retry` would resend the last failed message), continueEntry? (the interrupted row that offers `continue`)
```

Widget (`RemoteJSON.widget`; optional fields are left out when unset)

```
id, title?, pinned (bool), open (bool: the Mac's open or collapsed state), updated (ISO), expires? (ISO),
summary? ({text, tone?}: what the agent set, else derived from the first callout, progress, metric, steps or checklist),
blocks: [Block]
```

Block: `type`, `index` (position in the widget), `id?`, then the fields its type uses. `tone` is `ok`, `warn` or `error`.

```
markdown   text (may hold "- [ ]" / "- [x]" lines: tickable with widget.check)
progress   label?, fraction (0..1), detail?, tone?
metric     label?, value, detail?, tone?, since? (ISO: show a live age), trend? ([number], a sparkline)
checklist  items: [Item] (done), notify? (a tick tells the agent)
steps      items: [Item] (state: the agent's word, status: done|running|todo|failed|held when the word is known, note?)
stats      items: [Item] (text = label, value, tone?)
kv         items: [Item] (text = key, value)
chips      items: [Item] (text, tone?)
links      items: [Item] (text, url?, note?)
table      columns: [string], rows: [[string]]
compare    columns (first is the row name, e.g. Test, Before, After), rows
callout    text, tone? (the Mac uses warn when unset), buttons?
buttons    buttons: [Button]
code       text
file       path, label? (a path on the Mac)
log        lines: [string] (oldest first), max? (show only the last max lines)
```

Item: `text, done?, url?, note?, state?, status?, value?, tone?`. Button: `label, confirm (bool), primary (bool)` and exactly one of `action` (send it as a message), `open` (http(s) link) or `copy` (text for the clipboard).

QuickAsk (`RemoteQuickAsks.json`)

```
id, question, state: working | answered | task | starting | started | failed,
text (the answer: streamed while working, final once answered; empty for a task),
activity? (what the helper is doing: "Running gh pr view…"), sources? ([string], answered),
task? ({project, name, isolation, summary, model?, mode?, effort?, context?}: the helper's pick, once it says it is a task),
agent? (AgentCard id, once started), error? (failed)
```

## Not on the phone

Settings (including the per-device switch for `!` shell commands, which only the Mac can turn on), a terminal, free-path arguments outside the agent's repositories, "always allow". Every approve, deny, send, start, stop, archive, quick ask and notifying widget tick is appended to `remote-audit.log` with the device name.
