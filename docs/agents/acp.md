# ACP and the claude-agent-acp adapter

Verified against `@agentclientprotocol/claude-agent-acp` 0.94.0. Code: `Sources/DashyCore/ACP/`, `Agent/AgentRuntime.swift`, `Agent/AgentSession.swift`.

## Install and discovery

- **Install:** `make adapter` installs it to `~/Library/Application Support/dashy/adapter/node_modules/.bin/claude-agent-acp`.
- **Lookup order:** Settings path, then `DASHY_ADAPTER`, then that path, then PATH. It's a node script, so node must be on the login PATH.
- **Child env:** we set `CLAUDE_CODE_EXECUTABLE` to the user's `claude`, so the agent uses their CLI and login. We strip `ANTHROPIC_API_KEY`, `CLAUDECODE` and `CLAUDE_CODE_ENTRYPOINT`.
- **Project env:** each session gets the project's direnv env as `_meta.claudeCode.options.env` on `session/new`, `load` and `fork` (`ProjectEnv`, `AgentRuntime.sessionTools`). The adapter merges it over its own env for that session only, so one adapter serves projects with different shells. Checked live: Claude Code's Bash tool keeps that PATH (nix paths first) and the extra variables. See "Project environment" in architecture.md.
- **Bundled plugin:** `DashyMCP.tools` also sets `_meta.claudeCode.options.plugins = [{type: "local", path}]` to the app's `Contents/Resources/dashy-plugin` (the repo's `Plugin/`: `.claude-plugin/plugin.json` and `skills/dashy/SKILL.md`; `DashyMCP.pluginPath` falls back to `Plugin/` above the executable or the working directory in dev and tests). The adapter spreads `_meta.claudeCode.options` into the SDK options (`acp-agent.js`, "userProvidedOptions") and keeps `settingSources: ["user","project","local"]`, so the skill appears as `dashy:dashy` next to the user's own. `ProjectEnv.apply` adds `env` into the same options without touching `plugins`. The always-on part is `customInstructions` (`DashyMCP.instructions`), kept short; the skill holds the how-to.
- **Logs:** adapter stderr goes to `~/Library/Logs/dashy/adapter.log`, shared by all agents.

## Transport

- **Framing:** NDJSON JSON-RPC 2.0 over stdio, `protocolVersion` 1. SIGPIPE is ignored.
- **Processes:** one adapter for the whole app, started at launch by `AgentStore.startHost` (or on the first need) and kept in `AgentRuntime`. Each agent is a session on it, with its own `cwd` on `session/new` and `session/load`.
- **Routing:** `AgentRuntime` maps sessionId to `AgentSession`. Updates for an id nobody owns yet wait in a buffer and are flushed when the id is registered. If exactly one agent is working, an unknown id becomes its subagent; with two or more there is no telling whose it is until the parent's `subagent_update` names it. The buffer holds 20 unknown ids and 200 updates each; what doesn't fit is dropped and logged once per id (`os_log` category `runtime`). A permission or elicitation for an unknown id waits up to 5s for the id to be registered (`AgentRuntime.awaitSession`) before it is cancelled. `session/new` runs one at a time, because its id isn't known until it returns.
- **Timeouts:** `Connection.request(_:_:timeout:quietSession:)` fails a request the adapter doesn't answer with `ACPError.timedOut` and ignores a late answer. `ACPClient.timeouts` sets them: 90s for `initialize`, `session/new`, `resume` and `fork`, 60s for `set_config_option`, 30s for `session/list`. `session/load` answers only after the whole replay, so its 90s is a silence limit: the clock restarts with every message for that session. `session/prompt` has none. A timed-out start leaves the agent failed with the message, and Restart tries again; the next queued `session/new` then runs.
- **Stopping:** `session/close`. A reload of the same id waits for the close to finish.
- **Crashes:** `AgentStore.hostExited` marks every agent stopped. Working agents and agents with a pending request reload through `session/load` on a fresh adapter; the others resume on their next message. The live transcript is reset before that replay (see "Loading a session" in architecture.md). A fourth crash within a minute stops the automatic reloads.
- **Order:** notifications are handled in order on the `Connection` actor. Inbound requests (permissions) each run in their own task.

## Client capabilities we advertise

These are in `ACPClient.swift` as `ClientCapabilities.all`:
- `fs` read/write, `terminal`.
- `elicitation.form` (**required**: without it the adapter disables AskUserQuestion).
- `session.notices`, `session.compaction`, `session.configOptions.boolean`, `subagents`.
- `_meta.jetbrains.air = {version: 1, capabilities: ["asyncTasks"]}`: the adapter then reports background shells, workflows and monitors as tasks (below) and lets us stop them.
- `_meta.terminal_output: true`. Bash output then arrives on tool calls as `_meta.terminal_output.data` plus `_meta.terminal_exit.exit_code`. The adapter runs Bash itself and never calls `terminal/create`. Live output (`terminal_output_delta`) is appended in place and kept to about 200,000 characters (`ToolCallState.terminalOutputLimit`; past it the oldest half goes, behind a "[… earlier output dropped]" line).
- **Decoding:** every frame is parsed once with `JSONSerialization` into `JSONValue` (`JSONValue.parse`; booleans stay `.bool`, numbers without a fraction or exponent are `.int`), and `SessionUpdate(json:)` builds the typed values (`ToolCallFields(json:)`, `ContentBlock(json:)`, `UsageInfo(json:)`, …) straight from it, with no encode-and-decode round trip. Edit tools' text that the diff content already holds is replaced in `rawInput` by a short "(N lines, shown in the diff)".

