# Session logs, persistence and VCS

## Claude Code session logs (previews)

Agents that aren't running show a preview rebuilt from the log file:
- **Path:** `~/.claude/projects/<cwd with every non-alphanumeric character replaced by "-">/<sessionId>.jsonl`. `CLAUDE_CONFIG_DIR` is honoured. If the encoded folder misses, the file is found by name.
- **Line types:**
  - `type` user/assistant with `message.content` blocks: text, thinking, tool_use, tool_result.
  - `ai-title` and `summary` lines give the title.
  - Lines with `isSidechain` (subagents) or `isMeta` set are skipped.
- **Code:** `SessionLog.preview` (`Agent/SessionLog.swift`) turns the tail of the file into `SessionUpdate`s. `AgentSession.applyPreview` shows them; `isPreview` is set.
- **No auto-start:** selecting an agent never starts it. `AgentStore.send` or Resume starts it, and `session/load` then replaces the preview.
- **Speed:** a 5 MB log takes about 1.6s on a debug build; it runs off the main thread.

## Persistence

- **State:** `~/Library/Application Support/dashy/state.json` holds agents (`AgentRecord`), archived agents, comments, review marks, per-project defaults, recent projects, schedules (with their event history; optional so older files still load) and `AppSettings` (adapter/claude paths, workspaces root, defaults, notifications, fonts, keep-awake). Saves are debounced. A corrupt file is copied to `state.json.corrupt-<ts>` and never overwritten.
- **Not stored:** transcripts stay in `~/.claude`; Dashy never stores them.

## VCS (`Sources/DashyCore/VCS/`)

- **Detection:** `VCSDetector.detect(path)` prefers jj; repos are colocated.
- **jj base:**
  - The base is `trunk()`. When `trunk()` is root (no remote), a local `main`/`master`/`trunk` bookmark is used instead.
  - The default History revset is `<base>..@`.
  - Interdiff emits a fake `JJ-COMMIT-DESCRIPTION` file, which is filtered out.
- **git:**
  - The snapshot is `git stash create` (or HEAD), plus one line per untracked file signature (`path\tsize\tmtime`). These feed the "last turn" diffs.
  - A range diff starting at a root commit diffs from the empty tree.
  - The output-format flags are pinned (see toolchain.md).
- **Isolation:** new jj workspaces and git worktrees go to `<Settings workspacesRoot>/<parent folder>/<repo>-<slug>`, or next to the repo when that's unset. jj workspaces branch off `@-` (jj's default). Archive can forget the workspace or remove the worktree.
- **Shell:** `Shell.run` is fully async (readability handlers plus a termination handler). Don't reintroduce blocking waits on the cooperative pool; that deadlocked under concurrency before (`shellRunDoesNotStarveUnderConcurrency` test).
- **Review comments:**
  - Paths are relative to the repo root.
  - In jj, anchors use the change id, so they survive amend and rebase.
  - The state is never auto-resolved; changed lines are only a hint.
  - `ReviewPrompt.build` writes the prompt.
