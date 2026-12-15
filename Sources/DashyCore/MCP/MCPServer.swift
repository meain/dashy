import Foundation

/// A minimal MCP server (stdio, newline-delimited JSON-RPC) for the `dashy` tools. It holds no state:
/// every tool call becomes one control-socket command for the agent named by `agentId`.
public final class MCPServer: @unchecked Sendable {
    public typealias Call = @Sendable (String, JSONValue) async throws -> JSONValue

    let agentId: String
    let call: Call
    static let protocolVersion = "2025-06-18"

    public init(agentId: String, call: @escaping Call = { try await ControlClient.call($0, $1) }) {
        self.agentId = agentId
        self.call = call
    }

    // MARK: Tools

    struct Tool {
        var name: String
        var description: String
        var properties: JSONValue
        var required: [String] = []
        var readOnly = false
    }

    static let blockSchema: JSONValue = [
        "type": "object",
        "description": "One block. markdown: text. progress: label, value (0 to 1), detail. metric: label, value, detail, tone, since (ISO 8601, shown as a live age), trend ([numbers], a sparkline). stats: items [{text (the label), value, tone}], 2 to 4 numbers on one row. steps: items [{text, state (done|running|todo|failed|held), note}], a pipeline. checklist: items [{text, done, url (http or https, makes the text a link), note}], notify (a tick is sent to you). In markdown text, lines like '- [ ] task' and '- [x] done' are boxes the user can tick; widget_list shows which are still open. table: columns, rows [[..]]. compare: columns [Test, Before, After], rows (a before and after table). kv: items [{text (the key), value}]. chips: items [text]. callout: text, tone, buttons (the one thing waiting on the user). links: items [{text, url, note}]. code: text. file: path. log: lines, max (a rolling tail). buttons: buttons [{label, and exactly one of action (a message sent to you), open (a link of any scheme) or copy (text for the clipboard; add markdown: true when the text is markdown, and it also goes on the clipboard as rendered HTML so a rich-text field pastes it formatted)}, confirm, primary]. Any block may have an id so widget_patch can address it.",
        "properties": [
            "type": ["type": "string", "enum": ["markdown", "progress", "metric", "stats", "steps", "checklist", "table", "compare", "kv", "chips", "callout", "links", "code", "file", "log", "buttons"]],
            "id": ["type": "string", "description": "Optional name for patching."],
            "text": ["type": "string"], "label": ["type": "string"], "detail": ["type": "string"],
            "value": ["description": "A number from 0 to 1 for progress; text or a number for metric."],
            "tone": ["type": "string", "enum": ["ok", "warn", "error"]],
            "since": ["type": "string"], "trend": ["type": "array", "items": ["type": "number"]],
            "items": ["type": "array", "items": ["type": "object"]],
            "columns": ["type": "array", "items": ["type": "string"]],
            "rows": ["type": "array", "items": ["type": "array"]],
            "lines": ["type": "array", "items": ["type": "string"]], "max": ["type": "integer"],
            "notify": ["type": "boolean"],
            "buttons": ["type": "array", "items": ["type": "object", "properties": ["label": ["type": "string"], "action": ["type": "string"], "open": ["type": "string"], "copy": ["type": "string"], "markdown": ["type": "boolean"],
                                                                                   "confirm": ["type": "boolean"], "primary": ["type": "boolean"]]]],
            "path": ["type": "string"],
        ],
        "required": ["type"],
    ]

