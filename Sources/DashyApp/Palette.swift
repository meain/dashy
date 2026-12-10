import AppKit
import DashyCore

/// One row of the ⇧⌘P palette: a command, a note to open or an agent to go to.
struct PaletteItem: Identifiable {
    enum Kind { case command, note, agent }
    let id: String
    var kind: Kind
    var title: String
    var group: String
    var detail = ""
    /// The key binding, as shown in the menu and the Shortcuts page.
    var chord = ""
    var keywords = ""
    /// Needs a second ↩ in the palette.
    var destructive = false
    var run: @MainActor () -> Void
}

extension AppModel {
    static let paletteRecentKey = "paletteRecent"
    static let paletteRecentLimit = 4
    static let paletteNoteLimit = 4
    static let paletteAgentLimit = 3
    /// The row the "new note titled …" chord (⌘↩) stands for.
    static let paletteNewTitledNote = "new-note-titled"

    private var paletteRecent: [String] { UserDefaults.standard.stringArray(forKey: Self.paletteRecentKey) ?? [] }

    // MARK: Open and close

    func togglePalette() {
        if paletteOpen { closePalette(restoreFocus: true) } else { openPalette() }
    }

    func openPalette() {
        // Sheets own the keyboard while they are up.
        guard !paletteOpen, !switcherOpen, imageViewer == nil, !showNewAgent, NSApp.keyWindow?.attachedSheet == nil else { return }
        paletteReturnFocus = NSApp.keyWindow?.firstResponder
        paletteQuery = ""
        paletteCursor = nil
        paletteConfirm = nil
        paletteOpen = true
        paletteFocusToken += 1
    }

    func closePalette(restoreFocus: Bool) {
        guard paletteOpen else { return }
        paletteOpen = false
        let back = paletteReturnFocus
        paletteReturnFocus = nil
        guard restoreFocus else { return }
        DispatchQueue.main.async { [self] in
            if let back, let w = NSApp.keyWindow, back.acceptsFirstResponder { w.makeFirstResponder(back) } else if expandedId == nil { overviewFocusToken += 1 }
        }
    }

    // MARK: Rows

    /// What the palette lists. With nothing typed: recent commands, recent notes and agents, then every command
    /// with the groups for where you are first. With a query: matching commands (best first, kept in their groups),
    /// then notes and agents that match.
    func paletteRows() -> [PaletteItem] {
        let words = paletteQuery.lowercased().split(separator: " ").map(String.init)
        let commands = paletteCommands() + paletteFilterCommands(words: words)
        var out: [PaletteItem] = []

        if words.isEmpty {
            var shown: Set<String> = []
            for id in paletteRecent {
                guard out.count < Self.paletteRecentLimit, let c = commands.first(where: { $0.id == id }) else { continue }
                var r = c
                r.group = "Recent"
                out.append(r)
                shown.insert(id)
            }
            out += paletteNotes(for: "")
            out += paletteAgents(for: "")
            let context = paletteContextGroup
            let rest = commands.filter { !shown.contains($0.id) }
            out += Self.grouped(rest, first: context)
            return out
        }

        let scored = commands.enumerated().compactMap { i, c in Self.paletteScore(c, words: words).map { (c, $0, i) } }
        let matched = scored.sorted { ($0.1, $0.2) < ($1.1, $1.2) }.map(\.0)
        out += Self.grouped(matched, first: nil)
        out += paletteNotes(for: paletteQuery)
        out += paletteAgents(for: paletteQuery)
        out.append(PaletteItem(id: Self.paletteNewTitledNote, kind: .command, title: "New note titled “\(paletteQuery.trimmingCharacters(in: .whitespaces))”",
                               group: "Create", chord: "⌘↩") { [self] in newNote(titled: paletteQuery, open: true) })
        return out
    }

    /// The group that leads: the one for what the caret was in when the palette opened.
    private var paletteContextGroup: String? {
        if paletteReturnFocus is NotesTextView { return "Notes" }
        return activeAgent == nil ? nil : "Agent"
    }

