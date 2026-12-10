import DashyCore
import SwiftUI

struct OverviewView: View {
    @Environment(AppModel.self) private var model
    /// The State, Project and Tag pills live on AppModel, so `reveal` can drop the ones hiding an agent.
    private var stateFilter: AgentStore.Group? {
        get { model.overviewState }
        nonmutating set { model.overviewState = newValue }
    }
    private var project: String? {
        get { model.overviewProject }
        nonmutating set { model.overviewProject = newValue }
    }
    private var tagFilter: String? {
        get { model.overviewTag }
        nonmutating set { model.overviewTag = newValue }
    }
    private var providerFilter: ProviderID? {
        get { model.overviewProvider }
        nonmutating set { model.overviewProvider = newValue }
    }
    private var pinnedCollapsed: Bool {
        get { model.pinnedCollapsed }
        nonmutating set { model.pinnedCollapsed = newValue }
    }
    /// What the list and the highlight are, so one handler sees a change to either.
    private struct Listed: Equatable {
        var ids: [UUID]
        var cursor: UUID?
    }
    /// Lives on AppModel so ⌘J and newly created agents can move it.
    private var cursor: UUID? {
        get { model.overviewCursor }
        nonmutating set { model.overviewCursor = newValue }
    }
    @ViewState private var gridWidth: CGFloat = 1100
    /// The right pane shows a run's agent rather than its schedule.
    @ViewState private var paneAgent = false
    /// The card just clicked, so moving the highlight to it doesn't scroll the grid.
    @ViewState private var tappedId: UUID?
    /// Bookmarks: the highlight is on an archived bookmark (`model.viewedArchived`), not on an agent card, so the
    /// pane shows its transcript and the agent keys (↩, ⌫, digits) leave the agents alone.
    @ViewState private var archivedFocus = false

    private var archivedRecords: [AgentRecord] {
        let q = model.filter.trimmingCharacters(in: .whitespaces).lowercased()
        return model.store.archived
            .filter { project == nil || $0.projectPath == project }
            .filter { providerFilter == nil || $0.providerID == providerFilter }
            .filter { tagFilter == nil || $0.tag == tagFilter }
            .filter { model.overviewMode != .bookmarks || $0.isBookmarked }
            .filter { q.isEmpty || $0.title.lowercased().contains(q) || $0.projectName.lowercased().contains(q) }
            .sorted { ($0.archivedAt ?? $0.lastActivityAt) > ($1.archivedAt ?? $1.lastActivityAt) }
    }
    @FocusState private var focused: Bool

    /// Matches the adaptive grid: minimum 340pt per column, 14pt spacing.
    private var columns: Int { max(1, Int((gridWidth + 14) / (340 + 14))) }

    /// What the grid lists. Runs started by a schedule are ordinary agents, so they show here like any other;
    /// the Schedules view lists only the schedules (a schedule's runs are in its pane).
    private var agents: [AgentSession] { navigable(listing).flatMap { $0 } }

    /// The grids as the arrow keys see them, one list each: Pinned (unless folded), then either the whole rest or,
    /// under a grouped sort, each section that isn't folded. Rows are counted inside each grid.
    private func navigable(_ l: Listing) -> [[AgentSession]] {
        [pinnedCollapsed ? [] : l.pinned]
            + (l.sections.isEmpty ? [l.rest] : l.sections.filter { !model.collapsedSections.contains($0.id) }.map(\.agents))
            + [model.laterOpen ? l.later : []]
    }

    /// `later`: snoozed agents and timed planned agents, in the Later section under the Agents grid (Agents tab only).
    typealias Listing = (pinned: [AgentSession], rest: [AgentSession], sections: [AgentStore.SortSection], later: [AgentSession])

    /// Pinned agents (agents mode only) keep the manual order whatever the sort; the rest follow the sort.
    private var listing: Listing {
        // The same rules `AppModel.reveal` clears by. Only the Agents tab has a State pill.
        let filters = model.overviewFilters
        switch model.overviewMode {
        case .archived, .schedules, .board: return ([], [], [], [])
        case .bookmarks:
            return ([], model.store.bookmarkedActive.filter { filters.shows($0, stateApplies: false) }, [], [])
        case .agents:
            func shown(_ a: AgentSession) -> Bool { filters.shows(a) }
            let all = model.store.unsnoozed
            let rest = model.store.sorted(all.filter { !$0.record.isPinned }, by: sort).filter(shown)
            return (all.filter { $0.record.isPinned && shown($0) }, rest,
                    AgentStore.groups(sort) ? model.store.sections(rest, by: sort) : [],
                    model.store.snoozed.filter { filters.shows($0, stateApplies: false) })
        }
    }

    private func card(_ a: AgentSession, current: AgentSession?) -> some View {
        OverviewCard(agent: a, selected: current?.id == a.id, active: focused)
            .id(a.id)
            // One handler for both: alongside a count-2 gesture, SwiftUI holds every single
            // click back until the double-click interval has passed.
            .onTapGesture {
                // While a planned card is being edited, clicks on it belong to the editor.
                if model.editingPlannedId == a.id { return }
                if cursor != a.id { tappedId = a.id }
                cursor = a.id; paneAgent = true; focused = true
                if Self.isDoubleClick { model.focus(a) }
            }
            .contextMenu {
                if sort == .manual || a.record.isPinned {
                    Button("Move to front") { model.store.moveAgent(a.id, before: model.store.ordered.first { $0.record.isPinned == a.record.isPinned }?.id) }
                    Button("Move to end") { model.store.moveAgent(a.id, before: nil) }
                    Divider()
                }
                AgentContextMenu(agent: a)
            }
            // Only where a drop can land: under a non-manual sort only pinned cards keep their own order.
            .modifier(CardDrag(id: a.id, enabled: sort == .manual || a.record.isPinned))
            .dropDestination(for: String.self) { items, _ in
                guard sort == .manual || a.record.isPinned, let id = items.first.flatMap(UUID.init(uuidString:)),
                      model.store.agent(id)?.record.isPinned == a.record.isPinned else { return false }
                model.store.moveAgent(id, before: a.id)
                return true
            }
    }