## Sessions and config

- **`session/new {cwd, mcpServers}`** starts a session.
- **`session/load`** replays the history. Dashy uses it when resuming a stopped agent.
- **`session/resume`** reconnects without a replay.
- **`session/fork {sessionId, cwd, mcpServers, _meta}`** copies the log into a new session and starts it. The cut point is `_meta.jetbrains.air.fork = {version: 1, messageId}`: an agent message id, inclusive. Without it the whole session is copied. Used by `AgentSession.rewind` (hover action in the transcript); verified by `dashy-cli rewind`.
- **`session/list {cwd, cursor}`** reads `~/.claude`. The new-agent sheet uses it via `AgentStore.listSessions`, with a 15s timeout.
- **`session/close {sessionId}`** drops a session. Used on stop, archive and restart.
- **`session/set_config_option {sessionId, configId, value}`:**
  - `mode`: default, acceptEdits, plan, auto, bypassPermissions.
  - `model`: default, opus, sonnet, haiku, …
  - `effort`.
  - A loaded or forked session comes up on the adapter's defaults (sonnet, whatever the agent ran on; checked live: `[session/models] … set-model model=sonnet` in `adapter.log` on every load). So every path that opens a session for an existing agent goes through `AgentSession.adopt`, which takes the reported options and then sets the recorded model, mode and effort (`AgentRecord.model/mode/effort`) the session doesn't already have, in that order (`reapplyPlan`): start and resume, crash reload, restart and `env --reload`, rewind and summarize (fork or new session), compaction undo (fork) and redo (load), a fork's first start, `new --resume`.
  - **Fork titles:** the SDK names every fork "<title> (fork)" and the adapter reports that as `session_info_update`, which `AgentSession.handle` copies into the card title (so rewind, summarize, compaction undo and side chats renamed cards). The adapter forwards no title to the SDK's fork, so `ACPClient.forkSession(title:)` follows the fork with `_session/rename` on the copy (best effort; the title is the agent's own, or "Fork of …" for a Fork). Chosen over filtering " (fork)" in the handler, which would also hide a title Claude Code sets on purpose.
  - `setOption` writes only the option it set into the record (`recordingChoice`), never the session's value of the others, so a defaulted model can't overwrite the agent's choice. A replayed mode change during a load isn't written either. `SessionOptionsTests` drive this against a fake adapter (`AgentRuntime(testConnection:)`).
- **OpenCode permissions (checked against `opencode acp` 1.18.21):** `session/new` ignores permission params and `_meta`. Per session only the `mode` option (an agent) changes, mid-session too. Config sources: `OPENCODE_CONFIG_CONTENT` and `OPENCODE_PERMISSION` are per process and beat a project `opencode.json`; `OPENCODE_CONFIG` loses to it; a project file is per directory and cached for the process. An `agent.<name>` with `mode: "primary"` and a `permission` block shows up in the `mode` option, and its `*` rule overrides a user config that allows everything (rules: last match wins, so write `*` first). `session/request_permission` has the options `once` (allow_once), `always` (allow_always) and `reject` (reject_once); an edit carries a diff, bash the command, and a folder outside the project arrives as `kind: other` with `rawInput.parentDir`. `always` lives in the process memory and covers every session of that project; nothing is written to config. An unanswered request waits forever; reject and a `cancelled` outcome fail the tool and the turn ends normally. `deny` removes the tool from the model's list. `plan` denies edits only; bash still runs. `opencode acp --port N` also serves OpenCode's HTTP API, where `PATCH /session/<id> {permission: [...]}` sets a per-session ruleset (what T3 Code does); Dashy doesn't use it.
- **Prompt queueing:** prompts queue inside the adapter while a turn runs (`promptQueueing`). The result is `{stopReason}`. The adapter pushes a queued prompt onto Claude Code's input at once, and Claude Code takes it in at the next tool boundary, not only at the turn's end (checked live, adapter 0.94.0, haiku: a second prompt sent during a `sleep 12` Bash call was answered in the same cycle, and the first prompt then answered `end_turn` with zero usage and no text of its own). Only `session/cancel` withdraws a queued prompt, and it cancels the running one and every queued one too (each answers `cancelled`). `AgentSession.withdrawQueued` (Edit/Remove on a queued bubble) relies on that: it cancels, then resends the remaining queued messages as one prompt in their order; `interrupt` does the same with the new message last. A message Claude already took in can't be withdrawn; the "queued" chip goes when the prompt ahead of it answers, which is when the adapter hands over, so the window where Dashy still offers Remove for a taken-in message is short but not zero.
- **Prompt errors:** an API error ends the prompt with a JSON-RPC error whose message is the result text ("API Error: 529 … overloaded_error …") and whose `data` may carry `{errorKind}` (`rate_limit`, `server_error`, …). `AgentSession.isTransient` reads both to decide whether the banner offers Retry.