    /// Items in the order their groups first appear, the group `first` ahead of the rest.
    private static func grouped(_ items: [PaletteItem], first: String?) -> [PaletteItem] {
        var order: [String] = []
        for i in items where !order.contains(i.group) { order.append(i.group) }
        if let first, let at = order.firstIndex(where: { $0.hasPrefix(first) }) { order.insert(order.remove(at: at), at: 0) }
        return order.flatMap { g in items.filter { $0.group == g } }
    }

    /// Every word has to appear: at the start of the title scores best, then a word start, the title, then the keywords.
    private static func paletteScore(_ item: PaletteItem, words: [String]) -> Int? {
        let title = item.title.lowercased()
        let titleWords = title.split(separator: " ")
        let other = (item.group + " " + item.keywords).lowercased()
        var score = 0
        for w in words {
            if title.hasPrefix(w) { score += 0 }
            else if titleWords.contains(where: { $0.hasPrefix(w) }) { score += 1 }
            else if title.contains(w) { score += 2 }
            else if other.contains(w) { score += 4 }
            else { return nil }
        }
        return score
    }

    private func paletteNotes(for query: String) -> [PaletteItem] {
        notes.search(query).prefix(Self.paletteNoteLimit).map { hit in
            let id = hit.note.id
            return PaletteItem(id: "note:\(id)", kind: .note, title: "Open note: \(hit.note.title)", group: "Open",
                               detail: query.isEmpty ? "" : hit.snippet) { [self] in
                if notesOpen { selectNote(id) } else { openNotes(selecting: id) }
            }
        }
    }

    private func paletteAgents(for query: String) -> [PaletteItem] {
        let ranked = query.isEmpty ? switcherAgentRows : rankedAgents(matching: query)
        return ranked.prefix(Self.paletteAgentLimit).map { a in
            PaletteItem(id: "agent:\(a.id)", kind: .agent, title: "Go to “\(a.title)”", group: "Agents",
                        detail: a.isReplaying ? "" : a.isWorking ? a.activityLine : (a.lastAgentSnippet ?? "")) { [self] in focus(a) }
        }
    }

    // MARK: Cursor and commit

    func palettePick(_ rows: [PaletteItem]) -> PaletteItem? {
        rows.first { $0.id == paletteCursor } ?? rows.first
    }

    func movePaletteCursor(_ delta: Int) {
        let rows = paletteRows()
        guard !rows.isEmpty else { return }
        let i = rows.firstIndex { $0.id == paletteCursor } ?? 0
        paletteCursor = rows[min(rows.count - 1, max(0, i + delta))].id
        paletteConfirm = nil
    }

    /// ↩ runs the highlighted row (a destructive one asks once more); ⌘↩ makes a note titled with the query.
    func commitPalette(newNote: Bool = false) {
        let rows = paletteRows()
        let item: PaletteItem?
        if newNote {
            item = paletteQuery.trimmingCharacters(in: .whitespaces).isEmpty ? nil : rows.first { $0.id == Self.paletteNewTitledNote }
        } else {
            item = palettePick(rows)
        }
        guard let item else { if !newNote { closePalette(restoreFocus: true) }; return }
        if item.destructive, paletteConfirm != item.id {
            paletteConfirm = item.id
            return
        }
        if item.kind == .command, item.id != Self.paletteNewTitledNote {
            let recent = ([item.id] + paletteRecent.filter { $0 != item.id }).prefix(Self.paletteRecentLimit * 2)
            UserDefaults.standard.set(Array(recent), forKey: Self.paletteRecentKey)
        }
        // Rows that put the caret somewhere themselves (a note's editor, an agent's composer) must not have the old
        // focus restored on top of that: the restore lands after their focus request and wins.
        let movesFocus = item.kind != .command || ["new-note", Self.paletteNewTitledNote, "toggle-notes", "go-agent", "focus-message"].contains(item.id)
        closePalette(restoreFocus: !movesFocus)
        DispatchQueue.main.async { item.run() }
    }