    static let tools: [Tool] = [
        Tool(name: "whoami", description: "This agent as Dashy sees it: id, title, project, working directory, mode, schedule, state.", properties: [:], readOnly: true),
        Tool(name: "list_agents", description: "Agents in Dashy with state, project and title. Use it to see what else is running before starting overlapping work.",
             properties: ["state": ["type": "string", "description": "Only this state: needs-you, error, working, starting, done, background, idle, planned."]], readOnly: true),
        Tool(name: "list_agent_options", description: "The models, permission modes, efforts and isolations new_agent accepts, plus the user's defaults and the providers that are on. Call it before passing `model`, `mode` or `effort` to new_agent instead of guessing a value. Each provider has its own lists; a long model list is capped, so pass `query` to filter it.",
             properties: ["provider": ["type": "string", "description": "Provider to list (claude, opencode, or a custom one); omit for the user's default."],
                          "query": ["type": "string", "description": "Only models whose id or name contains this text."]], readOnly: true),
        Tool(name: "show_agent",description: "Another agent's status, pending requests and last few messages. Read-only.",
             properties: ["agent": ["type": "string", "description": "Id, id prefix (4+ characters) or part of the title."],
                          "tail": ["type": "integer", "description": "How many recent messages (default 4, max 20)."]],
             required: ["agent"], readOnly: true),
        Tool(name: "send_agent_message", description: "Send a message to another agent, as if the user had typed it into that agent's composer. It starts the agent if it is stopped and unarchives it. If it is busy, the message goes out after its current turn. The recipient sees who it is from and can answer you with this tool. Returns once the message has gone out, not when the agent has answered; read its reply with show_agent. Use it for real hand-offs, not to poll or nag. You can't message yourself.",
             properties: ["agent": ["type": "string", "description": "Id, id prefix (4+ characters) or part of the title (list_agents shows them)."],
                          "text": ["type": "string", "description": "The message."]],
             required: ["agent", "text"]),
        Tool(name: "new_agent", description: "Start a new Dashy agent, like `dashy-cli new`. Returns its id and title (and, when queued or planned, how). Use it to hand off independent work to a fresh agent with its own context; the prompt must stand alone because the new agent sees nothing of this chat. By default it starts at once in `project` (default: your own working directory) with the user's default model, mode and effort. `plan` creates it without starting; `after_free` starts it once no other agent in that repo is busy; `at` plans it and starts it at a time. Only one of plan, after_free and at. Returns once the first prompt has gone out, not when the agent is done, unless `wait` is true, which blocks until it is done, needs the user, or `timeout` passes, and returns its last reply (a long wait can hit your client's tool timeout; otherwise read it later with show_agent, or have it message you back with send_agent_message, giving it your id from whoami). `tag` sets its card tag at creation. `resume` continues an existing Claude Code session as a new agent. Don't start agents the user didn't ask for or that duplicate running work (check list_agents).",
             properties: ["prompt": ["type": "string", "description": "The first message for the new agent. Required unless resume is given."],
                          "resume": ["type": "string", "description": "A Claude Code session id to continue as a new agent in project (can't go with plan, after_free or at). A session another agent already has is refused."],
                          "wait": ["type": "boolean", "description": "Block until the agent is done, needs the user or the timeout passes, and return its last reply. Can't go with plan, after_free or at."],
                          "timeout": ["type": "number", "description": "Seconds to wait (default 600; 0 waits without limit). Only with wait."],
                          "project": ["type": "string", "description": "Directory to work in. Default: your own working directory."],
                          "isolation": ["type": "string", "enum": ["same", "jj", "git"], "description": "same (default) uses the directory; jj or git makes a separate workspace or worktree. Use jj or git only when the user asked for isolation."],
                          "provider": ["type": "string", "description": "Which agent runs it (claude, opencode, or a custom one set up in Settings › Providers); omit for the user's default provider."],
                          "model": ["type": "string", "description": "Model; omit for the default. list_agent_options shows the valid values."],
                          "mode": ["type": "string", "description": "Permission mode; omit for the default. list_agent_options shows the valid values."],
                          "effort": ["type": "string", "description": "Reasoning effort; omit for the default. list_agent_options shows the valid values."],
                          "title": ["type": "string", "description": "Card title; omit to derive it from the prompt."],
                          "tag": ["type": "string", "description": "Card tag set from the start, like set_tag; it shows while the agent is planned or queued too."],
                          "plan": ["type": "boolean", "description": "Create it planned, without starting."],
                          "after_free": ["type": "boolean", "description": "Start once no other agent in its repo is busy."],
                          "at": ["type": "string", "description": "Start at WHEN: +90m, +20h, \"in 3 days\", \"tomorrow 09:30\", monday, 18:30, \"2026-12-17 09:00\" (a day alone means 09:00)."],
                          "budget": ["type": "number", "description": "Spend cap in USD; the run stops softly when reached."],
                          "budget_minutes": ["type": "integer", "description": "Cap on minutes of work."],
                          "attach": ["type": "array", "items": ["type": "string"], "description": "File paths added to the message."]],
             required: []),
        Tool(name: "set_status", description: "Set the one live status line on your card, for example \"Running tests 3/12\". It shows while you work and clears when the turn ends unless keep is true. Empty text clears it.",
             properties: ["text": ["type": "string", "description": "Up to 120 characters."],
                          "progress": ["type": "number", "description": "Optional 0 to 1."],
                          "keep": ["type": "boolean", "description": "Keep showing after the turn ends."]], required: ["text"]),
        Tool(name: "set_tag", description: "Label your card with a short tag (empty text removes it).",
             properties: ["tag": ["type": "string"]], required: ["tag"]),
        Tool(name: "snooze", description: "Hide an agent from the Agents grid into the Later section until a time or event; it comes back on its own. Defaults to yourself. Only for work that has to wait: snoozing yourself while the user expects an answer hides your card.",
             properties: ["until": ["type": "string", "description": "message (its next message or request), done (the end of its turn), 30m, 1h, 3h (any <n>m or <n>h, up to 14 days), tomorrow or monday (9:00 on the user's clock), or an ISO 8601 time in the future."],
                          "agent": ["type": "string", "description": "Id, id prefix (4+ characters) or part of the title; omit for yourself."]], required: ["until"]),
        Tool(name: "unsnooze", description: "Bring a snoozed agent back to the Agents grid now. Defaults to yourself.",
             properties: ["agent": ["type": "string", "description": "Id, id prefix (4+ characters) or part of the title; omit for yourself."]]),
        Tool(name: "notify", description: "Post a desktop notification. Clicking it opens you. Only for something a person should look at now.",
             properties: ["body": ["type": "string"], "title": ["type": "string", "description": "Defaults to your title."],
                          "level": ["type": "string", "enum": ["info", "warn", "error"]]], required: ["body"]),
        Tool(name: "open", description: "Switch your own tab to thread, widgets or files (never moves the window), or select yourself in Dashy (agent) or open your Review (review), which do move it. Use agent and review sparingly.",
             properties: ["target": ["type": "string", "enum": ["agent", "thread", "widgets", "files", "review"]]]),
        Tool(name: "widget_set", description: "Create or replace a widget in your Widgets tab. Use it for structured results the user will look at or come back to. The pane is narrow (about 300pt): aim for 4 blocks or fewer, tables of 3 columns with cells under 16 characters, and give the widget a short summary (shown in its header when collapsed). Recipes: a pipeline is stats + steps; an alert or review is a callout + steps or checklist; a fix-and-retest is a compare table + a metric; a rollout is a progress + steps. A callout is for something that needs the user and also shows on your Overview card, so don't use one otherwise. Buttons can send you a message, open a link or copy text; a checklist with notify tells you when the user ticks a row. Use show_file for anything long. Up to 12 widgets and 30 blocks each. Setting an id again replaces the widget but keeps its place, open state and pin; to change a part, prefer widget_patch. The reply lists warnings when something will read badly.",
             properties: ["id": ["type": "string", "description": "Stable id; setting the same id again replaces the widget."],
                          "title": ["type": "string"],
                          "summary": ["description": "One line (60 characters) for the card header and, when pinned, the Overview card: text, or {text, tone}. Defaults to the first callout, progress or metric."],
                          "pin": ["type": "boolean", "description": "Keep it first and open."],
                          "ttl_minutes": ["type": "integer", "description": "Hide and drop the widget after this long."],
                          "blocks": ["type": "array", "items": blockSchema]], required: ["id", "blocks"]),
        Tool(name: "widget_show", description: "Show a widget inline in the chat, at this point in the conversation, when markdown isn't enough: a table with states, a metric row, steps, a callout, buttons. It is shown once and never updated or stored (no id, nothing in the Widgets tab); use widget_set for state you will change or the user will come back to. Same blocks as widget_set; keep it to about 4 blocks and don't repeat its content in your reply. Checklists are read-only here. Buttons work. The reply lists warnings when something will read badly.",
             properties: ["title": ["type": "string"], "blocks": ["type": "array", "items": blockSchema]], required: ["blocks"]),
        Tool(name: "widget_patch", description: "Change part of a widget without resending it. Each edit addresses a block by id (set on the block) or index and does one thing: block replaces it (an index equal to the block count appends); block + insert puts a block before it; remove deletes it; add_rows appends rows to a table or compare; update_row {match, row} replaces the row whose first cell is match (or adds it); add_lines appends lines to a log. Also retitle, set summary (empty text clears), pin or ttl_minutes (0 clears). Edits apply in order, and if one fails nothing changes.",
             properties: ["id": ["type": "string"], "title": ["type": "string"],
                          "summary": ["description": "Text, or {text, tone}. Empty text clears it."],
                          "pin": ["type": "boolean"], "ttl_minutes": ["type": "integer"],
                          "blocks": ["type": "array", "items": ["type": "object", "properties": [
                              "index": ["type": "integer"], "id": ["type": "string", "description": "The block's id."], "block": blockSchema,
                              "insert": ["type": "boolean"], "remove": ["type": "boolean"],
                              "add_rows": ["type": "array", "items": ["type": "array"]], "add_lines": ["type": "array", "items": ["type": "string"]],
                              "update_row": ["type": "object", "properties": ["match": ["type": "string"], "row": ["type": "array"]]]]]]],
             required: ["id"]),
        Tool(name: "widget_remove", description: "Remove one of your widgets by id, for example when the work it tracks is done.", properties: ["id": ["type": "string"]], required: ["id"]),
        Tool(name: "widget_list", description: "List the widgets you have up: id, title, summary, block types and block ids, whether pinned, and for each checklist how many rows are done and which are still open (the user may have ticked some). Expired widgets are not listed.", properties: [:], readOnly: true),
        Tool(name: "note_list", description: "List the user's scratch notes in Dashy's notes drawer (newest edit first): id, title, language (the file extension, md for markdown), preview. Optionally only those containing a text, and/or only those of one file type.",
             properties: ["query": ["type": "string", "description": "Only notes containing this text (case-insensitive)."],
                          "language": ["type": "string", "description": "Only notes of this file type, as a file extension without the dot, for example html or md."]], readOnly: true),
        Tool(name: "note_read", description: "Read one note in full.",
             properties: ["id": ["type": "string", "description": "Note id, or a unique prefix of 3+ characters."]], required: ["id"], readOnly: true),
        Tool(name: "note_create", description: "Add a note to the user's notes drawer and open it as a tab. Use it to jot something down for the user when asked. The note is a plain file whose type is its extension: leave `language` out for markdown (the default, and the right choice for most notes: lists, plans, findings). Set `language` when the content is really another type, so it gets the right colours and name: `html` for a page or report the user will read rendered (the drawer has a Preview button for markdown and html only, and a note titled by its <title> or first <h1>), or `json`, `yaml`, `py`, `go`, `sh`, `sql` and so on for code and data. Any extension works. The first line is the title for markdown and other text; write the content in that type, with no wrapping code fence.",
             properties: ["text": ["type": "string", "description": "The note's content in the chosen type, up to 100000 characters."],
                          "language": ["type": "string", "description": "File extension without the dot, letters and digits only (max 12): md (default), html, json, yaml, py, txt, … Omit it for markdown."]], required: ["text"]),
        Tool(name: "note_edit", description: "Change a note. Pass `text` to replace all of it, `find` and `replace` to swap one unique piece, or `append` to add to the end. Pass `language` (a file extension, as in note_create) only to change the note's file type, which renames its file; the text is left as it is, so change `text` in the same call if the content has to change too. Leave `language` out to keep the type. note_list and note_read show a note's current `language`. Read the note first: the user may have edited it.",
             properties: ["id": ["type": "string"], "text": ["type": "string"], "find": ["type": "string"], "replace": ["type": "string"], "append": ["type": "string"],
                          "language": ["type": "string", "description": "New file extension without the dot, for example html. Omit it to keep the note's type."]],
             required: ["id"]),
        Tool(name: "note_delete", description: "Delete a note (the file moves to the notes .trash folder). Only when the user asked for it.",
             properties: ["id": ["type": "string"]], required: ["id"]),
        Tool(name: "board_post", description: "Post an entry to the user's message board, for something they should read when they have time and that doesn't need them now (a briefing, a pick, a report, a finding, a question with options). It is the right place for the result of background or scheduled work: the entry stays on the board after you are archived or gone, and is unread until they open it. Make the post stand on its own, because they may never open this chat: `summary` is one sentence (140 characters), the only thing the list shows; `body` is the markdown they read (lead with the point, short, up to 20000 characters; write anything longer to a note and link it). `kind`: fyi (default, expires after 14 days), result, decision (give up to 3 `buttons`; each one sends its `text` back to you as a reply) or alert (also sends a desktop notification, use it rarely). `key` makes a repeat post replace the earlier one from the same source (for example \"daily-report\"), so a recurring report doesn't pile up; leave it out when each post should stay. Posting doesn't archive you: call archive_when_done afterwards if you have nothing more to do. If the user replies, you are woken with a message naming the entry id; answer with board_reply. Up to 12 posts per source per day. The reply lists warnings when something will read badly.",
             properties: ["title": ["type": "string", "description": "Up to 120 characters."],
                          "summary": ["type": "string", "description": "One sentence, up to 140 characters."],
                          "body": ["type": "string", "description": "Markdown."],
                          "kind": ["type": "string", "enum": ["fyi", "result", "decision", "alert"]],
                          "key": ["type": "string", "description": "A repeat post with the same key from the same source replaces the older one."],
                          "links": ["type": "array", "items": ["type": "string"], "description": "Up to 10 URLs (PRs, tickets, pages)."],
                          "buttons": ["type": "array", "items": ["type": "object", "properties": ["label": ["type": "string"], "text": ["type": "string", "description": "Sent to you as a reply when pressed."]]],
                                      "description": "Up to 3, for a decision."],
                          "ttl_days": ["type": "number", "description": "Drop the entry after this many days (fyi defaults to 14; others stay until the user is done with them)."]],
             required: ["title", "body"]),
        Tool(name: "board_update", description: "Edit an entry your source posted, in place: it keeps its id, thread and place in the list, and becomes unread (and not done) again. Pass only what changed. Use it to refresh a live status (\"PR merged\", new numbers) or fix a mistake; use board_reply for a short note in the thread, and board_post with a `key` only when a fresh entry should replace the old one (that drops the thread and the id).",
             properties: ["id": ["type": "string", "description": "The entry id, for example 3f2a9c1e."],
                          "title": ["type": "string", "description": "Up to 120 characters."],
                          "summary": ["type": "string", "description": "One sentence, up to 140 characters."],
                          "body": ["type": "string", "description": "Markdown; replaces the whole body."],
                          "kind": ["type": "string", "enum": ["fyi", "result", "decision", "alert"]],
                          "links": ["type": "array", "items": ["type": "string"], "description": "Replaces the links."],
                          "buttons": ["type": "array", "items": ["type": "object", "properties": ["label": ["type": "string"], "text": ["type": "string"]]],
                                      "description": "Replaces the buttons (up to 3)."],
                          "ttl_days": ["type": "number", "description": "Restart the expiry from now; 0 means never expire."]],
             required: ["id"]),
        Tool(name: "board_reply", description: "Add a reply to a board entry's thread: answer the user's reply (the message that woke you names the entry id), or add an update to your own earlier post (\"PR is merged now\"). It marks the entry unread again. Keep it short.",
             properties: ["id": ["type": "string", "description": "The entry id, for example 3f2a9c1e."], "text": ["type": "string", "description": "Markdown, up to 20000 characters."]],
             required: ["id", "text"]),
        Tool(name: "board_list", description: "Board entries: id, title, summary, kind, key, status (unread, read, done), reply count. By default only those from your own source (you, or any run of your schedule), newest first, so a scheduled run can see what it posted before and not repeat itself. Pass all to see every source.",
             properties: ["all": ["type": "boolean", "description": "Every source, not only yours."],
                          "status": ["type": "string", "enum": ["unread", "read", "done"]],
                          "limit": ["type": "integer", "description": "Default 20, max 50."]], readOnly: true),
        Tool(name: "board_read", description: "One board entry in full: body, links and the thread.",
             properties: ["id": ["type": "string"]], required: ["id"], readOnly: true),
        Tool(name: "board_retract", description: "Withdraw an entry your source posted (a wrong or stale one).",
             properties: ["id": ["type": "string"]], required: ["id"]),
        Tool(name: "archive_when_done", description: "Archive yourself when this turn ends. Use it when your work is finished and nothing is waiting on you, typically after board_post for background or scheduled work, so you don't pile up in the user's agent list. Don't use it when the user is likely to continue this chat or something is still pending. It doesn't stop the current turn; finish your answer normally. If the user sends you a message first, it is cancelled. An archived agent wakes again when the user replies to its board entry.",
             properties: [:]),
        Tool(name: "list_comments", description: "Review comments the user left on your changes in Dashy's diff review and sent to you that are still open, with their ids, anchors and threads.",
             properties: ["all": ["type": "boolean", "description": "Include resolved comments."]], readOnly: true),
        Tool(name: "reply_to_comment", description: "Answer a review comment. The text is attached to that comment's thread in the reviewer's diff. Use the id given in the review prompt (the one in brackets) or from list_comments. One short note: what you changed, or why you didn't.",
             properties: ["id": ["type": "string", "description": "The comment id, for example 3f2a9c1e."],
                          "text": ["type": "string", "description": "Your answer, up to 4000 characters."]], required: ["id", "text"]),
        Tool(name: "comment_on_code", description: "Leave a note on a line or lines of a changed file; it shows in the reviewer's diff as a thread from you. Use it to flag something the reviewer should look at: a risky choice, a shortcut, a question. Use sparingly, only where it helps the review.",
             properties: ["path": ["type": "string", "description": "File path, relative to the repo root or absolute."],
                          "line": ["type": "integer", "description": "First line (1-based, in the current file)."],
                          "end_line": ["type": "integer", "description": "Last line, if the note covers several."],
                          "text": ["type": "string", "description": "The note, up to 2000 characters."],
                          "repo": ["type": "string", "description": "Repo root, when the file isn't in your working directory."]],
             required: ["path", "line", "text"]),
        Tool(name: "review_commit", description: "Open your Review in Dashy on one commit, so the user looks at it next. Use it when you want them to review a particular commit of your work, for example the one that matters most or the one you just finished. It moves the user's window to the Review, so use it sparingly.",
             properties: ["commit": ["type": "string", "description": "Change id (jj), commit id or a unique prefix of 4+ characters. \"@\" is the working copy."],
                          "repo": ["type": "string", "description": "Repo root, when the commit isn't in your working directory."]],
             required: ["commit"]),
        Tool(name: "open_file", description: "Open a file of your repo in the Review's Files tab, optionally scrolled to a line or lines (which get marked), so the user reads it next. HTML files render there (scripts off, so static HTML and inline SVG only; relative images and styles load from the repo), markdown renders, images show. Use it to point the user at code or at a page you wrote into the repo (for example under .martifacts). It moves the user's window to the Review, so use it only when the user has to look now.",
             properties: ["path": ["type": "string", "description": "File path, relative to the repo root or absolute."],
                          "line": ["type": "integer", "description": "First line to scroll to (1-based)."],
                          "end_line": ["type": "integer", "description": "Last line, if a range."],
                          "repo": ["type": "string", "description": "Repo root, when the file isn't in your working directory."]],
             required: ["path"]),
        Tool(name: "show_comment", description: "Take the user to one of your review comments (see comment_on_code, list_comments): opens the Review's Files tab on that file and scrolls to its lines. It moves the user's window, so use it only when they have to look now.",
             properties: ["id": ["type": "string", "description": "The comment id, for example 3f2a9c1e."]], required: ["id"]),
        Tool(name: "show_file", description: "Show a local file in your Widgets tab: markdown or text rendered inline, images shown, HTML with a button to open it in the browser. For reports you wrote.",
             properties: ["path": ["type": "string", "description": "Absolute path, or relative to your working directory."],
                          "title": ["type": "string"], "focus": ["type": "boolean", "description": "Switch to the Widgets tab (default true)."]],
             required: ["path"]),
    ]