    private func pinnedSection(pinned: [AgentSession], current: AgentSession?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { pinnedCollapsed.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: pinnedCollapsed ? "chevron.right" : "chevron.down").font(Typo.ui(size: 9, weight: .semibold))
                    SectionHeader("Pinned", trailing: "\(pinned.count)")
                }
            }
            .buttonStyle(.plain)
            if pinnedCollapsed {
                // One line: a dot per agent, so a pinned run that needs you is still visible.
                HStack(spacing: 8) {
                    ForEach(pinned) { a in
                        Button { pinnedCollapsed = false; cursor = a.id; paneAgent = true } label: {
                            HStack(spacing: 5) {
                                StateDot(state: a.state, context: nil)
                                Text(a.title).font(Typo.ui(size: 11.5)).lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 340, maximum: 520), spacing: 14)], spacing: 14) {
                    ForEach(pinned) { a in card(a, current: current) }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14).fill(Palette.need.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.need.opacity(0.25)))
        .padding(.bottom, 16)
    }

    /// A section of a grouped sort: a header with a fold chevron, then its cards, or when folded one line with a dot
    /// per agent so a group that needs you is still visible.
    private func sectionGrid(_ sec: AgentStore.SortSection, current: AgentSession?) -> some View {
        let folded = model.collapsedSections.contains(sec.id)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                if folded { model.collapsedSections.remove(sec.id) } else { model.collapsedSections.insert(sec.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: folded ? "chevron.right" : "chevron.down").font(Typo.ui(size: 9, weight: .semibold))
                    SectionHeader(sec.title, trailing: "\(sec.agents.count)")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(folded ? "Show \(sec.title)" : "Fold \(sec.title)")
            if folded {
                HStack(spacing: 8) {
                    ForEach(sec.agents) { a in
                        Button { model.collapsedSections.remove(sec.id); cursor = a.id; paneAgent = true } label: {
                            HStack(spacing: 5) {
                                StateDot(state: a.state, context: nil)
                                Text(a.title).font(Typo.ui(size: 11.5)).lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 340, maximum: 520), spacing: 14)], spacing: 14) {
                    ForEach(sec.agents) { a in card(a, current: current) }
                }
            }
        }
        .padding(.bottom, 16)
    }

    /// Snoozed agents and timed planned agents under the grid. Folded to one line (a dot, title and wake time each, so
    /// nothing is lost from sight) until opened; open, they are ordinary cards.
    private func laterSection(_ later: [AgentSession], current: AgentSession?) -> some View {
        let open = model.laterOpen
        return VStack(alignment: .leading, spacing: 8) {
            Button { model.laterOpen.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(Typo.ui(size: 9, weight: .semibold))
                    SectionHeader("Later", trailing: "\(later.count)")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(open ? "Fold Later" : "Show Later: snoozed agents and planned agents waiting for their start time")
            if open {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 340, maximum: 520), spacing: 14)], spacing: 14) {
                    ForEach(later) { a in card(a, current: current) }
                }
            } else {
                // Wraps onto as many lines as needed, so nothing is clipped; a very long title still truncates.
                FlowRow(spacing: 10) {
                    ForEach(later) { a in
                        Button { model.laterOpen = true; cursor = a.id; paneAgent = true } label: {
                            HStack(spacing: 5) {
                                StateDot(state: a.state, context: nil)
                                Text(a.title).font(Typo.ui(size: 11.5)).lineLimit(1)
                                Text(StartAtText.note(a)).font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1)
                            }
                            .frame(maxWidth: 420, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.top, 4).padding(.bottom, 16)
    }

    private var schedules: [Schedule] {
        let q = model.filter.trimmingCharacters(in: .whitespaces).lowercased()
        return model.store.schedules.filter { project == nil || $0.projectPath == project }.filter { q.isEmpty || $0.name.lowercased().contains(q) || $0.prompt.lowercased().contains(q) }
    }

    private func setMode(_ mode: AppModel.OverviewMode) {
        model.overviewMode = mode
        paneAgent = false
        archivedFocus = false
        if mode == .schedules, model.selectedScheduleId == nil { model.selectedScheduleId = model.store.schedules.first?.id }
        if mode == .board { seedBoardSelection() }
    }

    /// Keep the Board's selection on an entry that is listed.
    private func seedBoardSelection() {
        let ids = model.boardVisible.map(\.id)
        if model.selectedBoardId == nil || !ids.contains(model.selectedBoardId!) { model.selectedBoardId = ids.first }
    }

    private var sort: AgentStore.Sort {
        get { model.overviewSort }
        nonmutating set { model.overviewSort = newValue }
    }

    var body: some View {
        // Filter and sort once per render: reading the properties per card made every selection
        // re-sort the whole list once for each card.
        let listed = self.listing
        let agents = navigable(listed).flatMap { $0 }
        let current = bookmarkArchivedFocused ? nil : Self.current(in: agents, cursor: cursor)
        // Filtered and sorted once: the section, its count and the empty message each asked for it.
        let archived = model.overviewMode == .archived || model.overviewMode == .bookmarks ? archivedRecords : []
        // Archived shows its highlight always; Bookmarks only while it is on an archived card rather than an agent.
        let archivedHighlight = model.overviewMode == .archived || archivedFocus ? model.viewedArchived?.id : nil
        HStack(spacing: 0) {
        VStack(alignment: .leading, spacing: 0) {
        OverviewHeader().padding(.trailing, 22)
        HealthBanner()
        VStack(alignment: .leading, spacing: 12) {
            filters
            ScrollViewReader { proxy in
                ScrollView {
                    if model.overviewMode == .schedules { scheduleSection }
                    if model.overviewMode == .board { BoardList() }
                    if model.overviewMode != .archived, model.overviewMode != .board {
                    if !listed.pinned.isEmpty {
                        pinnedSection(pinned: listed.pinned, current: current)
                        if listed.sections.isEmpty { SectionHeader("Agents", trailing: "\(listed.rest.count)").padding(.bottom, 8) }
                    }
                    if listed.sections.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 340, maximum: 520), spacing: 14)], spacing: 14) {
                        if model.overviewMode == .agents { ForEach(model.quickStartJobs) { QuickStartCard(job: $0) } }
                        ForEach(listed.rest) { a in card(a, current: current) }
                    }
                    .padding(.bottom, 20)
                    .background(GeometryReader { g in
                        Color.clear.onAppear { gridWidth = g.size.width }.onChange(of: g.size.width) { _, w in gridWidth = w }
                    })
                    } else {
                        // A grouped sort: one grid per section under its header.
                        if !model.quickStartJobs.isEmpty {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 340, maximum: 520), spacing: 14)], spacing: 14) {
                                ForEach(model.quickStartJobs) { QuickStartCard(job: $0) }
                            }
                            .padding(.bottom, 14)
                        }
                        ForEach(listed.sections) { sec in sectionGrid(sec, current: current) }
                            .background(GeometryReader { g in
                                Color.clear.onAppear { gridWidth = g.size.width }.onChange(of: g.size.width) { _, w in gridWidth = w }
                            })
                    }
                    }
                    if model.overviewMode == .agents, !listed.later.isEmpty { laterSection(listed.later, current: current) }
                    if !archived.isEmpty {
                        HStack {
                            SectionHeader(model.overviewMode == .bookmarks ? "Archived bookmarks" : "Archived", trailing: "\(archived.count)")
                        }
                        .padding(.top, 4).padding(.bottom, 8)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 340, maximum: 520), spacing: 14)], spacing: 14) {
                            ForEach(archived) { r in
                                ArchivedCard(record: r, selected: archivedHighlight == r.id)
                                    .id(r.id)
                                    .onTapGesture {
                                        model.viewedArchived = r
                                        archivedFocus = model.overviewMode == .bookmarks
                                        focused = true
                                    }
                            }
                        }
                        .padding(.bottom, 20)
                        .background(GeometryReader { g in
                            Color.clear.onAppear { gridWidth = g.size.width }.onChange(of: g.size.width) { _, w in gridWidth = w }
                        })
                    }
                }
                // Arrow keys on Archived, archived bookmarks and Schedules: keep the highlighted card in view. No
                // anchor, so a card already on screen (a clicked one) doesn't move.
                .onChange(of: archivedHighlight) { _, id in
                    if let id { withAnimation { proxy.scrollTo(id) } }
                }
                .onChange(of: model.selectedScheduleId) { _, id in
                    if let id, model.overviewMode == .schedules { withAnimation { proxy.scrollTo(id) } }
                }
                // The list or the highlight changed. One handler for both, so the order they are seen in is fixed.
                .onChange(of: Listed(ids: agents.map(\.id), cursor: model.overviewCursor), initial: true) { old, new in
                    let moved = old.cursor != new.cursor
                    // ⌘J, the palette or a click put the highlight on an agent: off any archived bookmark.
                    if moved, archivedFocus { archivedFocus = false }
                    if moved, let id = new.cursor, !new.ids.contains(id), let a = model.store.agent(id) {
                        // Highlighted from outside the grid (a new agent, a fork, a schedule's run): show its tab
                        // and drop the filters hiding it.
                        model.visibleAgentIds = new.ids
                        model.reveal(a)
                    } else {
                        // A filter or a tab took the highlighted card out of the list: the highlight moves to the
                        // first card, so the pane and ⌘W, ⌘D and pin stay on the same agent.
                        model.overviewListed(new.ids)
                    }
                    // ⌘J / a new agent moved the highlight: make sure it's visible and keyboard-active.
                    guard moved, let id = new.cursor, model.overviewCursor == id else { return }
                    // A clicked card is already on screen; recentring the grid under the pointer is just motion.
                    if tappedId == id {
                        tappedId = nil
                    } else if new.ids.contains(id) {
                        withAnimation { proxy.scrollTo(id, anchor: .center) }
                    } else {
                        // Its card only exists once the filters are gone.
                        DispatchQueue.main.async { withAnimation { proxy.scrollTo(id, anchor: .center) } }
                    }
                    if !KeyRouter.textInputFocused { focused = true }
                }
                .onChange(of: model.overviewFocusToken) { _, _ in focused = true }
                // ⌘[ / ⌘] and ⌘1–9 on Snoozed, Bookmarks, Schedules and Archived (AppModel only routes them here there).
                .onChange(of: model.cardJump.token) { _, _ in moveOnTab(.jump(model.cardJump.jump)) }
                // A project picked in one tab may not exist in the next (e.g. none archived there).
                .onChange(of: model.overviewMode) { _, mode in
                    if let p = project, !projectOptions.contains(p) { project = nil }
                    if let t = tagFilter, !tagOptions.contains(t) { tagFilter = nil }
                    // Also reached by ⇧⌘1–5, not only by the pills.
                    paneAgent = false
                    archivedFocus = false
                    if mode == .schedules, model.selectedScheduleId == nil { model.selectedScheduleId = model.store.schedules.first?.id }
                    if mode == .board { seedBoardSelection() }
                }
            }
            // Full size, so the message centres even when the scroll view has no content (Archived with nothing in it).
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay { emptyMessage(listedEmpty: listed.pinned.isEmpty && listed.rest.isEmpty && listed.later.isEmpty, archivedEmpty: archived.isEmpty) }
        }
        .padding(.horizontal, 22)
        .padding(.top, 4)
        NotesLauncher()
        }
            if model.overviewPaneOpen {
                PaneResizeHandle()
                Group {
                    if model.overviewMode == .schedules, !paneAgent, let sid = model.selectedScheduleId {
                        ScheduleDetailPane(scheduleId: sid) { id in paneAgent = true; cursor = id }.id(sid)
                    } else if model.overviewMode == .board {
                        if let id = model.selectedBoardId, model.store.board.contains(where: { $0.id == id }) {
                            BoardReaderPane(entryId: id).id(id)
                        } else {
                            Text("Select an entry to read it").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else if model.overviewMode == .archived || bookmarkArchivedFocused {
                        if let r = model.viewedArchived, model.store.archived.contains(where: { $0.id == r.id }) {
                            ArchivedTranscriptPane(record: r).id(r.id)
                        } else {
                            Text("Select an archived agent to read its transcript").foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else if let a = current {
                        AgentPane(agent: a).id(a.id)
                    } else {
                        Text("Select an agent").foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(width: model.paneWidth)
                .background(Color(nsColor: .textBackgroundColor))
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        // Grid shortcuts only apply when no text field (a card's message box) has focus;
        // otherwise these handlers would swallow typing.
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            guard gridKeysActive else { return .ignored }
            moveOnTab(.arrow(press.key))
            return .handled
        }
        .onKeyPress(.return) {
            guard gridKeysActive else { return .ignored }
            switch model.overviewMode {
            case .schedules: openSchedule()
            case .archived: openArchived()
            case .bookmarks where archivedFocus: openArchived()
            default: answer(allow: true)
            }
            return .handled
        }
        // Space, E and Delete by default; the keys are rebindable in Settings → Shortcuts (`ContextKey.grid*`).
        .onKeyPress(phases: .down) { press in
            if ContextKey.gridReject.matches(press) {
                guard gridKeysActive else { return .ignored }
                answer(allow: false)
                return .handled
            }
            if ContextKey.gridFocus.matches(press) {
                guard gridKeysActive else { return .ignored }
                if let a = current { model.focus(a) }
                return .handled
            }
            guard ContextKey.gridEdit.matches(press) else { return .ignored }
            if model.overviewMode == .board {
                guard gridKeysActive, let id = model.selectedBoardId, let e = model.store.board.first(where: { $0.id == id }) else { return .ignored }
                model.store.markBoard(id, unread: false, done: !e.done)
                seedBoardSelection()
                return .handled
            }
            if model.overviewMode == .schedules {
                guard gridKeysActive, let sid = model.selectedScheduleId, model.store.schedules.contains(where: { $0.id == sid }) else { return .ignored }
                model.editingScheduleId = sid
                return .handled
            }
            guard gridKeysActive, let a = current, a.record.plannedPrompt != nil, a.status != .ready else { return .ignored }
            model.editingPlannedId = a.id
            return .handled
        }
        .onKeyPress(characters: .decimalDigits) { press in
            guard gridKeysActive, let n = Int(press.characters), let a = current else { return .ignored }
            pick(n, on: a)
            return .handled
        }
        .onAppear {
            if cursor == nil { cursor = agents.first?.id }
            focused = true
        }
    }

    private var gridKeysActive: Bool { !KeyRouter.textInputFocused }

    /// What an empty tab says: why it's empty, and a way out when filters are the reason.
    /// The Board has its own (in `BoardList`).
    @ViewBuilder private func emptyMessage(listedEmpty: Bool, archivedEmpty: Bool) -> some View {
        switch model.overviewMode {
        case .agents where listedEmpty && model.quickStartJobs.isEmpty:
            if model.store.unsnoozed.isEmpty { emptyText("No agents yet — ⌘N starts one") } else { noMatch }
        case .bookmarks where listedEmpty && archivedEmpty:
            if model.store.bookmarkCount == 0 {
                emptyText("No bookmarks yet. Star a chat to keep it findable, even after archiving.")
            } else { noMatch }
        case .archived where archivedEmpty:
            if model.store.archived.isEmpty {
                emptyText("Nothing archived yet. Archived agents (⌘W) land here, and can be restored.")
            } else { noMatch }
        case .schedules where schedules.isEmpty && !model.store.schedules.isEmpty:
            noMatch
        default:
            EmptyView()
        }
    }

    private func emptyText(_ s: String) -> some View {
        Text(s).font(Typo.ui(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 30)
    }

    private var noMatch: some View {
        VStack(spacing: 10) {
            emptyText("Nothing matches these filters")
            Button("Clear filters") { model.clearOverviewFilters() }.buttonStyle(.dashy).controlSize(.small)
        }
    }

    /// Up and down walk the Board's list.
    private func moveBoard(_ key: KeyEquivalent) {
        let ids = model.boardVisible.map(\.id)
        guard !ids.isEmpty else { return }
        let i = model.selectedBoardId.flatMap(ids.firstIndex(of:)) ?? 0
        switch key {
        case .upArrow, .leftArrow: model.selectedBoardId = ids[max(0, i - 1)]
        default: model.selectedBoardId = ids[min(ids.count - 1, i + 1)]
        }
    }

    private static func step(_ key: KeyEquivalent) -> OverviewNav.Step {
        switch key {
        case .leftArrow: return .left
        case .rightArrow: return .right
        case .upArrow: return .up
        default: return .down
        }
    }

    /// What moves the highlight over a tab's cards: an arrow key (a step in the grid) or, on the tabs other than
    /// Agents and Board, ⌘[ / ⌘] and ⌘1–9 (`AppModel.cardJump`: the previous, next or nth card, in order).
    private enum CardMove {
        case arrow(KeyEquivalent)
        case jump(OverviewNav.Jump)
    }

    private func target(_ index: Int?, _ m: CardMove, sections: [Int]) -> Int? {
        switch m {
        case .arrow(let key): return OverviewNav.move(index, Self.step(key), sections: sections, columns: columns)
        case .jump(let j): return OverviewNav.jump(index, j, total: sections.reduce(0, +))
        }
    }

    /// The arrow keys, ⌘[ / ⌘] and ⌘1–9 on the tab that's open.
    private func moveOnTab(_ m: CardMove) {
        switch model.overviewMode {
        case .board: if case .arrow(let key) = m { moveBoard(key) }
        case .schedules: moveSchedules(m)
        case .archived: moveArchived(m)
        case .bookmarks: moveBookmarks(m)
        case .agents: move(m)
        }
    }

    /// The arrow keys over the schedule cards; the pane follows, as a click does.
    private func moveSchedules(_ m: CardMove) {
        let ids = schedules.map(\.id)
        guard let j = target(model.selectedScheduleId.flatMap(ids.firstIndex(of:)), m, sections: [ids.count]) else { return }
        model.selectedScheduleId = ids[j]
        paneAgent = false
    }

    /// The arrow keys over the archived cards; the pane shows the highlighted one's transcript.
    private func moveArchived(_ m: CardMove) {
        let records = archivedRecords
        let i = model.viewedArchived.flatMap { v in records.firstIndex { $0.id == v.id } }
        guard let j = target(i, m, sections: [records.count]) else { return }
        model.viewedArchived = records[j]
    }

    /// Bookmarks: the active bookmarks, then the archived ones, as one walk across both grids.
    private func moveBookmarks(_ m: CardMove) {
        let active = agents, records = archivedRecords
        let i = archivedFocus
            ? model.viewedArchived.flatMap { v in records.firstIndex { $0.id == v.id } }.map { active.count + $0 }
            : active.firstIndex { $0.id == cursor }
        guard let j = target(i, m, sections: [active.count, records.count]) else { return }
        if j < active.count {
            archivedFocus = false
            cursor = active[j].id
        } else {
            model.viewedArchived = records[j - active.count]
            archivedFocus = true
        }
    }

    /// ↩ on a schedule card: its details in the pane (the pane opens if it was hidden).
    private func openSchedule() {
        guard let sid = model.selectedScheduleId ?? schedules.first?.id else { return }
        model.selectedScheduleId = sid
        paneAgent = false
        model.overviewPaneOpen = true
    }

    /// ↩ on an archived card: its transcript in the pane (the pane opens if it was hidden).
    private func openArchived() {
        let records = archivedRecords
        guard let r = model.viewedArchived.flatMap({ v in records.first { $0.id == v.id } }) ?? records.first else { return }
        model.viewedArchived = r
        if model.overviewMode == .bookmarks { archivedFocus = true }
        model.overviewPaneOpen = true
    }

    /// The click being handled is the second of a double-click.
    private static var isDoubleClick: Bool { (NSApp.currentEvent?.clickCount ?? 1) == 2 }

    /// The Schedules view: a card per schedule.
    @ViewBuilder private var scheduleSection: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 340, maximum: 520), spacing: 14)], spacing: 14) {
            ForEach(schedules) { s in
                ScheduleCard(schedule: s, selected: model.selectedScheduleId == s.id)
                    .onTapGesture {
                        // While the card is being edited, clicks on it belong to the editor.
                        if model.editingScheduleId == s.id { return }
                        model.selectedScheduleId = s.id; paneAgent = false; focused = true
                        if Self.isDoubleClick { model.editingScheduleId = s.id }
                    }
                    .id(s.id)
            }
            NewScheduleCard()
        }
        .padding(.bottom, 20)
        .background(GeometryReader { g in
            Color.clear.onAppear { gridWidth = g.size.width }.onChange(of: g.size.width) { _, w in gridWidth = w }
        })
    }

    private var bookmarkArchivedFocused: Bool { model.overviewMode == .bookmarks && archivedFocus }

    private var current: AgentSession? { bookmarkArchivedFocused ? nil : Self.current(in: agents, cursor: cursor) }

    private static func current(in agents: [AgentSession], cursor: UUID?) -> AgentSession? {
        agents.first { $0.id == cursor } ?? agents.first
    }

    /// The modes behave like tabs (Agents, Board, Bookmarks, Schedules, Archived); the pills after the divider filter
    /// whichever one is open, so each only shows where it applies (Schedules has Project only).
    private var filters: some View {
        FlowRow(spacing: 6) {
            let mode = model.overviewMode
            filterPill("Agents \(model.store.unsnoozed.count)", icon: "square.grid.2x2", on: mode == .agents) { setMode(.agents) }
            // Right after Agents: it is where finished background work lands, so it is the next place to look.
            filterPill(model.store.unreadBoardCount > 0 ? "Board \(model.store.unreadBoardCount)" : "Board", icon: "tray", on: mode == .board, attention: model.store.unreadBoardCount > 0) { setMode(.board) }
            filterPill("Bookmarks \(model.store.bookmarkCount)", icon: "star", on: mode == .bookmarks) { setMode(.bookmarks) }
            filterPill("Schedules \(model.store.schedules.count)", icon: "clock", on: mode == .schedules) { setMode(.schedules) }
            filterPill("Archived \(model.store.archived.count)", icon: "archivebox", on: mode == .archived) { setMode(.archived) }
            FlowSeparator()
            if mode == .board {
                Button { model.boardUnreadOnly.toggle() } label: { pillLabel("Unread", icon: "circle.fill", on: model.boardUnreadOnly) }.buttonStyle(.plain)
                Button { model.boardShowDone.toggle() } label: { pillLabel("Done", icon: "checkmark", on: model.boardShowDone) }.buttonStyle(.plain)
            }
            if mode == .agents {
                Menu {
                    Button("Any state") { stateFilter = nil }
                    ForEach(AgentStore.Group.allCases) { g in
                        Button { stateFilter = g } label: {
                            Label("\(g.rawValue) \(count(of: g))", systemImage: stateFilter == g ? "checkmark" : Self.icon(for: g))
                        }
                    }
                } label: {
                    pillLabel(stateFilter.map { "\($0.rawValue) \(count(of: $0))" } ?? "State", icon: stateFilter.map(Self.icon(for:)) ?? "circle.dotted",
                              on: stateFilter != nil, chevron: true)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                // Only while some agent has a budget, so the strip is unchanged for everyone else.
                if model.overviewNearBudget || model.store.agents.contains(where: { $0.record.budget != nil }) {
                    Button { model.overviewNearBudget.toggle() } label: {
                        pillLabel("Near budget", icon: "gauge.with.dots.needle.67percent", on: model.overviewNearBudget)
                    }.buttonStyle(.plain)
                }
            }
            if mode != .board {
                Menu {
                    Button("Any project") { project = nil }
                    ForEach(projectOptions, id: \.self) { p in
                        Button { project = p } label: {
                            Label(URL(fileURLWithPath: p).lastPathComponent, systemImage: project == p ? "checkmark" : "folder")
                        }
                    }
                } label: {
                    pillLabel(project.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Project", icon: "folder", on: project != nil, chevron: true)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
            if mode == .agents || mode == .archived, model.store.settings.hasMultipleProviders || providerFilter != nil {
                Menu {
                    Button("Any agent") { providerFilter = nil }
                    ForEach(model.store.settings.allProviders.filter { model.store.settings.isEnabled($0.id) || $0.id == providerFilter }, id: \.id) { p in
                        Button { providerFilter = p.id } label: {
                            Label(p.name, systemImage: providerFilter == p.id ? "checkmark" : "square.stack.3d.up")
                        }
                    }
                } label: {
                    pillLabel(providerFilter.flatMap { model.store.settings.provider($0)?.name } ?? "Agent", icon: "square.stack.3d.up",
                              on: providerFilter != nil, chevron: true)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
            if mode != .schedules, mode != .board, !tagOptions.isEmpty || tagFilter != nil {
                Menu {
                    Button("Any tag") { tagFilter = nil }
                    ForEach(tagOptions, id: \.self) { t in
                        Button { tagFilter = t } label: {
                            Label(t, systemImage: tagFilter == t ? "checkmark" : "tag")
                        }
                    }
                } label: {
                    pillLabel(tagFilter ?? "Tag", icon: "tag", on: tagFilter != nil, chevron: true)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
            if mode == .agents {
                Menu {
                    ForEach(AgentStore.Sort.allCases) { s in
                        Button { sort = s } label: {
                            Label(s.rawValue, systemImage: s == sort ? "checkmark" : "arrow.up.arrow.down")
                        }
                    }
                } label: {
                    pillLabel("Sort: \(sort.rawValue.lowercased())", icon: "arrow.up.arrow.down", on: false, chevron: true)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
        }
    }

    /// The projects the open tab can be filtered to: only those with something in it.
    private var projectOptions: [String] { model.overviewProjectOptions(for: model.overviewMode) }

    /// The tags the open tab can be filtered to: only those in use there.
    private var tagOptions: [String] { model.overviewTagOptions(for: model.overviewMode) }

    private static func icon(for g: AgentStore.Group) -> String {
        switch g {
        case .needsYou: return "exclamationmark.circle"
        case .working: return "bolt"
        // Not a moon: moon.fill is the header's keep-awake badge.
        case .idle: return "checkmark.circle"
        }
    }

    private func count(of g: AgentStore.Group) -> Int {
        model.store.unsnoozed.filter { AgentStore.group(for: $0.state) == g }.count
    }

    private func filterPill(_ text: String, icon: String, on: Bool, attention: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { pillLabel(text, icon: icon, on: on, attention: attention) }
            .buttonStyle(.plain)
    }

    /// `attention` tints an unselected pill with the accent colour (the Board tab while something is unread).
    private func pillLabel(_ text: String, icon: String, on: Bool, chevron: Bool = false, attention: Bool = false) -> some View {
        let hot = attention && !on
        return HStack(spacing: 4) {
            Image(systemName: icon)
                .font(Typo.ui(size: 10, weight: .semibold))
                .frame(width: 12)
            Text(text)
                .font(Typo.ui(size: 11.5, weight: on || hot ? .semibold : .regular))
            if chevron { Image(systemName: "chevron.down").font(Typo.ui(size: 8, weight: .semibold)) }
        }
        .padding(.horizontal, 9).padding(.vertical, 3)
        .foregroundStyle(on ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) : hot ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
        .background(on ? Color.primary : hot ? Color.accentColor.opacity(0.16) : Palette.subtle, in: Capsule())
        .overlay { if hot { Capsule().strokeBorder(Color.accentColor.opacity(0.4)) } }
    }

    private func move(_ m: CardMove) {
        let l = listing
        let grids = navigable(l)
        let all = grids.flatMap { $0 }
        // Pinned and each section are separate grids, so rows are counted inside each one.
        let sections = grids.map(\.count)
        guard let j = target(all.firstIndex { $0.id == cursor }, m, sections: sections) else { return }
        cursor = all[j].id
    }

    private func answer(allow: Bool) {
        guard let a = current else { return }
        // Nothing waiting on you: Return just opens the message box.
        guard let (owner, req) = a.allPending.first else {
            if allow { model.focus(a) }
            return
        }
        switch req.kind {
        case .permission:
            if allow {
                if let o = req.approveOption {
                    owner.answerPermission(req.id, optionId: o.optionId)
                }
            } else {
                owner.rejectPermission(req.id)
            }
        case .question:
            if !allow { owner.declineElicitation(req.id) } else { model.focus(a) }
        default:
            model.focus(a)
        }
    }

    private func pick(_ n: Int, on a: AgentSession) {
        guard let (owner, req) = a.allPending.first, case .question(let f) = req.kind,
              f.questions.count == 1, let q = f.questions.first, !q.multiSelect, n >= 1, n <= q.options.count else { return }
        var ans = QuestionAnswers()
        ans.select(q, q.options[n - 1].label)
        owner.answerQuestion(req.id, form: f, answers: ans)
    }
}

/// Makes a card draggable only when it can be reordered.
private struct CardDrag: ViewModifier {
    let id: UUID
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled { content.draggable(id.uuidString) } else { content }
    }
}

/// Search agents by title, project or directory (⇧⌘F).
struct FilterField: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool
    /// Inside the header capsule: no chrome of its own and a flexible width.
    var embedded = false

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 6) {
            Icon("magnifyingglass", size: .small, role: .faint, framed: false)
            TextField(model.filterPlaceholder, text: $model.filter).textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { model.focusFilteredAgent() }
                .onKeyPress(.escape) {
                    if model.filter.isEmpty { model.overviewFocusToken += 1 } else { model.filter = "" }
                    return .handled
                }
            if model.filter.isEmpty { Kbd("⇧⌘F") } else {
                IconButton("xmark.circle.fill", help: "Clear", size: .small, role: .faint) { model.filter = "" }
            }
        }
        .font(Typo.ui(size: 12))
        .padding(.horizontal, 8).padding(.vertical, 4)
        .frame(minWidth: embedded ? 110 : 220, idealWidth: 220, maxWidth: embedded ? 240 : 220)
        .background(embedded ? Color.clear : Palette.subtle, in: RoundedRectangle(cornerRadius: 7))
        .onChange(of: model.filterFocusToken) { _, _ in focused = true }
    }
}

/// Drag to resize Overview's right pane.
struct PaneResizeHandle: View {
    @Environment(AppModel.self) private var model
    @ViewState private var start: CGFloat?

    var body: some View {
        Rectangle()
            .fill(Palette.line)
            .frame(width: 1)
            .overlay {
                Color.clear.frame(width: 9).contentShape(Rectangle())
                    .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                    // Double-click puts the pane back to its default width.
                    .onTapGesture(count: 2) { model.paneWidth = AppModel.defaultPaneWidth }
                    .help("Drag to resize · double-click to reset")
                    // Global: the handle moves with the width, so a local translation feeds back and jitters.
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { g in
                        let s = start ?? model.paneWidth
                        start = s
                        model.paneWidth = min(1000, max(380, s - g.translation.width))
                    }.onEnded { _ in start = nil })
            }
    }
}

/// A dimmed card for an archived agent: its last message from the session log, and Restore.
struct ArchivedCard: View {
    let record: AgentRecord
    var selected = false
    @Environment(AppModel.self) private var model
    @ViewState private var lastMessage: String?
    @ViewState private var confirmDelete = false
    @ViewState private var loaded = false
    @ViewState private var workspaceGone = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "archivebox").foregroundStyle(.secondary)
                Text(record.title).font(Typo.ui(size: 13, weight: .semibold)).lineLimit(1)
                if record.scheduleId != nil { ScheduleBadge(scheduleId: record.scheduleId) }
                BookmarkStar(id: record.id, on: record.isBookmarked, always: true)
                Spacer()
                Text(Format.ago(record.lastActivityAt)).font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
            }
            Text(record.isolation == .sameDirectory ? record.projectName : "\(record.projectName) · \(record.directoryName)")
                .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            Group {
                if let m = lastMessage {
                    Text(m).lineLimit(4)
                } else {
                    Text(loaded ? "No session log" : "…").foregroundStyle(.tertiary)
                }
            }
            .font(Typo.ui(size: 12))
            .frame(maxWidth: .infinity, alignment: .topLeading)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Button("Restore") { model.store.unarchive(record.id) }.buttonStyle(.dashy).controlSize(.small)
                // Two clicks: deleting drops the agent's review comments and can't be undone.
                Button(confirmDelete ? "Delete for good?" : "Delete") {
                    guard !record.isBookmarked else { return }
                    if confirmDelete {
                        let id = record.id
                        Task { await model.store.deleteArchived(id) }
                    } else {
                        confirmDelete = true
                        Task {
                            try? await Task.sleep(for: .seconds(3))
                            confirmDelete = false
                        }
                    }
                }
                .buttonStyle(.dashy).controlSize(.small)
                .foregroundStyle(confirmDelete ? Palette.error : Color.secondary)
                .opacity(record.isBookmarked ? 0.4 : 1)
                .help(record.isBookmarked ? "Bookmarked: remove the bookmark first." : "Remove this agent and its review comments. The agent's own session log stays where it put it.")
                if workspaceGone {
                    Text("workspace removed").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                }
                Spacer()
                Text(Format.cost(record.cost ?? 0)).font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(height: 170 * max(1, FontSettings.shared.scale))
        .background(Palette.card.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? Color.accentColor : Palette.line, style: selected ? StrokeStyle(lineWidth: 2) : StrokeStyle(lineWidth: 1, dash: [4, 3])))
        .opacity(0.85)
        .task(id: record.id) {
            workspaceGone = record.isolation != .sameDirectory && !FileManager.default.fileExists(atPath: record.cwd)
            guard let sid = record.sessionId else { loaded = true; return }
            // The lazy grid drops cells as they scroll away; reading and parsing the whole log again for one
            // snippet each time a card came back was most of scrolling the archive.
            let key = Self.cacheKey(sid, record)
            if let hit = Self.snippets[key] {
                lastMessage = hit
                loaded = true
                return
            }
            let cwd = record.cwd
            let text = await Task.detached(priority: .utility) {
                SessionLog.lastReplyText(sessionId: sid, cwd: cwd)
            }.value
            // Four lines show; the cap keeps the cache small with hundreds of archived agents.
            let snippet = text.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1000)) }
            Self.snippets[key] = snippet
            lastMessage = snippet
            loaded = true
        }
    }

    /// Last-message snippets by session (and last activity, so a restored and re-archived agent reads it again).
    private static var snippets: [String: String?] = [:]
    private static func cacheKey(_ sid: String, _ r: AgentRecord) -> String { "\(sid)|\(r.lastActivityAt.timeIntervalSinceReferenceDate)" }
}

