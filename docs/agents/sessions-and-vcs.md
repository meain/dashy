# Session logs, persistence and VCS

## Claude Code session logs (previews)

Agents that aren't running show a preview rebuilt from the log file:
- **Path:** `~/.claude/projects/<cwd with every non-alphanumeric character replaced by "-">/<sessionId>.jsonl`. `CLAUDE_CONFIG_DIR` is honoured. If the encoded folder misses, the file is found by name.
- **Line types:**
  - `type` user/assistant with `message.content` blocks: text, thinking, tool_use, tool_result.
  - `ai-title` and `summary` lines give the title.
  - Lines with `isSidechain` (subagents) or `isMeta` set are skipped.
- **Code:** `SessionLog.preview` (`Agent/SessionLog.swift`) turns the last 1500 lines of the file into `SessionUpdate`s. `AgentSession.applyPreview` shows them; `isPreview` is set.
- **Tail read:** `SessionLog.tailLines(of:maxLines:)` reads backwards from the end in 256 KB chunks until it has enough whole lines (the line the first read cuts into is dropped; base64 image lines can be megabytes), so a 38 MB log isn't read whole for a 1500-line preview. `SessionLog.lastReplyText(sessionId:cwd:)` uses it for a one-line snippet (the newest agent text in the last 200, then 2000 lines). `Int.max` lines reads the whole file.
- **When:** at launch for every not-started agent (`AgentStore.loadPreviews`); unarchiving loads only that agent's.
- **No auto-start:** selecting an agent never starts it. `AgentStore.send` or Resume starts it, and `session/load` then replaces the preview.
- **Speed:** it runs off the main thread. Edit diffs aren't computed while the preview is applied: `ToolCallState.fileDiffs` and `diffStats` are worked out on first read and cached until the content changes.

## Persistence

- **State:** `~/Library/Application Support/dashy/state.json` holds agents (`AgentRecord`), archived agents, comments, review marks, recent projects, bookmarks, schedules (with their event history; optional so older files still load) and `AppSettings` (adapter/claude paths, workspaces root, defaults, notifications, fonts, keep-awake). Saves are debounced (0.5 s after the last change, but never more than 3 s after the first one held back) and written compact, with sorted keys, off the main actor. Cost and turn costs of a running agent live on `AgentSession` (`usage`, `turnCosts`) and are folded into the record when it is saved or archived (`persistedRecord`), so a `usage_update` doesn't re-render every view that reads the record. Turn snapshots are pruned to the first turn plus the last 20 (`AgentRecord.pruneTurnSnapshots`), and to the first turn alone on archive; only the first is read later.
- **Loading is tolerant** (`PersistedState.init(from:)`, `Persistence.load`): lists (agents, comments, marks, schedules, …) are decoded element by element and a bad element is skipped; unreadable settings fall back to the defaults. Anything skipped sets `Persistence.loadProblem`, which `AgentStore.restore` shows through `lastError` (the alert in `RootView`), and the file as it was is copied to `state.json.corrupt-<ts>` first. A clean load copies the file to `state.json.bak`; when `state.json` can't be read at all, that backup is loaded instead (or an empty state when there is none) and the message says so. A file whose `version` is above `PersistedState.currentVersion` is loaded as far as this build understands it and never written: `Persistence.saveBlocked` makes `save` a no-op for the session (also when an unreadable file couldn't be copied aside). Bump `currentVersion` only for a change older builds would damage by rewriting the file.
- **Not stored:** transcripts stay in `~/.claude`; Dashy never stores them.

## Summarize from here

ACP has no request to summarize or compact, and none that starts from a message (the adapter only accepts `/compact` as a prompt, for the whole chat). So the summary is an ordinary turn in the same session.

- **Flow** (`AgentSession.summarize(from:)`, `ConversationSummary`):
  - The anchor is an agent message with a `messageId`, with later messages after it.
  - The agent is asked for a summary in the same session.
  - The anchor is then cut with `rewind(at:)`, so files are untouched and the card keeps its identity. The request and the reply are cut with everything else.
  - A `.summary` entry (display only) is added and the text is saved as `AgentRecord.pendingSummary`.
- **Sent later:** `takePromptBlocks` puts the pending summary in front of the next prompt as a text block of its own, once. The chat shows only what you typed. If the prompt fails, the summary goes back to pending.
- **User messages:** Dashy appends the user's messages from the cut part word for word (each capped at 1500 characters), so the agent can't paraphrase your intent away.
- **Naming the range:** the agent can't be given a message id. The request quotes the start of the anchor, the start of the first user message after it, and how many user messages the range holds. Agent replies are often alike ("ok", "Done."), so quoting the anchor alone made the agent pick the wrong one in testing.
- **After a restart or resume:** the log holds the summary and your text in one user message. `splitSummaryMessages` turns it back into a summary entry and your message, keyed on the opening and closing lines. The cut messages themselves are not shown again.
- **Not handled:** the turn counter drops after a rewind, so a later turn reuses a cut turn's number. Per-turn snapshots and a review comment's sent turn are keyed by it. `make e2e` doesn't cover that.