    static func listJSON() -> JSONValue {
        .array(tools.map { t in
            var schema: JSONValue = ["type": "object", "properties": t.properties]
            if !t.required.isEmpty { schema = schema.setting("required", .array(t.required.map { .string($0) })) }
            return ["name": .string(t.name), "description": .string(t.description), "inputSchema": schema,
                    "annotations": ["readOnlyHint": .bool(t.readOnly)]]
        })
    }

    /// The control command and arguments for a tool call. The agent id is always ours, except for the
    /// tools that look at other agents.
    func command(_ name: String, _ a: JSONValue) throws -> (String, JSONValue) {
        let me: JSONValue = ["agent": .string(agentId)]
        func with(_ pairs: [(String, JSONValue?)]) -> JSONValue {
            var o = me
            for (k, v) in pairs { if let v, !v.isNull { o = o.setting(k, v) } }
            return o
        }
        switch name {
        case "whoami": return ("whoami", me)
        case "list_agents": return ("agents", with([("state", a["state"])]))
        case "list_agent_options": return ("agent.options", with([("provider", a["provider"]), ("query", a["query"])]))
        case "show_agent":
            guard let ref = a["agent"]?.stringValue else { throw ControlError("Missing agent") }
            return ("show", ["agent": .string(ref), "tail": .int(min(20, max(1, a["tail"]?.intValue ?? 4)))])
        case "send_agent_message":
            guard let ref = a["agent"]?.stringValue, !ref.isEmpty else { throw ControlError("Missing agent") }
            guard let text = a["text"]?.stringValue, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ControlError("Missing text") }
            if agentId.lowercased().hasPrefix(ref.lowercased()), ref.count >= 4 || ref.lowercased() == agentId.lowercased() {
                throw ControlError("You can't message yourself")
            }
            let header = "[Message from another Dashy agent, id \(agentId.prefix(8)). Answer with send_agent_message to \(agentId.prefix(8)) if a reply is needed.]"
            return ("send", ["agent": .string(ref), "text": .string("\(header)\n\n\(text)"), "afterFree": .bool(false)])
        case "new_agent":
            let resume = a["resume"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            let prompt = a["prompt"]?.stringValue ?? ""
            if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, resume == nil { throw ControlError("Missing prompt") }
            if a["wait"]?.boolValue == true, !flagsGiven(a).isEmpty { throw ControlError("wait can't go with plan, after_free or at: the agent isn't started yet") }
            if resume != nil, !flagsGiven(a).isEmpty { throw ControlError("A resumed session can't be planned: leave out plan, after_free and at") }
            let flags = flagsGiven(a)
            if flags.count > 1 { throw ControlError("Use only one of plan, after_free and at") }
            let project = a["project"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? FileManager.default.currentDirectoryPath
            let attach: JSONValue = .array((a["attach"]?.arrayValue ?? []).compactMap(\.stringValue).map {
                .string(URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardized.path)
            })
            var o: JSONValue = ["prompt": .string(prompt), "project": .string((project as NSString).expandingTildeInPath), "attachments": attach,
                                "plan": .bool(a["plan"]?.boolValue ?? false), "afterFree": .bool(a["after_free"]?.boolValue ?? false)]
            for (k, v) in [("provider", a["provider"]), ("isolation", a["isolation"]), ("model", a["model"]), ("mode", a["mode"]), ("effort", a["effort"]),
                           ("title", a["title"]), ("tag", a["tag"]), ("at", a["at"]), ("resume", a["resume"]), ("budget", a["budget"]), ("budgetMinutes", a["budget_minutes"])] {
                if let v, !v.isNull { o = o.setting(k, v) }
            }
            return ("start", o)
        case "set_status": return ("status", with([("text", a["text"]), ("progress", a["progress"]), ("keep", a["keep"])]))
        case "set_tag": return ("tag", with([("tag", a["tag"])]))
        case "snooze", "unsnooze":
            if name == "snooze", a["until"]?.stringValue?.isEmpty != false { throw ControlError("Missing until") }
            let target: JSONValue = a["agent"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }.map { .string($0) } ?? .string(agentId)
            return (name, JSONValue.object(["agent": target, "until": a["until"] ?? .null]))
        case "notify": return ("notify", with([("body", a["body"]), ("title", a["title"]), ("level", a["level"])]))
        case "open": return ("open", with([("target", a["target"])]))
        case "widget_set": return ("widget.set", with([("id", a["id"]), ("title", a["title"]), ("blocks", a["blocks"]), ("summary", a["summary"]),
                                                       ("pin", a["pin"]), ("ttl_minutes", a["ttl_minutes"])]))
        case "widget_show": return ("widget.show", with([("title", a["title"]), ("blocks", a["blocks"])]))
        case "widget_patch": return ("widget.patch", with([("id", a["id"]), ("title", a["title"]), ("blocks", a["blocks"]), ("summary", a["summary"]),
                                                           ("pin", a["pin"]), ("ttl_minutes", a["ttl_minutes"])]))
        case "widget_remove": return ("widget.rm", with([("id", a["id"])]))
        case "widget_list": return ("widget.ls", me)
        case "note_list": return ("note.ls", with([("query", a["query"]), ("language", a["language"])]))
        case "note_read": return ("note.read", with([("id", a["id"])]))
        case "note_create": return ("note.add", with([("text", a["text"]), ("language", a["language"])]))
        case "note_edit": return ("note.edit", with([("id", a["id"]), ("text", a["text"]), ("find", a["find"]), ("replace", a["replace"]), ("append", a["append"]), ("language", a["language"])]))
        case "note_delete": return ("note.rm", with([("id", a["id"])]))
        case "board_post":
            return ("board.post", with([("title", a["title"]), ("summary", a["summary"]), ("body", a["body"]), ("kind", a["kind"]), ("key", a["key"]),
                                        ("links", a["links"]), ("buttons", a["buttons"]), ("ttl_days", a["ttl_days"])]))
        case "board_update":
            return ("board.update", with([("id", a["id"]), ("title", a["title"]), ("summary", a["summary"]), ("body", a["body"]), ("kind", a["kind"]),
                                          ("links", a["links"]), ("buttons", a["buttons"]), ("ttl_days", a["ttl_days"])]))
        case "board_reply": return ("board.reply", with([("id", a["id"]), ("text", a["text"])]))
        case "board_list": return ("board.ls", with([("all", a["all"]), ("status", a["status"]), ("limit", a["limit"])]))
        case "board_read": return ("board.read", with([("id", a["id"])]))
        case "board_retract": return ("board.rm", with([("id", a["id"])]))
        case "archive_when_done": return ("archive.later", me)
        case "list_comments": return ("comment.ls", with([("all", a["all"])]))
        case "reply_to_comment": return ("comment.reply", with([("id", a["id"]), ("text", a["text"])]))
        case "comment_on_code":
            return ("comment.add", with([("path", a["path"]), ("line", a["line"]), ("end_line", a["end_line"]), ("text", a["text"]), ("repo", a["repo"])]))
        case "review_commit": return ("review.show", with([("commit", a["commit"]), ("repo", a["repo"])]))
        case "open_file": return ("code.open", with([("path", a["path"]), ("line", a["line"]), ("end_line", a["end_line"]), ("repo", a["repo"])]))
        case "show_comment": return ("comment.show", with([("id", a["id"])]))
        case "show_file": return ("file.show", with([("path", a["path"]), ("title", a["title"]), ("focus", a["focus"])]))
        default: throw ControlError("Unknown tool \(name)")
        }
    }

    /// Which of plan, after_free and at the call asked for.
    func flagsGiven(_ a: JSONValue) -> [String] {
        ["plan", "after_free", "at"].filter { k in
            if let b = a[k]?.boolValue { return b }
            return a[k]?.stringValue?.isEmpty == false
        }
    }

    /// Keep list output short: the full summary carries fields an agent has no use for.
    static func trim(_ cmd: String, _ r: JSONValue) -> JSONValue {
        if cmd == "start" || (cmd == "wait" && r["reason"] != nil) {
            return .object((r.objectValue ?? [:]).filter { ["id", "title", "state", "project", "queued", "afterFree", "plannedStartAt", "planned", "reason", "lastMessage", "pendingRequests"].contains($0.key) })
        }
        guard cmd == "agents", let list = r.arrayValue else { return r }
        let keys = ["id", "title", "state", "project", "tag", "schedule", "updated"]
        return .array(list.map { a in
            .object((a.objectValue ?? [:]).filter { keys.contains($0.key) })
        })
    }

    // MARK: JSON-RPC

    /// The reply to one message, or nil for a notification.
    public func handle(_ msg: JSONValue) async -> JSONValue? {
        guard let method = msg["method"]?.stringValue else { return nil }
        guard let id = msg["id"], !id.isNull else { return nil }
        func ok(_ result: JSONValue) -> JSONValue { ["jsonrpc": "2.0", "id": id, "result": result] }
        func fail(_ code: Int, _ m: String) -> JSONValue { ["jsonrpc": "2.0", "id": id, "error": ["code": .int(code), "message": .string(m)]] }
        switch method {
        case "initialize":
            let asked = msg["params"]?["protocolVersion"]?.stringValue
            return ok(["protocolVersion": .string(asked ?? Self.protocolVersion), "capabilities": ["tools": [:]],
                       "serverInfo": ["name": "dashy", "version": .string(Dashy.version)]])
        case "ping": return ok([:])
        case "tools/list": return ok(["tools": Self.listJSON()])
        case "tools/call":
            guard let name = msg["params"]?["name"]?.stringValue else { return fail(-32602, "Missing tool name") }
            let args = msg["params"]?["arguments"] ?? [:]
            do {
                let (cmd, cargs) = try command(name, args)
                var raw = try await call(cmd, cargs)
                if name == "new_agent", args["wait"]?.boolValue == true, let id = raw["id"]?.stringValue {
                    var w: JSONValue = ["agent": .string(id)]
                    if let t = args["timeout"]?.doubleValue { w = w.setting("timeout", .double(t)) }
                    raw = try await call("wait", w)
                }
                let r = Self.trim(cmd, raw)
                return ok(["content": [["type": "text", "text": .string(Self.text(r))]], "isError": false])
            } catch {
                let m = (error as? ControlError)?.message ?? "\(error)"
                return ok(["content": [["type": "text", "text": .string(m)]], "isError": true])
            }
        default: return fail(-32601, "Method not found: \(method)")
        }
    }

    static func text(_ r: JSONValue) -> String {
        if r.objectValue?.count == 1, r["ok"]?.boolValue == true { return "ok" }
        if r.isNull { return "ok" }
        return r.compactString
    }

    /// Serve stdin until it closes. stdout carries only protocol messages.
    public func run() async {
        while let line = readLine(strippingNewline: true) {
            guard !line.isEmpty, let msg = try? JSONValue.parse(Data(line.utf8)) else { continue }
            if let reply = await handle(msg), var data = try? reply.jsonData() {
                data.append(0x0A)
                FileHandle.standardOutput.write(data)
            }
        }
    }
}
