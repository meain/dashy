import AppKit
import DashyCore
import SwiftUI

/// A window for offscreen rendering that never shows up. AppKit clamps titled windows onto a visible
/// screen, so a window parked at (-4000,-4000) still appeared on top of the user's windows. Keeping the
/// frame as asked, fully transparent and click-through, makes it invisible while SwiftUI still lays out.
final class OffscreenWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    convenience init(size: NSSize, styleMask: NSWindow.StyleMask) {
        self.init(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size),
                  styleMask: styleMask, backing: .buffered, defer: false)
        alphaValue = 0
        ignoresMouseEvents = true
        hasShadow = false
        collectionBehavior = [.transient, .ignoresCycle, .stationary]
    }
}

/// `dashy --snapshot <scene> <out.png>` renders a scene with fixture data, for visual checks.
/// Scenes: focus, overview, narrow, newagent, review, history, terminal, question, plan, empty, menubar
@MainActor
enum SnapshotRunner {
    static func run(scene: String, output: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let model = Fixtures.model()
        model.isActive = false
        // Font overrides for checking Appearance settings: DASHY_FONT_SCALE, DASHY_UI_FONT, DASHY_MONO_FONT.
        let env = ProcessInfo.processInfo.environment
        if let s = env["DASHY_FONT_SCALE"].flatMap(Double.init) { FontSettings.shared.scale = s }
        if let f = env["DASHY_UI_FONT"] { FontSettings.shared.uiFamily = f }
        if let f = env["DASHY_MONO_FONT"] { FontSettings.shared.monoFamily = f }
        var size = NSSize(width: 1440, height: 900)
        var content: AnyView = AnyView(RootView().environment(model))

        switch scene {
        case "overview":
            break
        case "notes", "notes-strip", "notes-search", "notes-go", "notes-preview":
            // The notes drawer, with a few notes in a throwaway folder. notes-search has ⌘P open, notes-go a Go note, notes-preview the rendered markdown.
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dashy-notes-snap-\(UUID().uuidString)")
            model.notes = NoteStore(directory: dir)
            let todo = model.notes.create(text: "TODO\n- [ ] answer the review\n- [x] ship the drawer")
            let flaky = model.notes.create(text: "Flaky test idea\ncheck the clock in `sched_test`")
            let release = model.notes.create(text: "Release notes\n# 0.9\n- notes drawer with exponential backoff")
            let go = model.notes.create(text: "func backoff(n int) time.Duration {\n\treturn min(1<<n, 30) * time.Second\n}\n")
            let id = model.notes.create(text: """
                # Retry design

                Plan for the **net** package, see [RFC](https://example.com/rfc):

                - [x] pick a backoff
                - [ ] write the test in `retry_test.go`
                - [ ] decide *where* the cap lives

                > keep it boring
                """)
            model.notes.flush()
            model.notes.setExtension(go, "go")
            model.notes.setPinned(todo, true)
            for n in [flaky, release, go, id] { model.notes.openTab(n) }
            model.notesOpen = scene != "notes-strip"
            model.selectedNoteId = scene == "notes-go" ? go : id
            if scene == "notes-search" { model.notesSwitcherOpen = true; model.notesQuery = "backoff" }
            if scene == "notes-preview" { model.notesPreview = true }
        case "imageviewer-diagram":
            // A mermaid diagram zoomed in 6x: the strokes must stay crisp.
            model.store.selectedId = model.store.agents.first?.id
            let state = ImageViewerState(items: [.diagram("graph TD\n A[Start] --> B{Is it?}\n B -->|Yes| C[OK]\n B -->|No| D[Nope]")], index: 0)
            state.startZoom = 6
            model.imageViewer = state
        case "imageviewer", "imageviewer-single":
            // The image viewer over Overview: the first snapshots in build/shots, the filmstrip below.
            model.store.selectedId = model.store.agents.first?.id
            let shots = ["tabs", "focus", "overview", "plan"].map { "\(FileManager.default.currentDirectoryPath)/build/shots/\($0).png" }
                .filter { FileManager.default.fileExists(atPath: $0) }
            let items = (scene == "imageviewer-single" ? Array(shots.prefix(1)) : shots)
                .map { ViewerItem(id: "read-\($0)", name: ($0 as NSString).lastPathComponent, source: .path($0)) }
            model.imageViewer = ImageViewerState(items: items, index: min(1, items.count - 1))
        case "focus":
            // The right pane's Session tab (headline numbers, setup, tokens, tools, environment).
            if let id = model.store.selectedId {
                model.agentTabs[id] = .session
                // A morning of working and waiting for the Attention lane (kept within today, so it's drawn at any hour).
                let log = model.store.activity, title = model.store.agent(id)?.title ?? ""
                let day = Calendar.current.startOfDay(for: Date()), span = max(Date().timeIntervalSince(day), 7200)
                for (f, k) in [(0.0, ActivityKind.working), (0.25, .needsYou), (0.32, .working), (0.62, .needsYou), (0.68, .working), (0.92, .idle)] {
                    log.record(id, title: title, kind: k, at: Date().addingTimeInterval(-span * (1 - f)))
                }
            }
        case "tabs", "tabs-background", "tabs-subagents", "tabs-links", "tabs-files", "tabs-wakeups":
            // Overview with an agent that has processes, subagents, files and links; each scene opens one tab.
            let tabsAgent = Fixtures.tabs()
            if scene == "tabs-wakeups" { tabsAgent.setWakeupsForFixture(Fixtures.wakeups()) }
            model.store.load(fixtures: [tabsAgent] + Fixtures.all())
            model.store.selectedId = model.store.agents.first?.id
            if let id = model.store.selectedId {
                model.agentTabs[id] = ["tabs-background": .background, "tabs-subagents": .subagents, "tabs-links": .links, "tabs-files": .files,
                                       "tabs-wakeups": .wakeups][scene] ?? .thread
            }
        case "chatrail":
            // The chat rail: ticks for six prompts and an error on the thread's right edge.
            let a = Fixtures.chatRail()
            model.store.settings.chatRail = true   // off by default
            model.store.load(fixtures: [a] + Fixtures.all())
            model.store.selectedId = a.id
            model.agentTabs[a.id] = .thread
        case "widgets", "widgets-open", "widgets-gallery":
            // The Widgets tab: pinned first, the newest open and the rest folded; widgets-open has every card open,
            // widgets-gallery shows only the card with the kv, chips, log, code and links blocks.
            let a = Fixtures.tabs()
            a.record.widgets = Fixtures.widgets()
            if scene == "widgets-gallery" { a.record.widgets = a.record.widgets?.filter { $0.id == "gallery" } }
            if scene != "widgets" { a.record.widgets = a.record.widgets?.map { var w = $0; w.open = true; return w } }
            model.store.load(fixtures: [a] + Fixtures.all())
            model.store.selectedId = a.id
            model.agentTabs[a.id] = .widgets
        case "summary":
            // Agent whose review rounds were folded into a summary that waits for the next message.
            model.store.load(fixtures: [Fixtures.summarized()] + Fixtures.all())
            model.store.selectedId = model.store.agents.first?.id
        case "queued", "retry":
            // queued: a working agent quiet for 6 minutes (card pill and working line) with two dimmed queued
            // messages. retry: a crash row with the Continue chip and an overloaded error with Retry on the banner.
            let a = scene == "queued" ? Fixtures.queuedAndQuiet() : Fixtures.retryAndContinue()
            model.store.load(fixtures: [a] + Fixtures.all())
            model.store.selectedId = a.id
        case "chatcards":
            let a = Fixtures.chatCards()
            model.store.load(fixtures: [a] + Fixtures.all())
            model.store.selectedId = a.id
        case "shell":
            // `!command` cards in a transcript: sent as a turn (scrolling output) and added to the context only.
            let a = Fixtures.shellRuns()
            model.store.load(fixtures: [a] + Fixtures.all())
            model.store.selectedId = a.id
        case "afterfree":
            // The project queue: a message held (⌥↩) behind a working agent in the same folder, shown on its card
            // and above its composer, and a planned agent queued second.
            let all = Fixtures.all()
            let busy = all.first { $0.state == .working && $0.record.isolation == .sameDirectory } ?? all[0]
            let cwd = busy.record.cwd
            var r = AgentRecord(title: "Add queue tests", cwd: cwd, projectPath: busy.record.projectPath)
            r.afterFree = AfterFree(queuedAt: Date(timeIntervalSinceNow: -120), text: "Now add tests for the release order")
            let held = AgentSession.fixture(record: r, updates: [], prompts: ["Write the queue"])
            var p = AgentRecord(title: "Docs pass", cwd: cwd, projectPath: busy.record.projectPath)
            p.plannedPrompt = "Update the docs for the queue"
            p.afterFree = AfterFree(queuedAt: Date(timeIntervalSinceNow: -60), text: nil)
            let planned = AgentSession(record: p)
            model.store.load(fixtures: [held, planned] + all)
            model.store.selectedId = held.id
        case "compaction":
            // Cards for an agent just compacted while idle, one about to be, and one just restored.
            model.store.load(fixtures: Fixtures.compactions() + Fixtures.all())
            model.store.selectedId = model.store.agents.first?.id
        case "newagent", "newagent-message", "newlink":
            model.store.recentProjects = ["\(Fixtures.home)/dev/work/api-server", "\(Fixtures.home)/dev/work/pipeline", "\(Fixtures.home)/dev/src/dashy"]
            if scene == "newlink" {
                // A `dashy://new` link: folder that exists but is new to you, and a permission mode worth a look.
                model.linkPrefill = LinkNew(prompt: "Review my open PRs and list what blocks each one", project: "/tmp", mode: "auto", model: "sonnet", title: "PR review")
                model.newAgentPrefillProject = "/tmp"
            }
            content = AnyView(ZStack {
                RootView().environment(model).blur(radius: 2).opacity(0.6)
                NewAgentSheet(startAtMessage: scene != "newagent").environment(model).dashyControls().background(.background, in: RoundedRectangle(cornerRadius: 12))
                    .shadow(radius: 30).padding(.top, 60).frame(maxHeight: .infinity, alignment: .top)
            })
        case "providers-overview", "providers-sheet":
            // Two agents on and the cards, header pill and New agent sheet telling them apart: one opencode agent among Claude's.
            model.store.settings.providerConfigs = [ProviderConfig(id: .opencode, kind: .opencode, enabled: true)]
            model.store.recentProjects = ["\(Fixtures.home)/dev/work/api-server", "\(Fixtures.home)/dev/src/dashy"]
            model.store.load(fixtures: Fixtures.all())
            for i in model.store.agents.indices where i % 3 == 1 { model.store.agents[i].record.provider = "opencode" }
            if scene == "providers-sheet" {
                model.newAgentPrefillProject = "\(Fixtures.home)/dev/work/api-server"
                content = AnyView(ZStack {
                    RootView().environment(model).blur(radius: 2).opacity(0.6)
                    NewAgentSheet(startAtMessage: true).environment(model).dashyControls().background(.background, in: RoundedRectangle(cornerRadius: 12))
                        .shadow(radius: 30).padding(.top, 60).frame(maxHeight: .infinity, alignment: .top)
                })
            }
        case "model-picker", "model-picker-search":
            // The searchable model list for a provider with hundreds of models (opencode), with two stars and two recents.
            size = NSSize(width: 420, height: 460)
            var opts = [AgentOption("default", "Default")]
            for (v, vn, ms) in [("anthropic", "Anthropic", ["Claude Opus 4.5", "Claude Sonnet 4.5", "Claude Haiku 4.5"]),
                                ("openai", "OpenAI", ["GPT-5.4", "GPT-5.4 Fast", "GPT-5.2 Pro", "GPT-5.2"]),
                                ("google", "Google", ["Gemini 3 Pro", "Gemini 3 Flash"]),
                                ("opencode", "OpenCode", ["Nemotron 3.5 Lightning Free", "Big Pickle"])] {
                for m in ms { opts.append(AgentOption("\(v)/\(m.lowercased().replacingOccurrences(of: " ", with: "-"))", "\(vn)/\(m)")) }
            }
            model.store.settings.starredModels = ["opencode": ["openai/gpt-5.4-fast", "anthropic/claude-sonnet-4.5"]]
            model.store.settings.recentModels = ["opencode": ["google/gemini-3-pro", "opencode/nemotron-3.5-lightning-free"]]
            content = AnyView(ModelPickerView(provider: .opencode, options: opts, current: "anthropic/claude-sonnet-4.5", onPick: { _ in },
                                              initialQuery: scene == "model-picker-search" ? "gpt 5 fast" : "")
                .environment(model).dashyControls().background(.background))
        case "schedules", "newschedule", "scheduleedit":
            model.store.recentProjects = ["\(Fixtures.home)/dev/work/api-server", "\(Fixtures.home)/dev/src/dashy"]
            let project = "\(Fixtures.home)/dev/work/api-server"
            var triage = Schedule(name: "morning-triage", prompt: "Summarise the PRs I authored or review that need action today, and list anything failing CI.",
                                  projectPath: project, spec: "weekdays 09:00", model: "sonnet", catchUp: true, now: Date().addingTimeInterval(-9 * 86400))
            // Older runs that archived themselves: one from before outcomes were recorded (flat half bar), then
            // done, needed you, error and stopped, each with its own duration and cost.
            triage.log(.started, at: Date().addingTimeInterval(-8 * 86400), agent: UUID())
            for (day, outcome, mins, cost) in [(7.0, ScheduleEvent.Outcome.done, 4.0, 0.18), (6, .needsYou, 12, 0.41), (5, .done, 6, 0.22),
                                               (4.5, .error, 1, 0.05), (4, .stopped, 9, 0.30)] {
                let when = Date().addingTimeInterval(-day * 86400), id = UUID()
                triage.log(.started, at: when, agent: id)
                triage.recordOutcome(agent: id, outcome: outcome, cost: cost, endedAt: when.addingTimeInterval(mins * 60))
            }
            let runs = Array(model.store.agents.prefix(3))
            for (i, a) in runs.enumerated() {
                let when = Date().addingTimeInterval(-Double(runs.count - i) * 86400)
                a.setScheduleId(triage.id)
                a.record.title = "morning-triage · " + when.formatted(.dateTime.month(.abbreviated).day().hour().minute())
                a.record.createdAt = when
                triage.log(.started, at: when, agent: a.id)
            }
            triage.log(.skipped, at: Date().addingTimeInterval(-3.5 * 86400), note: "Dashy wasn't running at Mon 09:00")
            triage.log(.failed, at: Date().addingTimeInterval(-0.5 * 86400), note: "couldn't start")
            var bump = Schedule(name: "dep-bump", prompt: "Check for outdated Go modules and open a draft PR with the safe bumps.",
                                projectPath: "\(Fixtures.home)/dev/src/dashy", spec: "daily 02:00", model: "haiku")
            bump.enabled = false
            model.store.schedules = [triage, bump]
            model.overviewMode = .schedules
            model.selectedScheduleId = triage.id
            if scene == "newschedule" {
                model.newAgentRepeats = true
                content = AnyView(ZStack {
                    RootView().environment(model).blur(radius: 2).opacity(0.6)
                    NewAgentSheet(startAtMessage: true).environment(model).dashyControls().background(.background, in: RoundedRectangle(cornerRadius: 12))
                        .shadow(radius: 30).padding(.top, 30).frame(maxHeight: .infinity, alignment: .top)
                })
            } else if scene == "scheduleedit" {
                // The card in edit mode; the pane beside it is always the full editor.
                model.editingScheduleId = triage.id
            }
        case "snooze-sheet", "snooze-month":
            // The custom snooze picker over Overview: week strip, or the month. One snoozed agent wakes in a few days.
            let agents = model.store.agents
            if let first = agents.first, let other = agents.dropFirst().first {
                let wake = Calendar.current.date(byAdding: .day, value: 4, to: Date()) ?? Date()
                model.store.snooze(other.id, until: .date(wake))
                content = AnyView(ZStack {
                    RootView().environment(model).blur(radius: 2).opacity(0.6)
                    SnoozeSheet(agentId: first.id, startInMonth: scene == "snooze-month").environment(model).dashyControls()
                        .background(.background, in: RoundedRectangle(cornerRadius: 12)).shadow(radius: 30)
                })
            }
        case "snoozed":
            let agents = model.store.agents
            if agents.count > 2 {
                model.store.snooze(agents[0].id, until: .nextMessage)
                model.store.snooze(agents[1].id, until: .date(SnoozeUntil.tomorrow()))
                model.store.snooze(agents[2].id, until: .date(SnoozeUntil.nextMonday()))
            }
            model.laterOpen = true
        case "board", "board-away":
            // The Board tab: a few posts from background agents, one with a thread, one decision with buttons, one done.
            let now = Date()
            let project = "\(Fixtures.home)/dev/src/notes"
            let live = model.store.agents.first?.id ?? UUID()
            func entry(_ agent: String, _ title: String, _ summary: String, _ body: String, kind: String = "fyi", ago: Double, id: UUID = UUID()) -> BoardEntry {
                BoardEntry(agentId: id, agentTitle: "\(agent) · Nov 11", scheduleId: nil, projectPath: project, key: nil, kind: kind, title: title,
                           summary: summary, body: body, now: now.addingTimeInterval(-ago * 3600))
            }
            var drift = entry("jira-sprint-drift", "3 tickets drifted this sprint", "DP-4412 has no PR after four days, DP-4430 and DP-4438 have not moved.",
                              "## Sprint 47, 3 of 14 tickets look stuck\n\n- **DP-4412** in progress four days, no PR, last comment Friday\n- **DP-4430** in review, the PR has no reviewer\n- **DP-4438** to do, blocked by DP-4412",
                              kind: "result", ago: 0.3, id: live)
            drift.links = ["https://example.atlassian.net/browse/DP-4412"]
            drift.replies = [BoardReply(author: "user", text: "Which one is oldest? Draft a nudge for the DP-4412 owner.", date: now.addingTimeInterval(-600)),
                             BoardReply(author: "agent", agentTitle: "jira-sprint-drift · Nov 11", text: "DP-4412 is oldest. Draft: \"Hi, DP-4412 has been in progress since Friday with no PR. Anything blocking?\"", date: now.addingTimeInterval(-540))]
            var stale = entry("stale-workspaces", "7 stale jj workspaces (4.1 GB)", "Forget five of them, keep claude and review.",
                              "- **claude**, **review**: used this week, keep\n- **ast**, **e2e-um**, **fin**, **oncall**, **secondary**: not touched for 40+ days",
                              kind: "decision", ago: 5)
            stale.buttons = [BoardButton(label: "Forget 5", text: "Forget the five idle workspaces."), BoardButton(label: "Keep all", text: "Keep them all."), BoardButton(label: "Show sizes", text: "Show each workspace's size.")]
            var read = entry("dashy-daily-report", "Daily report: 11 agents, 142 turns, $9.40", "Replaces the earlier report from the same schedule.", "11 agents, 142 turns.", ago: 20)
            read.unread = false
            var done = entry("backlog-hygiene", "Backlog: 4 items older than two weeks", "Suggest dropping two, splitting one.", "Four old items.", ago: 22)
            done.unread = false
            done.done = true
            model.store.board = [drift,
                                 entry("confluence-pick", "Pick: ADX hot cache sizing runbook", "Updated yesterday by Tim, explains why four days of hot cache is the default.", "A short pick.", ago: 3.5),
                                 entry("ai-model-news", "Sonnet 5.5 pricing unchanged, Gemini adds 2M context", "Three items worth a look. Nothing that changes your model defaults.", "Three items.", ago: 4),
                                 stale, read, done]
            model.overviewMode = .board
            model.selectedBoardId = drift.id
            // Unread entries while another tab is open: the Board pill is tinted.
            if scene == "board-away" { model.overviewMode = .agents }
        case "bookmarks":
            for a in model.store.agents.prefix(2) { model.store.setBookmarked(a.id, true) }
            model.overviewMode = .bookmarks
        case "grouped-project", "grouped-status", "grouped-folded":
            // A grouped sort: a header per project or state; grouped-folded has the first section folded.
            model.overviewSort = scene == "grouped-status" ? .status : .project
            if scene == "grouped-folded", let first = model.store.sections(model.store.unsnoozed, by: .project).first {
                model.collapsedSections.insert(first.id)
            }
        case "nomatch":
            // A filter that hides every card: the empty message with Clear filters.
            model.filter = "zzz"
        case "archived-empty":
            // The Archived tab with nothing archived yet.
            model.overviewMode = .archived
        case "archived":
            // The Archived tab with a few cards; the second is highlighted (as the arrow keys leave it) and its pane is open.
            let recs = [("Migrate CI to nix", "pipeline", 2.0), ("Fix flaky cache test", "api-server", 26.0),
                        ("Bump Go to 1.27", "api-server", 50.0), ("Draft the retry design", "dashy", 75.0)].map { t, p, h in
                var r = Fixtures.record(t, project: p, ago: h * 3600, cost: h / 20)
                r.archived = true
                r.archivedAt = r.lastActivityAt
                return r
            }
            model.store.load(fixtures: model.store.agents, archived: recs)
            model.overviewMode = .archived
            model.viewedArchived = recs[1]
        case "plannededit":
            // Two planned agents; the first has its card in edit mode and is the one the pane shows.
            var r1 = Fixtures.record("Fix flaky cache test", project: "dashy", ago: 60, cost: 0)
            r1.plannedPrompt = "Find why TestCache fails under -race and fix it. Don't touch the public API."
            r1.plannedEffort = "high"; r1.model = "sonnet"; r1.mode = "auto"
            var r2 = Fixtures.record("Update the docs", project: "dashy", ago: 120, cost: 0)
            r2.plannedPrompt = "Bring the README Keyboard table in line with the shortcuts in the app."
            let planned = [AgentSession(record: r1), AgentSession(record: r2)]
            model.store.load(fixtures: planned + Fixtures.all())
            model.store.selectedId = planned[0].id
            model.editingPlannedId = planned[0].id
        case "later", "later-open", "later-many":
            // Planned agents with start times: one inside the last five minutes (shown in Agents with a countdown),
            // one a few hours out (hidden, listed in Snoozed), one with no time. `later-open` opens the Later section under the grid.
            var r1 = Fixtures.record("Re-check PR #482", project: "dashy", ago: 60, cost: 0)
            r1.plannedPrompt = "Check PR #482: CI green? Any review comments? Reply or fix."
            var r2 = Fixtures.record("Re-evaluate the ADX SKU size", project: "dashy", ago: 120, cost: 0)
            r2.plannedPrompt = "Re-evaluate the prod ADX SKU size with last month's numbers."
            var r3 = Fixtures.record("Update the docs", project: "dashy", ago: 180, cost: 0)
            r3.plannedPrompt = "Bring the README Keyboard table in line with the shortcuts in the app."
            let planned = [AgentSession(record: r1), AgentSession(record: r2), AgentSession(record: r3)]
            model.store.load(fixtures: planned + Array(Fixtures.all().prefix(3)))
            model.store.setStartTime(planned[0], at: Date().addingTimeInterval(252))
            model.store.setStartTime(planned[1], at: SnoozeUntil.tomorrow())
            model.store.selectedId = planned[0].id
            if scene == "later-many" {
                // Enough waiting agents that the folded chips must wrap onto several lines.
                for (i, t) in ["Rotate the staging certs", "Review the notification retry-policy PR and answer every open comment", "Migrate audit events", "Fix flaky TestCache", "Check the weekly cost report"].enumerated() {
                    var r = Fixtures.record(t, project: "dashy", ago: Double(200 + i), cost: 0)
                    r.plannedPrompt = t
                    let a = AgentSession(record: r)
                    model.store.load(fixtures: model.store.agents + [a])
                    model.store.setStartTime(a, at: Date().addingTimeInterval(Double(7 + i * 9) * 3600))
                }
            }
            model.laterOpen = scene == "later-open"
        case "budget", "budget-edit":
            // Budgets on four cards: under the cap, near it, over the dollar cap, over the time cap.
            let caps: [(Double, AgentBudget, Double)] = [
                (4.72, AgentBudget(usd: 10), 0), (8.40, AgentBudget(usd: 10, minutes: 60), 20 * 60),
                (10.31, AgentBudget(usd: 10), 0), (1.2, AgentBudget(minutes: 20), 22 * 60),
            ]
            for (a, c) in zip(model.store.agents, caps) {
                a.record.cost = c.0
                a.record.budget = c.1
                a.record.workSeconds = c.2
            }
            if scene == "budget-edit", let a = model.store.agents.first {
                content = AnyView(BudgetPopover(agent: a, isPresented: .constant(true)).background(Palette.card))
                size = NSSize(width: 340, height: 200)
            }
        case "btw", "btw-past", "btw-ask":
            // The /btw card over the agent pane: a question answered with allowed tool rows, one that asked to change
            // something (refused), and the "Past" list with earlier chats.
            func rec(_ q: String, _ a: String, ago: TimeInterval, tools: [SideToolRecord] = []) -> SideChatRecord {
                SideChatRecord(id: UUID(), sessionId: nil, createdAt: Date().addingTimeInterval(-ago), turns: [
                    SideTurnRecord(question: q, answer: a, askedAt: Date().addingTimeInterval(-ago), error: nil, tools: tools),
                ])
            }
            let read = SideToolRecord(id: "t1", kind: "read", name: "Read", title: "Read", subject: "internal/client/retry.go", failed: false, refused: false)
            let grep = SideToolRecord(id: "t2", kind: "search", name: "Grep", title: "Grep", subject: "RetryPolicy", failed: false, refused: false)
            let edit = SideToolRecord(id: "t3", kind: "edit", name: "Edit", title: "Edit", subject: "internal/client/retry.go", failed: false, refused: true)
            let current = SideChatRecord(id: UUID(), sessionId: nil, createdAt: Date().addingTimeInterval(-300), turns: [
                SideTurnRecord(question: "which file defines the retry policy?",
                               answer: "It's `internal/client/retry.go:42`: 5 attempts, exponential backoff from 200ms, capped at 10s. Only 5xx and timeouts are retried.",
                               askedAt: Date().addingTimeInterval(-300), error: nil, tools: [grep, read]),
                SideTurnRecord(question: "raise it to 8 attempts",
                               answer: "I can't change files from a side question. Ask in the main thread and I'll set `maxAttempts` to 8.",
                               askedAt: Date().addingTimeInterval(-120), error: nil,
                               tools: [edit] + (scene == "btw-ask" ? [SideToolRecord(id: "ask1", kind: "execute", name: "Bash", title: "Bash", subject: "kargo get stage", failed: false, refused: false)] : [])),
            ])
            let older = [rec("why does the test flake on CI?", "The clock isn't injected.", ago: 86400),
                         rec("explain the outbox table", "It buffers events until the publisher acks them.", ago: 3 * 86400),
                         rec("is the v1 endpoint still used?", "Only by the legacy importer.", ago: 6 * 86400)]
            if let a = model.store.agents.first {
                a.record.sideChats = [current] + older
                model.store.selectedId = a.id
                if scene == "btw" || scene == "btw-ask" {
                    let chat = model.store.makeSideChat(a, resuming: current, persist: false)
                    model.sideChats[a.id] = chat
                    if scene == "btw-ask" {
                        // The fork wants to run a command in the parent's mode: the approval card inside the chat.
                        let call = ToolCallFields(toolCallId: "ask1", title: "Bash", kind: .execute, status: nil, content: nil, locations: nil,
                                                  rawInput: .object(["command": .string("kargo get stage queue-access-proxy -o yaml")]))
                        let opts = [PermissionOption(optionId: "a", name: "Yes", kind: .allowOnce),
                                    PermissionOption(optionId: "b", name: "Yes, and don't ask again for kargo commands", kind: .allowAlways),
                                    PermissionOption(optionId: "c", name: "No", kind: .rejectOnce)]
                        Task { _ = await chat.decide(RequestPermissionRequest(sessionId: "x", toolCall: call, options: opts)) }
                    }
                } else {
                    content = AnyView(PastChats(agent: a, current: current.id, close: {}).background(Palette.card).environment(model))
                    size = NSSize(width: 340, height: 230)
                }
            }
        case "context":
            // What fills the context window: the popover behind the header's "74% context".
            let a = Fixtures.contextHeavy()
            model.store.load(fixtures: [a])
            content = AnyView(ContextPopover(agent: a, isPresented: .constant(true)).background(Palette.card).environment(model))
            size = NSSize(width: 320, height: 300)
        case "pinned":
            for a in model.store.agents.prefix(2) { model.store.setPinned(a.id, true) }
            model.store.agents.first?.record.createdAt = Date().addingTimeInterval(-6 * 3600 - 12 * 60)
        case "narrow":
            // Too narrow for one row of filter pills: they wrap, and separators never start or end a row.
            size = NSSize(width: 1000, height: 640)
            for a in model.store.agents.prefix(2) { model.store.setBookmarked(a.id, true) }
        case "header":
            // The pane header at its three widths (narrow, mid, wide), calm and busy: plan mode, a high effort, a plan
            // running, 82% context, a budget near its cap and an overlap with another agent on the same file.
            size = NSSize(width: 1000, height: 1100)
            let calm = AgentSession.fixture(record: Fixtures.record("Fix header layout", project: "dashy", ago: 5, cost: 2.12),
                                            updates: [Fixtures.config(mode: "auto"), Fixtures.usage(32_000, 2.12)],
                                            prompts: ["Fix the header."], working: false)
            let busyRecord = Fixtures.record("Fix the pane header layout and the overflow menu", project: "dashy", ago: 3, cost: 4.80)
            let path = "\(busyRecord.cwd)/Sources/DashyApp/Views/AgentHeader.swift"
            let edit = Fixtures.tool("e1", "Edit AgentHeader.swift", kind: .edit, locations: [path], toolName: "Edit")
            let busy = AgentSession.fixture(record: busyRecord, updates: [
                Fixtures.config(model: "sonnet", mode: "plan", effort: "high"), Fixtures.usage(164_000, 4.80), edit,
                Fixtures.plan([("Layouts", "completed"), ("Capsule", "in_progress"), ("Snapshots", "pending"), ("Docs", "pending")]),
            ], prompts: ["Fix it."], working: true)
            busy.record.budget = AgentBudget(usd: 5)
            let other = AgentSession.fixture(record: Fixtures.record("Rename the tab bar", project: "dashy", ago: 8, cost: 0.4),
                                             updates: [Fixtures.config(), edit], prompts: ["Rename."], working: false)
            let rewind = AgentSession.fixture(record: Fixtures.record("Dashy rewind and fork UI", project: "dashy", ago: 4, cost: 3.99),
                                              updates: [Fixtures.config(model: "sonnet", mode: "auto"), Fixtures.usage(0, 3.99)],
                                              prompts: ["Fork."], working: false)
            // Versions on the busy card, so its icon shows the count.
            let rv = AgentVersion(sessionId: "a", label: "x", labelSource: .placeholder, kind: .original)
            busy.record.versions = [rv, AgentVersion(sessionId: "b", parentId: rv.id, label: "y", labelSource: .placeholder, kind: .rewind),
                                    AgentVersion(sessionId: "c", parentId: rv.id, label: "z", labelSource: .placeholder, kind: .fork)]
            model.store.load(fixtures: [calm, busy, other, rewind])
            // Another version of the busy card is waiting for you: the icon shows an amber mark.
            var waitingRecord = Fixtures.record("x", project: "dashy", ago: 1, cost: 0.1)
            waitingRecord.id = busy.id
            waitingRecord.sessionId = "b"
            let waiting = AgentSession.fixture(record: waitingRecord, updates: [], prompts: ["go"], working: false)
            waiting.addFixturePending(.url(message: "open", url: "https://example.com"))
            model.store.installDetachedForFixture(waiting, version: busy.record.versions?[1].id ?? "")
            func block(_ label: String, _ width: CGFloat, _ a: AgentSession) -> some View {
                VStack(alignment: .leading, spacing: 3) {
                    Text(label).font(Typo.ui(size: 11)).foregroundStyle(.secondary)
                    VStack(spacing: 0) {
                        AgentHeader(agent: a)
                        ContextGauge(agent: a)
                        AgentTabBar(agent: a)
                    }
                    .frame(width: width).background(.background)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15)))
                }
            }
            content = AnyView(VStack(alignment: .leading, spacing: 14) {
                block("540 calm, longer title", 540, rewind)
                block("560 calm", 560, calm)
                block("560 busy", 560, busy)
                block("360 busy (narrow)", 360, busy)
                block("360 calm (narrow)", 360, calm)
                block("900 busy (wide)", 900, busy)
            }
            .environment(model).padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).dashyControls().background(.windowBackground))
        case "effort-capsule", "effort-capsule-off":
            size = NSSize(width: 600, height: 140)
            if scene == "effort-capsule-off" { model.store.settings.showEffortInModelCapsule = false }
            let tuned = AgentSession.fixture(record: Fixtures.record("Tune the capsule", project: "dashy", ago: 5, cost: 1.2),
                                             updates: [Fixtures.config(model: "sonnet", mode: "auto", effort: "high"), Fixtures.usage(32_000, 1.2)],
                                             prompts: ["Tune it."], working: false)
            model.store.load(fixtures: [tuned])
            content = AnyView(AgentHeader(agent: tuned)
                .frame(width: 560).background(.background)
                .environment(model).padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).dashyControls().background(.windowBackground))
        case "versions":
            // The versions popover: an outline of a card's versions (one hidden, one gone, one renamed), a card
            // forked from it, and the same card seen from the fork.
            size = NSSize(width: 1100, height: 520)
            let t0 = Date().addingTimeInterval(-6 * 3600)
            let card = AgentSession.fixture(record: Fixtures.record("Fix importer dropping rows", project: "dashy", ago: 5, cost: 2.12),
                                            updates: [Fixtures.config(), Fixtures.usage(60_000, 2.12)],
                                            prompts: ["Why does the importer drop rows?", "Use encoding/csv with LazyQuotes."], working: false)
            card.record.sessionId = "s-lazy"
            var root = AgentVersion(sessionId: "s-root", label: "Fix importer dropping rows", labelSource: .placeholder, kind: .original,
                                    createdAt: t0, lastActiveAt: t0.addingTimeInterval(1800), turns: 2)
            var strip = AgentVersion(sessionId: "s-bom", parentId: root.id, label: "Strip BOM only", labelSource: .model, kind: .edit,
                                     createdAt: t0.addingTimeInterval(3600), lastActiveAt: t0.addingTimeInterval(4000), turns: 3)
            let lazy = AgentVersion(sessionId: "s-lazy", parentId: root.id, label: "LazyQuotes in encoding/csv", labelSource: .model, kind: .rewind,
                                    createdAt: t0.addingTimeInterval(5400), turns: 14)
            let noTest = AgentVersion(sessionId: "s-lazy2", parentId: lazy.id, label: "LazyQuotes, no test", labelSource: .firstMessage, kind: .fork,
                                      createdAt: t0.addingTimeInterval(7200), lastActiveAt: t0.addingTimeInterval(7300), turns: 5)
            var stream = AgentVersion(sessionId: "s-stream", parentId: root.id, label: "Streaming reader", labelSource: .user, kind: .rewind,
                                      createdAt: t0.addingTimeInterval(9000), lastActiveAt: t0.addingTimeInterval(12000), turns: 9)
            var bench = AgentVersion(sessionId: "s-bench", parentId: stream.id, label: "Streaming + benchmarks", labelSource: .model, kind: .fork,
                                     createdAt: t0.addingTimeInterval(13000), lastActiveAt: t0.addingTimeInterval(14000), turns: 12)
            let channels = AgentVersion(sessionId: "s-chan", parentId: stream.id, label: "Streaming with channels", labelSource: .model, kind: .fork,
                                        createdAt: t0.addingTimeInterval(13500), lastActiveAt: t0.addingTimeInterval(13800), turns: 4)
            var gone = channels
            gone.gone = true
            bench.turns = 12
            strip.turns = 3
            stream.turns = 9
            root.turns = 2
            card.record.versions = [root, strip, lazy, noTest, stream, bench, gone]
            let child = AgentSession.fixture(record: Fixtures.record("Importer docs", project: "dashy", ago: 20, cost: 0.3),
                                             updates: [Fixtures.config()], prompts: ["Docs."], working: false)
            child.record.forkedFrom = ForkOrigin(agentId: card.id, title: card.title)
            model.store.load(fixtures: [card, child])
            // Three versions running off screen: one working, one waiting for you, one that finished.
            func background(_ v: AgentVersion, working: Bool = false, needs: Bool = false, finished: Bool = false) {
                var r = Fixtures.record(card.title, project: "dashy", ago: 5, cost: 0.5)
                r.id = card.id
                r.sessionId = v.sessionId
                let tool = Fixtures.tool("b-\(v.sessionId)", "Bash", kind: .execute, status: .inProgress, command: "go test ./internal/csv/...", toolName: "Bash")
                let s = AgentSession.fixture(record: r, updates: working ? [tool] : [], prompts: ["go"], working: working)
                if needs {
                    s.addFixturePending(.permission(RequestPermissionRequest(
                        sessionId: v.sessionId, toolCall: ToolCallFields(toolCallId: "p", title: "Edit importer.go", kind: .edit),
                        options: [PermissionOption(optionId: "allow", name: "Allow", kind: .allowOnce)])), toolCallId: "p")
                }
                s.unread = finished
                model.store.installDetachedForFixture(s, version: v.id)
            }
            background(stream, working: true)
            background(strip, needs: true)
            background(bench, finished: true)
            content = AnyView(HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("From the card").font(Typo.ui(size: 11)).foregroundStyle(.secondary)
                    VersionsPanel(agent: card).background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("From the forked card").font(Typo.ui(size: 11)).foregroundStyle(.secondary)
                    VersionsPanel(agent: child).background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
                }
            }
            .environment(model).padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).dashyControls().background(.windowBackground))
        case "hoverbar":
            // Copy, Listen and From here as they sit on a message's hover bar: the three should look alike.
            size = NSSize(width: 420, height: 140)
            let a = Fixtures.tabs()
            content = AnyView(HStack(spacing: 10) {
                CopyButton(help: "Copy") {}
                Button {} label: { Label("Listen", systemImage: "speaker.wave.2") }
                    .buttonStyle(.dashyBorderless).controlSize(.small).foregroundStyle(.secondary)
                Menu {
                    Button("Rewind here") {}
                    Button("Fork here") {}
                    Button("Fork to card") {}
                } label: {
                    HStack(spacing: 4) {
                        Label("From here", systemImage: "arrow.triangle.branch")
                        Image(systemName: "chevron.down").font(Typo.ui(size: 8, weight: .semibold))
                    }
                }
                .menuStyle(.button).buttonStyle(.dashyBorderless).controlSize(.small).foregroundStyle(.secondary)
                .menuIndicator(.hidden).fixedSize()
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Palette.card, in: Capsule()).overlay(Capsule().strokeBorder(Palette.line))
            .environment(model).environment(\.viewerAgent, a).padding(40).dashyControls().background(.windowBackground))
        case "review-status":
            // Added, deleted, renamed, mode-only and binary files in the working copy.
            let repo = DemoRepo.makeStatus()
            let a = model.store.agents[0]
            a.record.cwd = repo
            a.record.projectPath = repo
            ReviewState.initialFolds = ([], [])
            model.expandedId = a.id
            model.reviewOpen = true
            model.reviewTab = .review
        case "review", "review-multi", "review-fold", "review-find", "review-cursor", "files", "files-peek", "filepopup", "filepopup-expanded", "filepopup-share":
            let repo = DemoRepo.make()
            let a = model.store.agents[0]
            a.record.cwd = repo
            a.record.projectPath = repo
            if scene == "review-multi" || scene == "review-fold" { a.record.reviewDirectories = [DemoRepo.makeSecond()] }
            // The second repo's commits are folded in the rail, the first repo's files in the tree: they fold separately.
            ReviewState.initialFolds = scene == "review-fold" ? (rail: ["/tmp/dashy-demo-repo-2"], tree: ["/tmp/dashy-demo-repo"]) : ([], [])
            model.expandedId = a.id
            model.reviewOpen = true
            model.reviewTab = scene == "files" || scene == "files-peek" ? .files : .review
            if scene == "review-find" { ReviewState.initialFind = "audit" }
            // The keyboard cursor on the first hunk of a commit whose changed lines have word-level marks.
            if scene == "review-cursor" { ReviewState.initialCursorCommit = "Switch consumers" }
            if scene == "files-peek" { ReviewState.initialFile = ("internal/audit/shim.go", 3, "AuditV2") }
            DemoRepo.seedComments(model.store, agent: a, repo: repo)
            if scene.hasPrefix("filepopup") {
                // The file popup at its normal size, or after Expand (about 94% of the screen), over the window.
                if scene == "filepopup-expanded" { size = NSScreen.main?.visibleFrame.size ?? size }
                let state = model.reviewState(for: a)
                state.showFullFile(repo: repo, path: "internal/audit/shim.go", line: 3, endLine: nil)
                content = AnyView(ZStack {
                    RootView().environment(model).blur(radius: 2).opacity(0.6)
                    FilePopupSheet(state: state, startExpanded: scene == "filepopup-expanded").environment(model).dashyControls().fixedSize()
                        .background(.background, in: RoundedRectangle(cornerRadius: 12)).shadow(radius: 30)
                    if scene == "filepopup-share" {
                        // The Share popover (a real link on this Mac's address) beside the popup's Share button.
                        let full = repo + "/internal/audit/shim.go"
                        SharePreview(share: model.fileShare, path: full)
                            .background(.background, in: RoundedRectangle(cornerRadius: 10)).shadow(radius: 12)
                            .offset(x: 300, y: -250)
                    }
                })
            }
        case "terminal":
            if let a = model.store.agents.first(where: { $0.title.contains("e2e") }) {
                a.record.cwd = DemoRepo.make()
                model.store.selectedId = a.id
                model.terminalOpen.insert(a.id)
                // Type a command into the shell once it's up.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    TerminalManager.shared.tabs(for: a).first?.view.send(txt: "jj st\r")
                }
                // Dump the buffer so tests can check the shell really runs (capture may not draw it).
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
                    guard let v = TerminalManager.shared.tabs(for: a).first?.view else { return }
                    v.selectAll()
                    let text = v.getSelection() ?? "<no selection>"
                    try? text.write(toFile: output + ".txt", atomically: true, encoding: .utf8)
                }
            }
        case "reading", "reading-link":
            // The last reply being read aloud: sentence wash, word chip and the docked player.
            model.store.selectedId = model.store.agents.first?.id
            if let a = model.store.selected, let e = a.entries.last(where: { $0.kind == .agent && $0.messageId != nil }) {
                let segs = SpeechScript.segments(MarkdownText.speechBlocks(e.text))
                let k = min(1, max(0, segs.count - 1))
                if segs.indices.contains(k) {
                    let s = segs[k]
                    model.narrator.speed = 1.5
                    model.narrator.poseForSnapshot(messageId: e.id, ownerId: a.id,
                                                   cursor: SpeechCursor(block: s.block, sentence: s.sentence, word: s.words[min(2, s.words.count - 1)].display),
                                                   sentence: k, of: segs.count, progress: Double(k + 1) / Double(max(segs.count, 1)))
                }
            }
        case "widget-table":
            // A wrapping widget table at chat width and at the compact pane width (stacked), plus a short state table.
            size = NSSize(width: 860, height: 560)
            func table(_ columns: [String], _ rows: [[String]]) -> WidgetBlock {
                let data = try! JSONSerialization.data(withJSONObject: ["type": "table", "columns": columns, "rows": rows])
                return try! JSONDecoder().decode(WidgetBlock.self, from: data)
            }
            let long = table(["Option", "Change", "Trade-off"], [
                ["Drop the e2e", "Remove it from #8223. Cover the report path with unit tests only", "Loses end-to-end coverage until Key Vault access is fixed"],
                ["Emit for MOCK-family reports", "Emit when status is Completed or Mock", "Puts a test-only branch in production code"],
                ["Keep it, assert only the report", "Keep the e2e for the HTTP path and skip the emit check", "Doesn't test what the PR adds"],
            ])
            let short = table(["Region", "Pods", "State"], [["eu", "5/5", "done"], ["us", "3/5", "running"], ["asia", "0/5", "todo"]])
            content = AnyView(HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 20) { WidgetTable(block: long, compare: false); WidgetTable(block: short, compare: false) }.frame(width: 520)
                VStack(alignment: .leading, spacing: 20) { WidgetTable(block: long, compare: false); WidgetTable(block: short, compare: false) }.frame(width: 250)
            }.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).dashyControls().background(.background))
        case "table":
            size = NSSize(width: Double(env["DASHY_TABLE_WIDTH"] ?? "") ?? 520, height: 300)
            let md = """
            | Cluster | | p50 | p90 | p99 | max |
            |---|---|---|---|---|---|
            | Sweden Central | before | 35.2 | 55.7 | 67.8 | 74.4 |
            | | now | 12.1 | 20.0 | 43.8 | 58.0 |
            | Central US | before | 12.4 | 21.4 | n/a | 54.4 |
            | | now | 6.1 | 9.9 | 22.4 | 38.6 |
            """
            content = AnyView(MarkdownText(text: md).padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).dashyControls().background(.background))
        case "markdown":
            size = NSSize(width: 420, height: 640)
            let md = """
            ## Markdown gaps

            Above the rule

            ---

            1. First step, long enough that it has to wrap onto a second line to show the hanging indent
            2. Second step
               - nested bullet under two
            10. Tenth step

            - [ ] open task
            - [x] finished task

            > A quote with **bold** text that is long enough to wrap onto a second line of the pane.
            > - and a list inside it

            ###### Tiny heading

            ~~~sh
            echo tilde fence
            ~~~
            """
            content = AnyView(MarkdownText(text: md).padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).dashyControls().background(.background))
        case "chatcode":
            // A reply in an agent's thread: a highlighted code block with its language label, a plain one, and
            // inline-code paths (the real ones, under the repo the snapshot runs in, are links; the made-up one isn't).
            size = NSSize(width: 520, height: 480)
            let a = Fixtures.tabs()
            a.record.cwd = FileManager.default.currentDirectoryPath
            let md = """
            The fix is in `Sources/DashyApp/Views/CopyActions.swift:46` and the parser in `Sources/DashyCore/Store/PathRef.swift#L20`; `Sources/Nope.swift:3` doesn't exist and `1.2.3` is a version.

            ```swift
            struct Point: Equatable {
                var x = 0, y = 0
                // Distance from the origin.
                func length() -> Double { (Double(x * x + y * y)).squareRoot() }
            }
            ```

            ```
            plain output, no language
            ```
            """
            content = AnyView(MarkdownText(text: md).environment(\.viewerAgent, a).environment(model)
                .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).dashyControls().background(.background))
        case "inline-widget":
            // A `widget_show` call in the thread, drawn from its input; a failed parse falls back to the plain tool row.
            size = NSSize(width: 420, height: 560)
            let a = Fixtures.tabs()
            let blocks: JSONValue = [
                ["type": "stats", "items": [["text": "passed", "value": "41", "tone": "ok"], ["text": "failed", "value": "2", "tone": "error"], ["text": "skipped", "value": "3"]]],
                ["type": "steps", "items": [["text": "build", "state": "done"], ["text": "unit", "state": "failed", "note": "2 failures"], ["text": "e2e", "state": "todo"]]],
                ["type": "table", "columns": ["test", "result"], "rows": [["TestRefresh", "fail"], ["TestExpiry", "fail"]]],
                ["type": "checklist", "items": [["text": "read-only here", "done": false], ["text": "ticks do nothing", "done": true]]],
                ["type": "callout", "text": "Two tests need a look", "tone": "warn", "buttons": [["label": "Fix them", "action": "fix the failing tests", "primary": true]]],
            ]
            func call(_ id: String, _ input: JSONValue) -> ToolCallState {
                var f = ToolCallFields(toolCallId: id, rawInput: input)
                f._meta = ["claudeCode": ["toolName": "mcp__dashy__widget_show"]]
                var t = ToolCallState(id: id, title: "widget_show", status: .completed)
                t.merge(f)
                return t
            }
            let shown = call("w1", ["title": "Test run", "blocks": blocks])
            let broken = call("w2", ["blocks": [["type": "nope"]]])
            content = AnyView(VStack(alignment: .leading, spacing: 10) {
                ToolCallView(agent: a, tool: shown)
                ToolCallView(agent: a, tool: broken)
            }
            .environment(model).padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).dashyControls().background(.background))
        case "voice":
            size = NSSize(width: 760, height: 560)
            content = AnyView(VoicePage().environment(model).dashyControls().background(.background))
        case "settings", "settings-defaults", "settings-context", "settings-env", "settings-ai", "settings-links", "settings-appearance",
             "settings-search", "settings-nav", "settings-voice", "settings-providers":
            // The Settings window (grouped sidebar, rows with help). `settings-search` has "cache" typed; the page
            // scenes start with every More and Show me open, `settings-nav` shows a page as it is at rest.
            size = NSSize(width: 860, height: 640)
            model.store.settings.defaultMode = "plan"
            model.store.settings.idleCompactionMinTokens = 200_000
            model.store.settings.projectRoots = ["~/dev", "~/workspaces"]
            let pages: [String: SettingsPage] = ["settings-defaults": .defaults, "settings-context": .context, "settings-env": .environment,
                                                  "settings-ai": .ai, "settings-links": .links, "settings-appearance": .appearance,
                                                  "settings-voice": .voice, "settings-nav": .defaults, "settings-providers": .providers]
            if scene == "settings-providers" || scene == "settings-defaults" {
                model.store.settings.providerConfigs = [
                    ProviderConfig(id: .opencode, kind: .opencode, enabled: true),
                    ProviderConfig(id: "custom-gemini", kind: .custom, name: "Gemini", command: "gemini", arguments: ["--experimental-acp"], enabled: true),
                ]
            }
            var view = SettingsView()
            view.startPage = pages[scene] ?? (scene == "settings" ? .context : nil)
            view.startQuery = scene == "settings-search" ? "cache" : ""
            view.openAll = !["settings", "settings-nav", "settings-search"].contains(scene)
            content = AnyView(view.environment(model).dashyControls().background(.background))
        case "settings-shortcuts":
            // Settings → Shortcuts with one conflict (Find note moved onto ⌘F), one unassigned key and one rebind.
            size = NSSize(width: 640, height: 1700)
            ShortcutStore.shared.previewOverrides([
                Shortcut.findNote.rawValue: KeyChord(key: "f", flags: KeyChord.command),
                Shortcut.readAloud.rawValue: KeyChord(key: "", flags: 0),
                Shortcut.nextMatch.rawValue: KeyChord(key: "n", flags: KeyChord.command | KeyChord.option),
                ContextKey.nextFile.rawValue: KeyChord(key: "j", flags: 0),  // clashes with line down, in Review only
            ])
            content = AnyView(ShortcutsPage().environment(model).dashyControls().background(.background))
        case "settings-remote":
            // Settings → Remote with "iroh only" on (remote off, so no live addresses), and Agents → Project roots
            // with a second root and a missing one.
            size = NSSize(width: 760, height: 1300)
            model.store.settings.remoteIrohOnly = true
            model.store.settings.projectRoots = ["~/dev", "~/workspaces", "/Volumes/gone/repos"]
            let devices = RemoteDevices(url: nil)
            devices.setShell(id: devices.addForPreview(name: "Pixel 9").id, enabled: true)
            _ = devices.addForPreview(name: "Galaxy S25")
            let host = RemoteHost(store: model.store, devices: devices)
            content = AnyView(VStack(spacing: 0) {
                RemotePage(host: host).frame(height: 560)
                ScrollView { SettingsGroup("Folders") { ProjectRootsRow() }.padding(20) }
            }.environment(model).dashyControls().background(.background))
        case "settings-health", "settings-health-problem":
            // Settings → Health: calm (optional open, a few allowed) or with a signed-out claude and an unreadable root.
            size = NSSize(width: 600, height: 1380)
            var snap = HealthSnapshot()
            snap.nodePath = "/opt/homebrew/bin/node"
            snap.adapterPath = "/Users/you/Library/Application Support/dashy/adapter/node_modules/.bin/claude-agent-acp"
            snap.adapterVersion = "0.94.0"
            snap.claudePath = "/Users/you/.local/bin/claude"
            snap.claudeSignedIn = scene != "settings-health-problem"
            snap.hasJJ = true; snap.hasGit = true
            snap.roots = [(NSHomeDirectory() + "/dev", .ok),
                          (NSHomeDirectory() + "/Documents/work", scene == "settings-health-problem" ? .cannotRead : .ok)]
            snap.permissions = [.notifications: .allowed, .calendar: .notAsked, .reminders: .notAsked, .contacts: .denied,
                                .photos: .notAsked, .accessibility: .notAsked, .screenRecording: .notAsked,
                                .fullDiskAccess: .denied, .appleIntelligence: .allowed]
            snap.automation = [AutomationTarget(name: "Finder", bundleID: "com.apple.finder", state: .allowed, running: true),
                               AutomationTarget(name: "System Events", bundleID: "com.apple.systemevents", state: .unknown, running: false)]
            snap.remoteOn = true
            model.health.load(fixture: snap)
            model.health.automationOpen = true
            content = AnyView(HealthPage(startOpen: true).environment(model).dashyControls().background(.background))
        case "settings-debugging":
            // Settings → Debugging with a recorded freeze.
            size = NSSize(width: 640, height: 380)
            content = AnyView(DebuggingPage(fixedFreeze: HangWatchdog.Freeze(
                date: Date(timeIntervalSince1970: 1_796_028_077), seconds: 2.6, file: "hang-2026-11-30T08-11-17Z.txt",
                top: "closure #1 in EntryView.copyButton.getter")).environment(model).dashyControls().background(.background))
        case "question":
            let q = Fixtures.telemetryQuestion()
            model.store.load(fixtures: [q] + model.store.agents)
            model.store.selectedId = q.id
        case "plan":
            model.store.selectedId = model.store.agents.first { $0.title.contains("ADX") }?.id
        case "pendingedit":
            // A permission card for a 58-line write that isn't applied yet: 30 lines and a "Show all" expander.
            let r = Fixtures.record("Add a retry helper", project: "api-server", ago: 1, cost: 0.2)
            let s = AgentSession.fixture(record: r, updates: [], prompts: ["Add a retry helper with backoff."], working: true)
            let path = "\(r.cwd)/internal/retry/retry.go"
            s.addFixturePending(.permission(RequestPermissionRequest(
                sessionId: "s", toolCall: ToolCallFields(toolCallId: "w1", title: "Write retry.go", kind: .edit, content: [
                    .diff(path: path, oldText: nil, newText: (1...58).map { "// line \($0)" }.joined(separator: "\n")),
                ]),
                options: [PermissionOption(optionId: "allow", name: "Allow once", kind: .allowOnce),
                          PermissionOption(optionId: "reject", name: "Deny", kind: .rejectOnce)])), toolCallId: "w1")
            model.store.load(fixtures: [s] + model.store.agents)
            model.store.selectedId = s.id
        case "longcommand", "urlrequest":
            // longcommand: a permission for a long multi-statement command (8 lines, then "Show full command").
            // urlrequest: an MCP URL request, with its link shown, above the same permission.
            let r = Fixtures.record("Rebuild the search index", project: "api-server", ago: 1, cost: 0.3)
            let s = AgentSession.fixture(record: r, updates: [], prompts: ["Rebuild the search index and check it."], working: true)
            if scene == "urlrequest" {
                s.addFixturePending(.url(message: "Sign in to Linear to continue", url: "https://linear.app/oauth/authorize?client_id=dashy&scope=read,write&state=8f2c1a"))
            }
            let cmd = (1...14).map { "echo step \($0) && ./scripts/reindex.sh --shard \($0) --verbose" }.joined(separator: " && ")
            s.addFixturePending(.permission(RequestPermissionRequest(
                sessionId: "s", toolCall: ToolCallFields(toolCallId: "c1", title: "Run reindex", kind: .execute,
                                                         rawInput: ["command": .string(cmd)]),
                options: [PermissionOption(optionId: "allow", name: "Yes", kind: .allowOnce),
                          PermissionOption(optionId: "always", name: "Yes, and don't ask again for ./scripts/reindex.sh commands in api-server", kind: .allowAlways),
                          PermissionOption(optionId: "reject", name: "No, and tell Claude what to do differently", kind: .rejectOnce)])), toolCallId: "c1")
            model.store.load(fixtures: [s] + model.store.agents)
            model.store.selectedId = s.id
        case "empty", "welcome":
            // empty is the plain empty state (welcome dismissed); welcome is a fresh install's first screen.
            model.store.load(fixtures: [])
            model.store.selectedId = nil
            model.store.settings.welcomeDismissed = scene == "empty" ? true : nil
        case "switcher", "switcher-message":
            model.openSwitcher()
            if scene == "switcher-message", let a = model.switcherAgentRows.first {
                model.switcherCursor = "agent:\(a.id)"
                model.lockSwitcherTarget()
                model.drafts[a.id] = "Also bump the retry limit to 5"
            }
        case "palette", "palette-query", "palette-confirm", "palette-filter":
            model.openPalette()
            if scene == "palette-filter" {
                // Filter rows for a query: State, Project and Tag, the one in use marked, and Clear filters.
                model.overviewProject = model.store.agents.first?.record.projectPath
                model.paletteQuery = "filter"
            } else if scene != "palette" { model.paletteQuery = scene == "palette-query" ? "note" : "restart" }
            if scene == "palette-confirm" { model.paletteConfirm = "agent-restart" }
        case "quickstart":
            model.openQuickStart()
        case "switcher-notes":
            model.openSwitcher(query: "plan")
        case "switcher-question":
            // An agent waiting on a question: its options and a text field, answered from the preview.
            let q = Fixtures.telemetryQuestion()
            model.store.load(fixtures: [q] + model.store.agents)
            model.store.selectedId = q.id
            model.openSwitcher()
            model.switcherCursor = "agent:\(q.id)"
        case "switcher-note":
            // A note row: the note itself, editable in the preview.
            let id = model.notes.create()
            model.notes.update(id, text: "# ADX sizing notes\n- E16 -> E8 saves about $4.1k/mo\n- cold cache: events_raw, events_agg\n- rollback gate: p95 ingest latency > 8 s for 10 min\n- [ ] check retention on events_agg\n")
            model.openSwitcher(query: "sizing")
        case "switcher-setting", "switcher-setting-choice":
            // A setting row: its explanation and the control that changes it in place.
            model.openSwitcher(query: scene == "switcher-setting" ? "focus mode" : "quick agent")
        case "switcher-start":
            model.openSwitcher(query: "fix the stale badge on cards")
        case "quickstart-card":
            model.addQuickStartDemo(text: "review https://github.com/meain/dashy/pull/42",
                                    plan: QuickStartPlan(projectPath: NSHomeDirectory() + "/dev/src/dashy", model: "opus", effort: "high",
                                                         isolation: .jjWorkspace,
                                                         context: "PR +420/−12 across 9 files on branch quick-start. Mostly Swift."),
                                    secondsLeft: 8)
        case "quickstart-later":
            // The helper read "tomorrow morning": the card saves a planned agent for then instead of starting one.
            model.addQuickStartDemo(text: "re-check PR #482 tomorrow morning",
                                    plan: QuickStartPlan(projectPath: NSHomeDirectory() + "/dev/src/dashy", model: "sonnet",
                                                         isolation: .jjWorkspace, startAt: SnoozeUntil.tomorrow()),
                                    secondsLeft: 8)
        case "quickstart-link":
            // What a `dashy://quick` link does: the panel, filled in, with a note, waiting for ↩ or ⌘↩.
            model.handleLink(URL(string: "dashy://quick?prompt=Review%20the%20PR%20locally%3A%20https%3A%2F%2Fgithub.com%2Facme%2Fapi%2Fpull%2F123%20%28a%20PR%20URL%29.%20Read-only%3A%20don%27t%20edit%20the%20code%20and%20don%27t%20post%20comments%20anywhere.")!)
        case "settings-chat":
            // What the ⓘ beside "Chat rail" in Settings → Appearance opens (a popover, so drawn here on its own).
            size = NSSize(width: 330, height: 250)
            content = AnyView(ChatRailPreview(on: true).padding(14).background(Palette.card).dashyControls())
        case "icons":
            size = NSSize(width: 800, height: 420)
            content = AnyView(IconGallery())
        case "menubar", "menubar-compose", "menubar-search", "menubar-more":
            size = NSSize(width: 380, height: 680)
            if scene == "menubar-more" {
                // More agents than the popover lists: the "+N more" row at the end.
                let extra = (1...8).map { AgentSession(record: Fixtures.record("Quiet agent \($0)", project: "dashy", ago: Double(3600 * $0), cost: 0.1)) }
                model.store.load(fixtures: model.store.agents + extra)
            }
            if scene == "menubar-compose", let a = model.menuAgents.first {
                model.menuComposeTarget = a.id
                model.drafts[a.id] = "Also bump the retry limit to 5"
            }
            if scene == "menubar-search" { model.menuQuery = "a" }
            content = AnyView(MenuBarContent().environment(model).frame(width: 380))
        default:
            break
        }

        let window = OffscreenWindow(size: size,
                                     styleMask: scene == "menubar" ? [.borderless] : [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView])
        window.appearance = NSAppearance(named: .aqua)
        let host = NSHostingView(rootView: content.frame(width: size.width, height: size.height))
        window.contentView = host
        window.setFrame(NSRect(origin: NSPoint(x: -4000, y: -4000), size: size), display: true)
        window.orderFrontRegardless()

        // Let SwiftUI lay out, run onAppear/task (VCS loads) and settle animations.
        let until = Date().addingTimeInterval(["review", "review-multi", "review-fold", "review-find", "review-cursor", "review-status", "files", "files-peek", "filepopup", "filepopup-expanded", "filepopup-share", "terminal", "chatcode"].contains(scene) ? 4 : 1.5)
        while Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

        let view = window.contentView?.superview ?? host
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            FileHandle.standardError.write(Data("snapshot: no bitmap\n".utf8))
            exit(1)
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
        do {
            try png.write(to: URL(fileURLWithPath: output))
            print(output)
        } catch {
            FileHandle.standardError.write(Data("snapshot: \(error)\n".utf8))
            exit(1)
        }
        exit(0)
    }
}