/// One-line composer on an Overview card. Shares the draft with the agent's main composer.
struct QuickReply: View {
    let agent: AgentSession
    /// Tells the card whether the field has focus, so the hover composer stays open while you type.
    var onFocusChange: ((Bool) -> Void)?
    @Environment(AppModel.self) private var model
    @ViewState private var focused = false
    @ViewState private var textHeight: CGFloat = 18

    var body: some View {
        let text = Binding(get: { model.drafts[agent.id] ?? "" },
                           set: { model.drafts[agent.id] = $0.isEmpty ? nil : $0 })
        HStack(spacing: 6) {
            // An NSTextView, not a TextField: a TextField clips its caret at the right edge once the text overflows.
            // Long drafts wrap onto more lines (up to four) instead of scrolling sideways.
            ComposerTextView(text: text, height: $textHeight, placeholder: placeholder, focusToken: 0,
                             onSubmit: { send(interrupt: $0) },
                             onEscape: {
                                 let draftEmpty = (model.drafts[agent.id] ?? "").isEmpty
                                 if agent.isWorking && draftEmpty {
                                     agent.stopTurn()
                                 } else {
                                     // Leave the field and give the arrow/↩/⌫ shortcuts back to the grid.
                                     NSApp.keyWindow?.makeFirstResponder(nil)
                                     model.overviewCursor = agent.id
                                     model.overviewFocusToken += 1
                                 }
                                 return true
                             },
                             onFocusChange: { focused = $0 },
                             fontSize: 12.5,
                             onOptionReturn: {
                                 let t = (model.drafts[agent.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                                 guard !t.isEmpty else { return }
                                 model.store.sendWhenFree(blocks: [.text(t)], display: t, to: agent)
                                 model.drafts[agent.id] = nil
                             })
                .frame(height: min(4 * 17 * FontSettings.shared.scale, max(18 * FontSettings.shared.scale, textHeight)))
            if !(model.drafts[agent.id] ?? "").isEmpty {
                IconButton("arrow.up.circle.fill", help: agent.isWorking ? "Queue for after the current turn (⌘↩ interrupts)" : "Send", role: .active) { send(interrupt: false) }
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(Palette.subtle.opacity(focused ? 0.6 : 0.35), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(focused ? Color.accentColor.opacity(0.5) : .clear))
        .onChange(of: focused) { _, f in onFocusChange?(f) }
    }

    private var placeholder: String { agent.messagePlaceholder }

    private func send(interrupt: Bool) {
        let t = (model.drafts[agent.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if t.hasPrefix("!") {
            guard let command = BangShell.command(in: t), agent.runningShell == nil else { return }
            model.store.runShell(command, in: agent, send: !interrupt)
            model.drafts[agent.id] = nil
            return
        }
        model.store.send(t, to: agent, interrupt: interrupt)
        model.drafts[agent.id] = nil
    }
}

/// The sheet that slides up over a card on hover: replies that make sense for the agent's state, then the
/// one-line composer.
struct CardComposer: View {
    let agent: AgentSession
    var onFocusChange: (Bool) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !replies.isEmpty {
                HStack(spacing: 5) {
                    ForEach(Array(replies.enumerated()), id: \.offset) { _, r in
                        Button(action: r.action) {
                            Text(r.label)
                                .font(Typo.ui(size: 11))
                                .foregroundStyle(r.destructive ? Palette.error : Color.secondary)
                                .padding(.horizontal, 8).padding(.vertical, 1.5)
                                .background(Palette.card, in: Capsule())
                                .overlay(Capsule().strokeBorder(r.destructive ? Palette.error.opacity(0.35) : Palette.line))
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
            }
            QuickReply(agent: agent, onFocusChange: onFocusChange)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity)
        .background(Palette.card)
        .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 1) }
        .shadow(color: .black.opacity(0.06), radius: 6, y: -3)
    }

    private struct Reply {
        var label: String
        var destructive = false
        var action: () -> Void
    }

    private var replies: [Reply] {
        guard model.store.settings.quickRepliesEnabled else { return [] }
        func say(_ chip: QuickReplyChip) -> Reply {
            // Read when clicked, so wording edited in Settings applies to cards that are already open.
            Reply(label: chip.label) {
                let current = model.store.settings.quickReplyChips.first { $0.id == chip.id }?.prompt ?? chip.prompt
                model.store.send(current, to: agent, interrupt: false)
            }
        }
        let settings = model.store.settings
        switch agent.state {
        case .working:
            return [Reply(label: "Stop", destructive: true) { agent.stopTurn() }] + settings.quickReplyChips(for: .working).map(say)
        case .unread, .background, .idle:
            let chips = settings.quickReplyChips(for: .idle)
            // Suggestions from the on-device model take the first two slots; Commit stays.
            let suggested = agent.suggestedReplies.prefix(2).map { text in
                Reply(label: text) { model.store.send(text, to: agent, interrupt: false) }
            }
            if !suggested.isEmpty {
                let keep = chips.first { $0.id == "commit" } ?? chips.first
                return suggested + (keep.map { [say($0)] } ?? [])
            }
            return chips.map(say)
        default:
            return []
        }
    }
}

/// "· 3m ago", ticking on its own so the rest of the card isn't re-evaluated every few seconds.
struct AgoLabel: View {
    let date: Date

    var body: some View {
        Ticking(interval: 5) { now in
            Text("· " + Format.ago(date, now: now))
                .font(Typo.ui(size: 11.5)).foregroundStyle(.tertiary).lineLimit(1).fixedSize().layoutPriority(1)
        }
    }
}

struct OverviewCard: View {
    let agent: AgentSession
    /// The card the right pane shows: always ringed, brighter while the grid has keyboard focus.
    var selected = false
    var active = true
    @Environment(AppModel.self) private var model
    @ViewState private var hovering = false
    @ViewState private var composerFocused = false

    /// The hover composer stays open while the pointer is over the card, while its field has focus and
    /// while there's a draft. It never covers a pending request, whose buttons are the reply.
    private var showComposer: Bool {
        guard !agent.hasPending, !agent.isReplaying else { return false }
        if agent.record.plannedPrompt != nil, agent.status != .ready { return false }
        return hovering || composerFocused || !(model.drafts[agent.id] ?? "").isEmpty
    }

    var body: some View {
        Group {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    StateDot(state: agent.state, context: agent.usage?.fraction)
                    if editingPlanned {
                        PlannedTitleField(agent: agent)
                    } else {
                        Text(agent.title).font(Typo.ui(size: 13, weight: .semibold)).lineLimit(1)
                    }
                    if agent.record.scheduleId != nil { ScheduleBadge(scheduleId: agent.record.scheduleId) }
                    if agent.record.isPinned { RunTime(since: agent.record.createdAt) }
                    BookmarkStar(id: agent.id, on: agent.record.isBookmarked, always: hovering)
                    PinButton(id: agent.id, on: agent.record.isPinned, show: hovering || agent.record.isPinned)
                    Spacer(minLength: 4)
                    actions
                }
                HStack(spacing: 6) {
                    if pendingArchive {
                        Text("archives when done").font(Typo.ui(size: 10.5, weight: .semibold)).foregroundStyle(Palette.need)
                            .padding(.horizontal, 7).background(Palette.needBackground, in: Capsule()).lineLimit(1)
                    }
                    if agent.record.plannedStartAt != nil, agent.record.plannedPrompt != nil {
                        StartChip(agent: agent)
                    } else if agent.record.isSnoozed {
                        Text(snoozeLabel).font(Typo.ui(size: 10.5, weight: .semibold)).foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 7).background(Palette.accentSoft, in: Capsule()).lineLimit(1)
                    }
                    QueuedPill(agent: agent)
                    Text(whereLine).font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    ScheduleChip(agent: agent)
                    AgoLabel(date: agent.record.lastActivityAt)
                    CompactionChip(agent: agent)
                    WakeupChip(agent: agent)
                    QuietPill(agent: agent)
                    VersionsCardChip(agent: agent)
                    Spacer(minLength: 4)
                    HStack(spacing: 5) {
                        BudgetCostLabel(agent: agent)
                        if let u = agent.usage {
                            Text("·").foregroundStyle(.tertiary)
                            Text("\(Int(u.fraction * 100))%")
                                .foregroundStyle(u.fraction >= 0.7 ? Palette.need : Color.primary)
                                .fontWeight(u.fraction >= 0.7 ? .semibold : .regular)
                        }
                    }
                    .font(Typo.ui(size: 11.5)).monospacedDigit().lineLimit(1).fixedSize().layoutPriority(2)
                }
                .padding(.top, -4)

                BudgetStrip(agent: agent)

                if let tag = agent.record.tag { TagChip(tag: tag).padding(.top, -2) }

                middle.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            // Top-aligned: content taller than the card is cut at the bottom rather than pushing the title row up.
            .frame(height: 210 * max(1, FontSettings.shared.scale), alignment: .top)
            .background(Palette.card)
            .overlay(alignment: .bottom) {
                if showComposer {
                    CardComposer(agent: agent) { composerFocused = $0 }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(
                pendingArchive && !selected ? Palette.need : border,
                style: StrokeStyle(lineWidth: agent.state == .needsYou || selected || pendingArchive ? 1.5 : 1, dash: pendingArchive ? [5, 3] : [])))
            .shadow(color: agent.state == .needsYou ? Palette.need.opacity(0.12) : .clear, radius: 6)
            .animation(.easeOut(duration: 0.15), value: showComposer)
            .onHover { hovering = $0 }
        }
    }

    /// The planned card's prompt is being edited here.
    private var editingPlanned: Bool {
        model.editingPlannedId == agent.id && agent.record.plannedPrompt != nil && agent.status != .ready
    }

    private var border: Color {
        if selected { return active ? .accentColor : Color.accentColor.opacity(0.55) }
        return agent.state == .needsYou ? Palette.need : Palette.line
    }

    private var whereLine: String {
        var parts = [agent.record.projectName]
        // Which agent runs it, once there is more than one to tell apart.
        if model.store.settings.hasMultipleProviders || agent.record.providerID != .claude {
            parts.append(model.store.settings.provider(agent.record.providerID)?.name ?? agent.record.providerID.rawValue)
        }
        if agent.record.isolation != .sameDirectory { parts.append("ws: \(agent.record.workspaceName ?? agent.record.directoryName)") }
        if let m = agent.modeOption?.currentString, m == "plan" { parts.append("plan mode") }
        let subs = agent.descendants.count
        if subs > 0 { parts.append("\(subs) subagent\(subs == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    /// A resumed session replays its history through the same updates a live turn uses. Showing the card
    /// change message by message flickers, so it just says it's loading and shows the finished state.
    @ViewBuilder private var middle: some View {
        if agent.isReplaying {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading session…").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            loadedMiddle
        }
    }

    @ViewBuilder private var loadedMiddle: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !agent.plan.isEmpty, !agent.hasPending {
                let done = agent.plan.filter { $0.status == .completed }.count
                let cur = agent.plan.first { $0.status == .inProgress }?.content
                VStack(alignment: .leading, spacing: 4) {
                    Text("Step \(min(done + 1, agent.plan.count)) of \(agent.plan.count)\(cur.map { " · \($0)" } ?? "")")
                        .font(Typo.ui(size: 12)).lineLimit(1)
                    HStack(spacing: 3) {
                        ForEach(Array(agent.plan.enumerated()), id: \.offset) { _, e in
                            Capsule().fill(e.status == .completed ? Palette.work : e.status == .inProgress ? Palette.work.opacity(0.45) : Palette.subtle)
                                .frame(height: 4)
                        }
                    }
                }
            }
            if let planned = agent.record.plannedPrompt, agent.status != .ready {
                Text("PLANNED").font(Typo.ui(size: 10.5, weight: .semibold)).foregroundStyle(.tertiary)
                if editingPlanned {
                    PlannedPromptEditor(agent: agent, maxHeight: 90, endsOnBlur: false) { model.editingPlannedId = nil }
                } else {
                    Text(planned).font(Typo.ui(size: 12.5)).lineLimit(6)
                }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Button("Start") { model.startPlanned(agent) }.buttonStyle(.dashyProminent)
                    Button("Plan") { model.startPlanned(agent, mode: "plan") }.buttonStyle(.dashy)
                        .help("Start in plan mode, whatever the agent's mode")
                    Button(editingPlanned ? "Done" : "Edit") { model.editingPlannedId = editingPlanned ? nil : agent.id }
                        .buttonStyle(.dashy)
                        .help(editingPlanned ? "Done editing (⌘↩)" : "Edit the prompt here (E)")
                    Button("Archive") { model.archive(agent, removeWorkspace: false) }.buttonStyle(.dashy)
                }
                .controlSize(.small)
            } else if let (owner, req) = agent.firstPending {
                // No tool tail: the request is what matters, and with it the card has no room for more.
                exchange(userLines: 1, agentLines: 0)
                RequestCard(agent: owner, request: req, compact: true, primary: false)
            } else if agent.state == .unread || agent.state == .idle, lastMessage != nil {
                exchange(userLines: 2, agentLines: 5)
            } else {
                exchange(userLines: 1, agentLines: 2)
                tail(limit: 3)
            }
        }
    }

    /// Review diff, Terminal and Archive as icon buttons in the card's top right.
    private var actions: some View {
        HStack(spacing: 2) {
            iconButton("plusminus", help: "Review diff") { model.select(agent.id); model.toggleReview() }
            if !agent.isSubagent { snoozeButton }
            if pendingArchive {
                iconButton("archivebox.fill", help: "Archives when this turn ends. Click to cancel.", tint: Palette.need) { model.requestArchive(agent) }
            } else {
                iconButton("archivebox", help: agent.isWorking ? "Archive when this turn ends" : "Archive") { model.requestArchive(agent) }
            }
        }
    }

    /// Snooze picker; while snoozed the same button wakes the agent.
    @ViewBuilder private var snoozeButton: some View {
        if agent.record.plannedPrompt != nil, agent.status != .ready {
            // A planned agent doesn't snooze, it starts at a time.
            StartAtButton(agent: agent)
        } else if agent.record.isSnoozed {
            iconButton("moon.zzz.fill", help: "Snoozed. Click to wake", tint: Color.accentColor) { model.store.unsnooze(agent.id) }
        } else {
            Menu {
                Section("Snooze until") {
                    Button { model.store.snooze(agent.id, until: .nextMessage) } label: { Text("Next message") }
                    Button { model.store.snooze(agent.id, until: .done) } label: { Text("Until done") }
                    Button { model.store.snooze(agent.id, until: .date(Date().addingTimeInterval(15 * 60))) } label: { Text("15 minutes") }
                    Button { model.store.snooze(agent.id, until: .date(Date().addingTimeInterval(30 * 60))) } label: { Text("30 minutes") }
                    Button { model.store.snooze(agent.id, until: .date(Date().addingTimeInterval(3600))) } label: { Text("1 hour") }
                    Button { model.store.snooze(agent.id, until: .date(Date().addingTimeInterval(3 * 3600))) } label: { Text("3 hours") }
                    Button { model.store.snooze(agent.id, until: .date(SnoozeUntil.tomorrow())) } label: {
                        Text("Tomorrow · \(SnoozeUntil.tomorrow().formatted(.dateTime.weekday(.abbreviated).hour().minute()))")
                    }
                    Button { model.store.snooze(agent.id, until: .date(SnoozeUntil.nextMonday())) } label: {
                        Text("Next Monday · \(SnoozeUntil.nextMonday().formatted(.dateTime.day().month(.abbreviated).hour().minute()))")
                    }
                    Divider()
                    Button("Custom…") { model.snoozingId = agent.id }
                }
            } label: {
                Icon("moon.zzz")
            }
            .menuStyle(.button).buttonStyle(.dashyBorderless).menuIndicator(.hidden).fixedSize()
            .help("Snooze: hide from Agents for a while")
        }
    }

    private var snoozeLabel: String {
        guard let d = agent.record.snoozedUntil else { return agent.record.snoozedUntilDone == true ? "until done" : "until next message" }
        return "wakes " + (Calendar.current.isDateInToday(d) ? d.formatted(date: .omitted, time: .shortened) : d.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
    }

    private var pendingArchive: Bool { model.archiveWhenDone.contains(agent.id) }

    private func iconButton(_ symbol: String, help: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        IconButton(symbol, help: help, role: tint.map { .tint($0) } ?? .muted, action: action)
    }

    /// `cardText` is throttled and holds only the start of each message, so a streaming reply isn't
    /// re-parsed as markdown (or the card re-rendered) on every chunk.
    private var lastMessage: String? { agent.cardText.agent }
    private var lastSent: String? { agent.cardText.user }

    /// The last message you sent and the agent's last reply; a zero line count hides that half.
    @ViewBuilder private func exchange(userLines: Int, agentLines: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let status = agent.visibleStatus { AgentStatusView(status: status) }
            if let highlight = agent.record.widgetHighlight { WidgetHighlightView(highlight: highlight) }
            if userLines > 0, let sent = lastSent {
                MarkdownPreview(text: sent, size: 12, lines: userLines, secondary: true)
            }
            if agentLines > 0, let summary = agent.turnSummary {
                Text(summary).font(Typo.ui(size: 12.5, weight: .medium)).lineLimit(3)
                if let msg = lastMessage {
                    MarkdownPreview(text: msg, size: 12, lines: max(1, agentLines - 2), secondary: true)
                }
            } else if agentLines > 0, let msg = lastMessage {
                MarkdownPreview(text: msg, size: 12.5, lines: agentLines)
            }
        }
    }

    private func tail(limit: Int) -> some View {
        let tools = agent.toolOrder.suffix(limit).compactMap { agent.tools[$0] }
        let pending = agent.hasPending
        return VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(tools), id: \.id) { t in
                HStack(spacing: 6) {
                    Image(systemName: t.isRunning ? "circle.dotted" : t.status == .failed ? "xmark" : "checkmark")
                        .font(Typo.ui(size: 9)).frame(width: 12)
                    Text(line(for: t)).lineLimit(1)
                }
                .foregroundStyle(t.isRunning ? .primary : .secondary)
            }
            if agent.isWorking, !pending {
                Text(agent.activityLine).foregroundStyle(.primary).lineLimit(1)
            }
            if !pending, let out = agent.runningTool?.terminalOutput {
                // Split only the end of the output: it can be megabytes and grows on every update.
                let end = out.utf8.count > 2000 ? String(decoding: out.utf8.suffix(2000), as: UTF8.self) : out
                Text(end.split(separator: "\n").suffix(3).joined(separator: "\n")).lineLimit(3).foregroundStyle(.secondary)
            }
        }
        .font(Typo.ui(size: 11.5, design: .monospaced))
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.subtle.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
    }

    private func line(for t: ToolCallState) -> String {
        if let c = t.commandLabel { return "▸ \(c)" }
        let s = t.diffStats
        let path = t.paths.first.map { Format.relative($0, to: agent.record.cwd) }
        if s.added + s.removed > 0, let path {
            return "✎ \(path) +\(s.added)" + (s.removed > 0 ? " −\(s.removed)" : "")
        }
        if let path { return "\(t.title.split(separator: " ").first ?? "") \(path)" }
        return t.title
    }
}

/// A clock on agents that a schedule started; hover names the schedule.
struct ScheduleBadge: View {
    let scheduleId: UUID?
    @Environment(AppModel.self) private var model

    var body: some View {
        Image(systemName: "clock")
            .font(Typo.ui(size: 11, weight: .medium))
            .foregroundStyle(Color.accentColor)
            .help(model.store.scheduleName(scheduleId).map { "Started by the schedule “\($0)”" } ?? "Started by a schedule that has since been removed")
    }
}

/// The top of Overview's list column: the traffic-light inset, what needs you, whether the Mac is being
/// kept awake, and one capsule for filtering, the agent count and starting an agent.
struct OverviewHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Errored agents count too, as in the State pill and the menu bar; ⌘J walks the same list.
        let needs = model.needingYou.count
        HStack(spacing: 8) {
            HeaderTrafficLights()
            Text("Dashy").font(Typo.ui(size: 13, weight: .semibold)).padding(.leading, 5)
            Spacer(minLength: 8)
            if needs > 0 {
                Button { model.jumpToNextNeedingYou() } label: {
                    HStack(spacing: 5) {
                        Circle().fill(Palette.need).frame(width: 7, height: 7)
                        Text("\(needs) need\(needs == 1 ? "s" : "") you")
                        Kbd("⌘J")
                    }
                    .font(Typo.ui(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.need)
                }
                .buttonStyle(.dashyBorderless)
                .help("Jump to the next agent waiting on you")
            }
            // Finished, not yet looked at. Quieter than "need you"; ⌘J falls through to these once nothing waits.
            let done = model.unreadAgents.count
            if done > 0 {
                Button { model.jumpToNextFinished() } label: {
                    HStack(spacing: 5) {
                        Circle().fill(Palette.done).frame(width: 6, height: 6)
                        Text("\(done) done")
                        if needs == 0 { Kbd("⌘J") }
                    }
                    .font(Typo.ui(size: 12))
                    .foregroundStyle(Palette.done)
                }
                .buttonStyle(.dashyBorderless)
                .help("Jump to the finished agent you haven't looked at yet")
            }
            AwakePill()
            HeaderCapsule()
        }
        // The lights sit where the system ones would, and the height lines up with the chat pane's header.
        .padding(.leading, 19)
        .frame(height: 40 * max(1, FontSettings.shared.scale))
        .background(WindowDragRegion())
    }
}

/// Filter field, agent count and the new-agent button as one control.
struct HeaderCapsule: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            FilterField(embedded: true)
            Text("\(model.store.totalAgentCount)")
                .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                .padding(.horizontal, 9).frame(maxHeight: .infinity)
                .background(Palette.subtle)
                .help(model.store.archived.isEmpty ? "\(model.store.agents.count) agents"
                      : "\(model.store.agents.count) active, \(model.store.archived.count) archived")
            Button { model.showNewAgent = true } label: {
                Image(systemName: "plus").font(Typo.ui(size: 12, weight: .semibold)).foregroundStyle(.white) // icon-ok: on the accent button
                    .padding(.horizontal, 10).frame(maxHeight: .infinity)
                    .background(Color.accentColor)
            }
            .buttonStyle(.plain)
            .help("New agent (⌘N)")
        }
        .frame(height: 26 * max(1, FontSettings.shared.scale))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Palette.line))
    }
}

