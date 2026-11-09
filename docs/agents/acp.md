# ACP and the claude-agent-acp adapter

Verified against `@agentclientprotocol/claude-agent-acp` 0.94.0. Code: `Sources/DashyCore/ACP/`, `Agent/AgentRuntime.swift`, `Agent/AgentSession.swift`.

## Install and discovery

- **Install:** `make adapter` installs it to `~/Library/Application Support/dashy/adapter/node_modules/.bin/claude-agent-acp`.
- **Lookup order:** Settings path, then `DASHY_ADAPTER`, then that path, then PATH. It's a node script, so node must be on the login PATH.
- **Child env:** we set `CLAUDE_CODE_EXECUTABLE` to the user's `claude`, so the agent uses their CLI and login. We strip `ANTHROPIC_API_KEY`, `CLAUDECODE` and `CLAUDE_CODE_ENTRYPOINT`.
- **Project env:** each session gets the project's direnv env as `_meta.claudeCode.options.env` on `session/new`, `load` and `fork` (`ProjectEnv`, `AgentRuntime.sessionTools`). The adapter merges it over its own env for that session only, so one adapter serves projects with different shells. Checked live: Claude Code's Bash tool keeps that PATH (nix paths first) and the extra variables. See "Project environment" in architecture.md.
- **Logs:** adapter stderr goes to `~/Library/Logs/dashy/adapter.log`, shared by all agents.

## Transport

- **Framing:** NDJSON JSON-RPC 2.0 over stdio, `protocolVersion` 1. SIGPIPE is ignored.
- **Processes:** one adapter for the whole app, started at launch by `AgentStore.startHost` (or on the first need) and kept in `AgentRuntime`. Each agent is a session on it, with its own `cwd` on `session/new` and `session/load`.
- **Routing:** `AgentRuntime` maps sessionId to `AgentSession`. Updates for an id nobody owns yet wait in a buffer and are flushed when the id is registered. If exactly one agent is working, an unknown id becomes its subagent. `session/new` runs one at a time, because its id isn't known until it returns.
- **Stopping:** `session/close`. A reload of the same id waits for the close to finish.
- **Crashes:** `AgentStore.hostExited` marks every agent stopped. Working agents and agents with a pending request reload through `session/load` on a fresh adapter; the others resume on their next message. A third crash within a minute stops the automatic reloads.
- **Order:** notifications are handled in order on the `Connection` actor. Inbound requests (permissions) each run in their own task.

## Client capabilities we advertise

These are in `ACPClient.swift` as `ClientCapabilities.all`:
- `fs` read/write, `terminal`.
- `elicitation.form` (**required**: without it the adapter disables AskUserQuestion).
- `session.notices`, `session.compaction`, `session.configOptions.boolean`, `subagents`.
- `_meta.jetbrains.air = {version: 1, capabilities: ["asyncTasks"]}`: the adapter then reports background shells, workflows and monitors as tasks (below) and lets us stop them.
- `_meta.terminal_output: true`. Bash output then arrives on tool calls as `_meta.terminal_output.data` plus `_meta.terminal_exit.exit_code`. The adapter runs Bash itself and never calls `terminal/create`.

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
  - Setting one option rewrites the others in our record, so capture the desired values before applying any (`AgentSession.start`).
- **Prompt queueing:** prompts queue inside the adapter while a turn runs (`promptQueueing`). The result is `{stopReason}`.

## Updates (`params.update.sessionUpdate`)

- **Standard ACP updates:** message, thought and user chunks; `tool_call` / `tool_call_update`; `plan`; `available_commands_update`; `current_mode_update`; `config_option_update`; `session_info_update` (title); `notice`; `compaction_*`.
- **Adapter extras:**
  - `usage_update {used, size, cost{amount,currency}}`. The cost is **cumulative for the session**.
  - `subagent_update {sessionId: <child>, title, description, state:{state, stopReason}}`, sent on the parent's session. The child's own traffic then arrives on the child's sessionId. Unknown ids become children of the root agent. The adapter sends no `tool_call` for the Agent tool on the parent, so `AgentSession.announceSubagent` adds a synthetic `subagent-<sid>` tool row (toolName `Agent`) to the parent's thread, and `syncSubagentTool` keeps its status in step with the child's state. Clicking the row (`ToolCallView.linkedSubagent`) opens that subagent in the Subagents tab.

  - `async_task_spawned {asyncTaskId, name, taskType: shell|workflow|monitor|task, description, canStop, toolCallId, outputFilePath}`, then `async_task_progress` (changed fields) and `async_task_state_update {asyncTaskId, state: running|paused|completed|failed|stopped, summary}`. `outputFilePath` (on any of the three, when it first appears or changes) is where Claude Code writes the task's output, e.g. `/private/tmp/claude-501/<project>/<session>/tasks/<id>.output`; Dashy tails it for the Background tab. `AgentSession.asyncTasks` holds them; once one was seen, `backgroundTasks` uses them instead of guessing shells from the transcript (`sawAsyncTasks`).
- **Stopping background work:**
  - A task: request `_session/async_task/stop {sessionId, asyncTaskId}` → `{stopped}` (`ACPClient.stopAsyncTask`). The matching `async_task_state_update` follows.
  - A subagent: `session/cancel` with the **child's** sessionId cancels only that subagent (`AgentSession.cancel()` on the child).
- **Scheduled wakeups and crons are plain tool calls, not a protocol feature** (checked live, adapter 0.94.0, haiku, with `dashy-cli prompt … --trace`): `tool_call` (`_meta.claudeCode.toolName` = `ScheduleWakeup`, `CronCreate` or `CronDelete`, no input yet), a `tool_call_update` carrying `rawInput`, then a completed update whose only content is text (no structured due time; see the Wakeups entry in architecture.md for the strings). When one fires, the adapter sends agent output with no user message and no `session/prompt` from us, so the turn counter doesn't move. In a fresh session the tools are deferred and the model loads them with a ToolSearch call first. Per-agent reading lives in `WakeupDetector` (Wakeups.swift).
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