## Updates (`params.update.sessionUpdate`)

- **Standard ACP updates:** message, thought and user chunks; `tool_call` / `tool_call_update`; `plan`; `available_commands_update`; `current_mode_update`; `config_option_update`; `session_info_update` (title); `notice`; `compaction_*`.
- **Adapter extras:**
  - `usage_update {used, size, cost{amount,currency}}`. The cost is **cumulative for the session**.
  - `subagent_update {sessionId: <child>, title, description, state:{state, stopReason}}`, sent on the parent's session. The child's own traffic then arrives on the child's sessionId. Unknown ids become children of the root agent. The adapter sends no `tool_call` for the Agent tool on the parent, so `AgentSession.announceSubagent` adds a synthetic `subagent-<sid>` tool row (toolName `Agent`) to the parent's thread, and `syncSubagentTool` keeps its status in step with the child's state. Clicking the row (`ToolCallView.linkedSubagent`) opens that subagent in the Subagents tab.

  - `async_task_spawned {asyncTaskId, name, taskType: shell|workflow|monitor|task, description, canStop, toolCallId, outputFilePath}`, then `async_task_progress` (changed fields) and `async_task_state_update {asyncTaskId, state: running|paused|completed|failed|stopped, summary}`. `outputFilePath` (on any of the three, when it first appears or changes) is where Claude Code writes the task's output, e.g. `/private/tmp/claude-501/<project>/<session>/tasks/<id>.output`; Dashy tails it for the Background tab. `AgentSession.asyncTasks` holds them; once one was seen, `backgroundTasks` uses them instead of guessing shells from the transcript (`sawAsyncTasks`).
- **Stopping background work:**
  - A task: request `_session/async_task/stop {sessionId, asyncTaskId}` → `{stopped}` (`ACPClient.stopAsyncTask`). The matching `async_task_state_update` follows.
  - A subagent: `session/cancel` with the **child's** sessionId cancels only that subagent (`AgentSession.cancel()` on the child).
- **Scheduled wakeups and crons are plain tool calls, not a protocol feature** (checked live, adapter 0.94.0, haiku, with `dashy-cli prompt … --trace`): `tool_call` (`_meta.claudeCode.toolName` = `ScheduleWakeup`, `CronCreate` or `CronDelete`, no input yet), a `tool_call_update` carrying `rawInput`, then a completed update whose only content is text (no structured due time; see the Wakeups entry in architecture.md for the strings). When one fires, the adapter sends agent output with no user message and no `session/prompt` from us, so the turn counter doesn't move; `AgentSession` runs it as an unsolicited turn (architecture.md). The adapter's own start and end events for such a cycle exist only on ACP v2; on v1 the one hint is that the `usage_update` after its result carries `cost`, which mid-stream usage updates don't (read from the adapter source, not checked live). In a fresh session the tools are deferred and the model loads them with a ToolSearch call first. Per-agent reading lives in `WakeupDetector` (Wakeups.swift).
- **A subagent cannot be prompted.** Checked live (adapter 0.94.0, haiku): `session/prompt` with a child's sessionId fails with `Internal error: Session not found`. The child announces only `capabilities: {cancel: {}}`, and its id is not in the adapter's session table. The only way to reach one is the main agent calling its `SendMessage` tool, which Dashy does not trigger. So the Subagents tab is read-only.
  - `AgentSession.stopBackground(_:)` and `stopAllBackground()` pick the right one; verified with `dashy-cli session "…" --stop-background`.

## Requests the agent makes

- **`session/request_permission`:**
  - Option kinds: allow_once, allow_always, reject_once, reject_always.
  - Reply with `{outcome:{outcome:"selected", optionId}}` or `{outcome:{outcome:"cancelled"}}`.
  - Plan approval is a permission with kind `switch_mode` or the `ExitPlanMode` tool.
- **`elicitation/create`, mode form (AskUserQuestion):**
  - Fields: `question_<n>` (a string with `oneOf` for single choice, or an array with `items.anyOf` for multiple), plus `question_<n>_custom` for free text.
  - Option preview text is in `_meta["_claude/askUserQuestionOption"].preview`.
  - Reply `{action:"accept", content}`, `decline` (skip) or `cancel`.
- **Cancelling:** on cancel or turn end, every pending request must be answered. `AgentSession.cancelPending` does this.

## References

- **ACP schema:** `npm pack @agentclientprotocol/sdk`, then `dist/v1/schema/types.gen.d.ts`.
- **Adapter source:** `npm pack @agentclientprotocol/claude-agent-acp`, then `dist/acp-agent.js` (also `elicitation.js`, `tool-calls/`). Unpack into an empty /tmp dir and don't execute it.