/// Shows while Dashy really holds the keep-awake assertion: the setting is on and an agent is working or has background tasks or subagents running. Just a label: turning it off is in Settings → General.
struct AwakePill: View {
    var body: some View {
        if let awake = AppDelegate.shared?.awake, awake.isHolding {
            HStack(spacing: 4) {
                Image(systemName: "moon.fill").font(Typo.ui(size: 10))
                Text("awake")
            }
            .font(Typo.ui(size: 11.5)).foregroundStyle(Palette.work)
            .padding(.horizontal, 8).padding(.vertical, 2.5)
            .background(Palette.work.opacity(0.12), in: Capsule())
            .help("Dashy is keeping the Mac awake while agents work. Change this in Settings → General.")
        }
    }
}

/// A star that bookmarks a chat. A bookmark survives archiving, so a chat can be closed and still found.
/// Pins an open agent to the top of Overview. Faint outline on hover, solid when pinned.
struct PinButton: View {
    let id: UUID
    var on: Bool
    var show: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        if show {
            IconButton(on ? "pin.fill" : "pin", help: on ? "Pinned. Click to unpin." : "Pin to the top", size: .small, role: on ? .tint(Palette.need) : .faint) { model.store.setPinned(id, !on) }
        }
    }
}

/// How long an agent has been around, for the long runs that get pinned: "6h 12m".
struct RunTime: View {
    let since: Date