    func openSettings(page: SettingsPage? = nil) {
        settingsPageRequest = page
        // Already in the app, so no `bringToFront()` (that reopens the app through LaunchServices, for the menu bar popover).
        NSApp.activate()
        // Press the app menu's Settings… (⌘,), as a click would: sending `showSettingsWindow:` down the responder
        // chain finds no target from here and silently does nothing.
        if let item = Self.settingsMenuItem(), let menu = item.menu {
            menu.performActionForItem(at: menu.index(of: item))
        } else if !NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) {
            showNotice("Couldn't open Settings")
        }
        // Over the main window even when the Settings window already existed behind it.
        DispatchQueue.main.async {
            NSApp.windows.first { $0.identifier?.rawValue.lowercased().contains("settings") == true && $0.isVisible }?.makeKeyAndOrderFront(nil)
        }
    }

    /// The ⌘, item of the app menu.
    private static func settingsMenuItem() -> NSMenuItem? {
        func find(_ menu: NSMenu) -> NSMenuItem? {
            for item in menu.items {
                if item.keyEquivalent == ",", item.keyEquivalentModifierMask.contains(.command) { return item }
                if let sub = item.submenu, let hit = find(sub) { return hit }
            }
            return nil
        }
        return NSApp.mainMenu.flatMap(find)
    }

    // MARK: Commands

    /// Every action in the app that can run from here, with its key binding. Disabled ones are left out, and
    /// titles follow state ("Hide terminal" / "Show terminal"). Keep the chords in step with `DashyCommands`.
    func paletteCommands() -> [PaletteItem] {
        var out: [PaletteItem] = []
        func add(_ id: String, _ title: String, _ group: String, _ chord: String = "", keywords: String = "",
                 destructive: Bool = false, _ run: @escaping @MainActor () -> Void)
        {
            out.append(PaletteItem(id: id, kind: .command, title: title, group: group, chord: chord, keywords: keywords,
                                   destructive: destructive, run: run))
        }

        let allFocus = store.settings.focusAll == true
        add("focus-all", allFocus ? "Leave focus mode for all agents" : "Focus mode for all agents", "Agents", keywords: "quiet tools hide chat global everything") { [self] in store.setFocusAll(!allFocus) }

        let a = activeAgent
        if let a {
            let g = "Agent “\(a.title.count > 28 ? String(a.title.prefix(27)) + "…" : a.title)”"
            add("agent-archive", a.isWorking ? "Archive when its turn ends" : "Archive agent", g, "⌘W", keywords: "close remove done") { [self] in requestArchive(a) }
            if canUndoArchive { add("undo-archive", "Undo archive", g, "⇧⌘W", keywords: "restore") { [self] in undoLastArchive() } }
            let pinned = a.record.isPinned
            add("agent-pin", pinned ? "Unpin agent" : "Pin agent", g, keywords: "keep top") { [self] in store.setPinned(a.id, !pinned) }
            let focus = a.record.isFocus
            add("agent-focus", focus ? "Leave focus mode" : "Focus mode (conversation only)", g, keywords: "quiet tools hide chat") { [self] in store.setFocus(a.id, !focus) }
            let marked = a.record.isBookmarked
            add("agent-bookmark", marked ? "Remove bookmark" : "Bookmark agent", g, "⇧⌘B", keywords: "star save") { [self] in store.setBookmarked(a.id, !marked) }
            if a.record.plannedPrompt != nil, a.status != .ready {
                add("start-at", "Start at…", g, keywords: "later schedule planned time") { [self] in snoozingId = a.id }
                if a.record.plannedStartAt != nil {
                    add("start-at-cancel", "Cancel start time", g, keywords: "later planned") { [self] in store.clearStartTime(a) }
                }
            } else if a.record.isSnoozed {
                add("agent-wake", "Wake agent", g, keywords: "unsnooze") { [self] in store.unsnooze(a.id) }
            } else {
                add("snooze-message", "Snooze until next message", g, keywords: "hide later") { [self] in store.snooze(a.id, until: .nextMessage) }
                add("snooze-done", "Snooze until done", g, keywords: "hide later finish") { [self] in store.snooze(a.id, until: .done) }
                add("snooze-tomorrow", "Snooze until tomorrow", g, keywords: "hide later") { [self] in store.snooze(a.id, until: .date(SnoozeUntil.tomorrow())) }
                add("snooze-monday", "Snooze until Monday", g, keywords: "hide later week") { [self] in store.snooze(a.id, until: .date(SnoozeUntil.nextMonday())) }
                add("snooze-custom", "Snooze until…", g, keywords: "hide later pick time") { [self] in snoozingId = a.id }
            }
            add("agent-tag", "Tag agent…", g, keywords: "label") { [self] in taggingId = a.id }
            add("agent-fork", "Fork to new card", g, keywords: "fork agent copy branch") { [self] in fork(a) }
            if !a.isSubagent, a.record.plannedPrompt == nil, a.canBranchAtEnd {
                add("agent-version", "New version from here", g, keywords: "fork rewind branch versions") { [self] in branchAtEnd(a) }
            }
            add("agent-restart", "Restart agent", g, keywords: "reconnect reload", destructive: true) { [self] in store.restart(a) }
            if a.isWorking { add("agent-cancel", "Cancel turn", g, "⌘.", keywords: "stop interrupt") { a.cancel() } }
            add("focus-message", "Focus message box", g, "⌘L", keywords: "composer type reply") { [self] in
                overviewPaneOpen = true
                reviewPaneOpen = true
                composerFocusToken += 1
            }
            add("find-chat", "Find in chat", g, Shortcut.findChat.label, keywords: "search") { [self] in findToken += 1 }
            add("copy-reply", "Copy last reply", g, Shortcut.copyReply.label, keywords: "clipboard") { [self] in copyLastReply() }
            add("read-aloud", narrator.isActive ? "Stop reading" : "Read last reply aloud", g, Shortcut.readAloud.label, keywords: "speak listen voice") { [self] in listenToLastReply() }
            add("open-terminal-app", "Open in Terminal app", g, keywords: "ghostty shell cwd") { [self] in openInTerminalApp(a) }
            add("open-log", logFile(a).isSession ? "Open session log" : "Open adapter log", g, keywords: "transcript jsonl stderr") { [self] in openLog(a) }
            let reviewing = reviewOpen && expandedId == a.id
            add("toggle-review", reviewing ? "Hide review" : "Show review", g, Shortcut.review.label, keywords: "diff changes commits") { [self] in toggleReview() }
            add("toggle-terminal", terminalOpen.contains(a.id) ? "Hide terminal" : "Show terminal", g, Shortcut.terminal.label, keywords: "shell") { [self] in toggleTerminal(a) }
        }

        add("tab-agents", "Show Agents", "Go to", Shortcut.tabAgents.label, keywords: "overview tab") { [self] in showTab(.agents) }
        if !store.snoozed.isEmpty { add("tab-later", "Show Later", "Go to", Shortcut.tabSnoozed.label, keywords: "tab hidden snoozed planned") { [self] in showLater() } }
        add("tab-bookmarks", "Show Bookmarks", "Go to", Shortcut.tabBookmarks.label, keywords: "tab starred") { [self] in showTab(.bookmarks) }
        add("tab-schedules", "Show Schedules", "Go to", Shortcut.tabSchedules.label, keywords: "tab cron timer") { [self] in showTab(.schedules) }
        add("tab-archived", "Show Archived", "Go to", Shortcut.tabArchived.label, keywords: "tab closed old") { [self] in showTab(.archived) }
        add("tab-board", "Show Board", "Go to", Shortcut.tabBoard.label, keywords: "tab messages inbox") { [self] in showTab(.board) }
        if expandedId != nil { add("back-overview", "Back to Overview", "Go to", "⎋", keywords: "collapse grid") { [self] in collapse() } }
        add("next-needing", "Next agent needing you or finished", "Go to", Shortcut.nextNeeding.label, keywords: "waiting attention finished done unread") { [self] in jumpToNextNeedingYou() }
        if !unreadAgents.isEmpty {
            add("next-finished", "Next finished agent", "Go to", keywords: "done unread completed read") { [self] in jumpToNextFinished() }
        }
        add("go-agent", "Go to agent…", "Go to", Shortcut.goToAgent.label, keywords: "switch find message") { [self] in openSwitcher() }
        add("agent-back", "Previous agent", "Go to", Shortcut.historyBack.label, keywords: "history back") { [self] in goBack() }
        add("agent-forward", "Next agent in history", "Go to", Shortcut.historyForward.label, keywords: "history forward") { [self] in goForward() }
        add("card-next", "Next card", "Go to", Shortcut.nextCard.label, keywords: "agent") { [self] in stepCard(1) }
        add("card-previous", "Previous card", "Go to", Shortcut.previousCard.label, keywords: "agent") { [self] in stepCard(-1) }
        for s in store.schedules {
            add("schedule-open:\(s.id)", "Open schedule: \(s.name)", "Schedules", keywords: "edit \(s.spec)") { [self] in showSchedule(s.id) }
            add("schedule-run:\(s.id)", "Run schedule now: \(s.name)", "Schedules", keywords: "start trigger") { [self] in
                Task { _ = await store.runSchedule(s.id, force: true) }
            }
        }

        add("new-agent", "New agent…", "Create", Shortcut.newAgent.label, keywords: "start session") { [self] in showNewAgent = true }
        add("take-tour", "Take the tour", "Help", keywords: "welcome guide learn intro tutorial onboarding") { [self] in startTour() }
        add("quick-agent", "Start an agent…", "Create", Shortcut.goToAgent.label, keywords: "quick ask start helper task") { [self] in openQuickStart() }
        add("new-note", "New note", "Create", Shortcut.newNote.label, keywords: "jot write") { [self] in newNote(open: true) }

        add("toggle-notes", notesOpen ? "Hide notes" : "Show notes", "Notes", Shortcut.notes.label, keywords: "drawer") { [self] in toggleNotes() }
        // The notes-only picker (title and text, `lang:` and `state:` filters). No key: ⌘P is ⌘K, which finds notes by title.
        add("find-note", "Find note with filters…", "Notes", keywords: "search open picker lang state text") { [self] in
            if !notesOpen { toggleNotes() }
            if !notesSwitcherOpen { toggleNotesSwitcher() }
        }
        if notesOpen {
            if let id = selectedNoteId {
                add("note-archive", "Archive note (close tab)", "Notes", "⌘W", keywords: "close") { [self] in closeCurrentNoteTab() }
                add("note-delete", "Delete note", "Notes", keywords: "remove trash", destructive: true) { [self] in deleteNote(id) }
            }
            add("note-preview", notesPreview ? "Hide markdown preview" : "Preview markdown", "Notes", "⌥⌘P", keywords: "render") { [self] in notesPreview.toggle() }
            add("note-language", "Set note language…", "Notes", "⌥⌘L", keywords: "syntax type") { [self] in notesLanguageOpen.toggle() }
        }

        let paneOpen = reviewOpen ? reviewPaneOpen : overviewPaneOpen
        add("toggle-chat-pane", paneOpen ? "Hide chat pane" : "Show chat pane", "View", Shortcut.sidePane.label, keywords: "side pane sidebar") { [self] in
            if reviewOpen { reviewPaneOpen.toggle() } else { overviewPaneOpen.toggle() }
        }
        add("filter", "Filter agents", "View", Shortcut.filter.label, keywords: "search grid") { [self] in collapse(); filterFocusToken += 1 }
        add("text-bigger", "Bigger text", "View", Shortcut.biggerText.label, keywords: "font size zoom") { [self] in bumpFontSize(0.1) }
        add("text-smaller", "Smaller text", "View", Shortcut.smallerText.label, keywords: "font size zoom") { [self] in bumpFontSize(-0.1) }
        add("text-reset", "Actual size", "View", Shortcut.actualSize.label, keywords: "font size zoom reset") { [self] in setFonts(scale: 1) }
        if reviewOpen {
            add("diff-find", "Find in diff", "View", Shortcut.findDiff.label, keywords: "search review") { [self] in reviewFindToken += 1 }
            add("diff-next", "Next match in diff", "View", Shortcut.nextMatch.label, keywords: "find review") { [self] in reviewFindStep = (reviewFindStep.token + 1, 1) }
            add("diff-previous", "Previous match in diff", "View", Shortcut.previousMatch.label, keywords: "find review") { [self] in reviewFindStep = (reviewFindStep.token + 1, -1) }
        }

        add("settings", "Open Settings", "Settings", "⌘,", keywords: "preferences") { [self] in openSettings() }
        for p in SettingsPage.allCases {
            add("settings-\(p.rawValue)", "Settings: \(p.title)", "Settings", keywords: p.keywords) { [self] in openSettings(page: p) }
        }
        return out
    }

    /// Overview's State, Project, Tag and Sort menus as rows. The row for the value in use says so and picking it
    /// again clears it. A row for a filter the open tab doesn't have switches to Agents first. State, Sort and
    /// Clear are a fixed handful; Project and Tag rows are built only for a query, and only those that match it, so
    /// a long project list costs nothing until you type.
    func paletteFilterCommands(words: [String]) -> [PaletteItem] {
        var out: [PaletteItem] = []
        let g = "Filter"
        let on = "in use · ↩ clears it"
        func add(_ id: String, _ title: String, detail: String = "", keywords: String, _ run: @escaping @MainActor () -> Void) {
            let item = PaletteItem(id: id, kind: .command, title: title, group: g, detail: detail, keywords: keywords, run: run)
            out.append(item)
        }
        /// Only for a query, and only the rows it matches.
        func addIfMatching(_ id: String, _ title: String, detail: String, keywords: String, _ run: @escaping @MainActor () -> Void) {
            guard !words.isEmpty else { return }
            let item = PaletteItem(id: id, kind: .command, title: title, group: g, detail: detail, keywords: keywords, run: run)
            if Self.paletteScore(item, words: words) != nil { out.append(item) }
        }
        let mode = overviewMode

        for s in AgentStore.Group.allCases {
            let active = overviewState == s
            add("filter-state:\(s.rawValue)", "Filter: \(s.rawValue)", detail: active ? on : "", keywords: "state show only") { [self] in
                if overviewMode != .agents { showTab(.agents) }
                overviewState = active ? nil : s
            }
        }

        // The open tab's projects, or the Agents tab's where the open one has no Project pill.
        let projectMode: OverviewMode = mode == .board ? .agents : mode
        let tagMode: OverviewMode = mode == .board || mode == .schedules ? .agents : mode
        if !words.isEmpty {
            for p in overviewProjectOptions(for: projectMode) {
                let active = overviewProject == p
                let name = URL(fileURLWithPath: p).lastPathComponent
                addIfMatching("filter-project:\(p)", "Filter: Project → \(name)", detail: active ? on : (p as NSString).abbreviatingWithTildeInPath,
                              keywords: "project folder repo \(p)") { [self] in
                    if overviewMode != projectMode { showTab(projectMode) }
                    overviewProject = active ? nil : p
                }
            }
            for t in overviewTagOptions(for: tagMode) {
                let active = overviewTag == t
                addIfMatching("filter-tag:\(t)", "Filter: Tag → \(t)", detail: active ? on : "", keywords: "tag label") { [self] in
                    if overviewMode != tagMode { showTab(tagMode) }
                    overviewTag = active ? nil : t
                }
            }
        }

        let sort = overviewSort
        for s in AgentStore.Sort.allCases {
            let active = sort == s
            add("sort:\(s.rawValue)", "Sort by: \(s.rawValue)", detail: active ? (s == .manual ? "in use" : on) : "", keywords: "order arrange") { [self] in
                if overviewMode != .agents { showTab(.agents) }
                overviewSort = active ? .manual : s
            }
        }

        if overviewState != nil || overviewProject != nil || overviewTag != nil || overviewProvider != nil || overviewNearBudget || !filter.isEmpty || boardUnreadOnly {
            add("filter-clear", "Clear filters", keywords: "reset any all show everything") { [self] in clearOverviewFilters() }
        }
        return out
    }
}