## Compaction and undo

Claude Code compacts inside the session: it appends a `compact_boundary` record to the log and hides the older messages from the model, but they stay in the file. Dashy keeps a `CompactionMark` for each compaction (`AgentRecord.compactions`, last 20) so it can be undone.

- **Marks:** `AgentSession.handleCompaction` creates one on the adapter's `in_progress` frame (session id, last agent message id, tokens before, trigger) and fills in the summary and token counts from the `completed` frames. The adapter sends `completed` twice, one with the summary and one with the counts (`_meta.jetbrains.air.contextCompaction`), so both merge into the same mark. A failed or cancelled compaction removes its mark.
- **Trigger:** `idle` (Dashy compacted before the cache expired), `manual` (the latest message was `/compact`, a button, or `dashy-cli compact`) or `auto` (Claude Code's own, when the context is full).
- **`compact(trigger:)`:** sends `/compact` as a silent prompt (`send(..., silent: true)`): no chat message, no turn number, no turn-end entry or notification, and the agent keeps its place in Overview. `compactAndWait` and `AgentStore.compact` wait for the result.
- **Undo:** `undoCompaction(id)` forks the session at the mark's message id (`session/fork`, the same call `rewind` uses), moves the agent to the fork and cuts the transcript at the compaction row. After a restart the transcript holds only what came after the compaction, so it is rebuilt from the fork's log instead. Earlier compactions of the same session move to the fork with it. Messages sent after the compaction are cut too (`messagesAfterCompaction` counts them).
- **Redo:** `redoCompaction(id)` loads the compacted session again (`session/load`) and is offered only until the next message and only for the latest compaction.
- **After a restart or reload:** the adapter replays only the messages after the boundary, and the summary comes back as a user message that starts "This session is being continued from a previous conversation". `splitSummaryMessages` turns it into a compaction row and joins it to the newest mark.
- **The cost of undo:** the first message after it reads the whole history uncached, unless it lands within the cache lifetime of the compacted session's last request.
- **Checked live:** `dashy-cli compactcheck` (part of `make e2e`, haiku, a few cents) plants facts in three replies, drives the idle trigger with a clock moved forward (nothing at 10 minutes, nothing after a missed window, a compaction at 54 minutes, no second try), then checks the mark, undoes, redoes, and checks the compacted agent recalls at least two of the three facts (a summary is lossy) and the restored one has the original replies.

## Idle compaction

The prompt cache of an agent on the 1-hour lifetime expires an hour after its last request. An agent with a big context that sits idle past that pays for the whole history again at its next message. Dashy compacts it just before, so the next message reads a summary. Claude Code does this itself in its terminal, but not under the adapter, so Dashy runs it (`IdleCompaction.swift`, `Store/IdleCompactor.swift`).

- **Timing:** at 0.9 of the lifetime after the last request, which is 54 minutes. `AgentStore.startIdleCompaction` ticks every 30 seconds (started with the scheduler in `DashyApp`); `idleCompactionTick` asks each agent for its `IdleCompaction.verdict`.
- **The clock:** `AgentSession.lastRequestAt` (in memory: set when a prompt is sent, a reply streams in and a prompt ends) and `cacheTTL` (3600 or 300). `AgentStore.refreshCacheClock` reads the lifetime and the time of the last response from the end of the session log (`SessionLog.cacheClock`: the newest assistant line that wrote to the cache says which lifetime it asked for) after each turn, after a silent compaction and when an agent starts. A later time wins over the one we have.
- **Skip rules** (`IdleCompaction.Skip`): off in Settings, the agent opted out (`AgentRecord.noIdleCompaction`), no running session or something going on (a turn, a request waiting, a rewind), a lifetime other than 1 hour, context below the threshold (default 100K, `AppSettings.idleCompactionMinTokens`, floor 20K), the tick ran more than 2 minutes late (a Mac that slept has no cache left, so compacting would read everything uncached), and one try per idle period (`idleAttemptFor`).
- **Action:** `AgentSession.compact(trigger: .idle)`, the same silent `/compact` as a manual one, with a `CompactionMark` that can be undone.
- **5-minute agents:** agents on an API key or usage credits get the short lifetime and never qualify. `AppSettings.forceOneHourCache` adds `CLAUDE_CODE_PROMPT_CACHE_TTL=1h` to every session's env (`AgentRuntime.extraEnv`, merged over the direnv env), which costs more per cache write. Checked live: the adapter passes the variable on to Claude Code (a `5m` probe turned the account's usual 1-hour writes into 5-minute ones).
- **Settings:** `idleCompaction` (default on), `idleCompactionMinTokens`, `idleCompactionCountdown`, `forceOneHourCache`.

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
- **Shell:** `Shell.run` is fully async (readability handlers plus a termination handler). Don't reintroduce blocking waits on the cooperative pool; that deadlocked under concurrency before (`shellRunDoesNotStarveUnderConcurrency` test). It terminates the child after `timeout` (default 120 s; throws a `ShellError` with status 124, even with `allowFailure`) or when the calling task is cancelled (throws `CancellationError`).
- **Review reloads:** repos load side by side. jj snapshots the working copy only on the reload's first command (`log`); the working copy's diff, the history and commit diffs use `JJ.withoutSnapshot()` (`--ignore-working-copy`). git resolves `base()` once per reload and passes it to `log(revset:base:)` and `history(limit:base:)`; `base()` asks `for-each-ref` which default-branch refs exist and runs `merge-base` only for those. `RepoReview` hashes each file's fingerprint once when a diff is stored (`DiffFingerprints`), `ReviewState` keeps the tree, flat file list and scope entries until a repo's commits, diffs or generated set (its `version`), the scope or the filter change, and `AgentStore.fileMark` looks marks up through a `FileMarkIndex` rebuilt after `fileMarks` changes. Commit rows read the turn from `RepoReview.turns`, worked out when commits load. A reload drops syntax colours and expanded lines of diffs that are gone (`pruneCaches`); opening a review drops the cached `ReviewState`s of archived and deleted agents. Find in the diff waits 150 ms after typing and searches off the main thread (`findApplied` is the query the hits are for). Files with more than 1,500 changed lines (`ReviewFolding.largeDiffLines`) start folded behind a "Large diff — Show" row, like generated files. `LineDiff` keeps only the diagonals each step needs and treats texts more than 2,000 edits apart as replaced whole.
- **Files tree listing** (`FolderFiles.listing`): by default what the repository lists (`VCS.listFiles`: jj `file list -r @`; git `ls-files --cached --others --exclude-standard` minus `--deleted`), so ignored build output and dependencies stay out. The Ignored chip beside Name / Content (`filesIncludeIgnored`, remembered) switches to the folder walk (`FolderFiles.list`, every file on disk minus `.git`, `.jj`, `node_modules`, capped at 20,000 with a notice under the tree when it is cut). Folders without a repository always walk. The listing is kept per folder and mode until the next reload (turn end, the reload button); creating or trashing a file lists again. The editor's line numbers come from a `LineStarts` table rebuilt after an edit, not a count of newlines from the top.
- **Review comments:**
  - Paths are relative to the repo root.
  - In jj, anchors use the change id, so they survive amend and rebase.
  - The state is never auto-resolved; changed lines are only a hint.
  - `ReviewPrompt.build` writes the prompt.
  - Discard (`ReviewState.discardDrafts`, behind a confirm in the review bar) calls `ReviewComment.discardPending` per draft: a never-sent comment is deleted, a sent thread with an unsent reply drops only the reply and goes back to `.sent`.