    var body: some View {
        Ticking(interval: 30) { now in
            let m = max(0, Int(now.timeIntervalSince(since) / 60))
            Text(m >= 1440 ? "\(m / 1440)d \(m % 1440 / 60)h" : m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m")
                .font(Typo.mono(size: 10.5)).foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .background(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.secondary.opacity(0.3)))
                .lineLimit(1).fixedSize()
        }
    }
}

struct BookmarkStar: View {
    let id: UUID
    var on: Bool
    /// Show the outline when not bookmarked (the archived card), instead of nothing.
    var always = false
    @Environment(AppModel.self) private var model

    var body: some View {
        if on || always {
            IconButton(on ? "star.fill" : "star", help: on ? "Bookmarked. Click to remove." : "Bookmark this chat", size: .small, role: on ? .tint(Palette.need) : .faint) { model.store.setBookmarked(id, !on) }
        }
    }
}

/// Read-only transcript of an archived agent in the right pane, built from its session log into a throwaway session.
struct ArchivedTranscriptPane: View {
    let record: AgentRecord
    @Environment(AppModel.self) private var model
    @ViewState private var session: AgentSession?
    @ViewState private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "archivebox").foregroundStyle(.secondary)
                Text(record.title).font(Typo.ui(size: 14, weight: .semibold)).lineLimit(1)
                Spacer()
                Button("Restore") { model.store.unarchive(record.id); model.viewedArchived = nil }
                    .buttonStyle(.dashy).controlSize(.small)
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            Divider()
            if let s = session, !s.entries.isEmpty {
                TranscriptView(agent: s, compact: true)
            } else {
                Text(loaded ? "No session log" : "Loading…").font(Typo.ui(size: 12)).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: record.id) {
            guard let sid = record.sessionId else { loaded = true; return }
            let cwd = record.cwd
            let preview = await Task.detached(priority: .userInitiated) {
                SessionLog.preview(sessionId: sid, cwd: cwd)
            }.value
            if let preview {
                let s = AgentSession(record: record)
                s.applyPreview(preview)
                session = s
            }
            loaded = true
        }
    }
}