/// The `icons` scene: every icon size and colour role, each in its outlined frame, so differences in footprint and grey show.
struct IconGallery: View {
    private let symbols = ["plusminus", "terminal", "arrow.up.forward.app", "pin", "sidebar.right", "doc.on.doc", "trash", "xmark", "plus",
                           "chevron.down", "arrow.clockwise", "checkmark.circle", "envelope.open", "envelope", "paperclip", "star", "magnifyingglass",
                           "square.and.pencil", "folder", "clock"]

    private func row(_ title: String, size: IconSize, role: IconRole = .muted) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Typo.ui(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ForEach(symbols, id: \.self) { s in
                    Icon(s, size: size, role: role)
                        .overlay(Rectangle().strokeBorder(Color.blue.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [2, 2])))
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            row("regular 12pt in 22 (header, Board, Review toolbars)", size: .regular)
            row("small 11pt in 16 (find bars, tabs, widgets)", size: .small)
            row("large 14pt in 28", size: .large)
            row("faint (inside fields)", size: .small, role: .faint)
            row("active (toggled on)", size: .regular, role: .active)
            row("danger", size: .regular, role: .danger)
            Text("Dashed boxes are the fixed frames.").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.card)
    }
}


/// Snapshot only: starts a share for `path` and shows its popover.
private struct SharePreview: View {
    let share: FileShare
    let path: String
    var body: some View {
        FileSharePopover(share: share, path: path, onDone: {})
            .task { await share.share(path: path) }
    }
}