- **Working-copy marks and comments** (`ReviewKeys`, `AgentStore.adoptWorkingCopyMarks`): jj's working copy is keyed by its change id, so ticks and comments stay with the change after `jj describe && jj new`. git's has no identity (`FileMark.workingCopy`, anchors with no change); when a commit's files are read, a working-copy mark whose fingerprint matches moves to that commit.
- **Diff file status** (`FileDiff`): `badge` (A/D/R), `renamedFrom`, `oldMode`/`newMode` → `modeChange`, and `emptyNote` (the line shown for a pure rename, mode-only change or empty file; nil for binary files and diffs with lines). Review draws them in the file header and rail row; scene `review-status`.
- **Errors in Review:** `ReviewError(error)` keeps `ShellError.summary` (the last `error:`/`fatal:` line, else the last non-hint stderr line) as the text and the full description as the tooltip. The banner and the rail's repo error have Retry (a forced reload) and dismiss.
- **Files tab edits** (`ReviewState`): switching files puts unsaved edits aside in `stashedEdits` (an orange dot in the tree) and restores them when the file is opened again. At turn end the tree and open file are read again: a clean file takes the disk version, a dirty one keeps the edits and sets `diskChanged`. `saveEdit` checks the disk through `FileEdits.save(base:)` and on a mismatch writes nothing; the header shows "Changed on disk since you started editing" with Reload from disk and Overwrite (`saveEdit(force: true)`).
