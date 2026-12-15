import AppKit
import DashyCore
import Observation
import SwiftUI

enum ReviewTab: String, CaseIterable, Identifiable {
    case review = "Review", files = "Files"
    var id: String { rawValue }
}

/// Unsent text per agent. Each agent's draft is its own observed box, so typing in one card's field
/// only re-renders the views reading that agent's draft (a plain dictionary invalidated every card).
@MainActor
final class Drafts {
    @Observable final class Box { var text = "" }
    private var boxes: [UUID: Box] = [:]

    private func box(_ id: UUID) -> Box {
        if let b = boxes[id] { return b }
        let b = Box()
        boxes[id] = b
        return b
    }

    /// nil when there's no draft, like a dictionary lookup.
    subscript(id: UUID) -> String? {
        get { let t = box(id).text; return t.isEmpty ? nil : t }
        set { if box(id).text != (newValue ?? "") { box(id).text = newValue ?? "" } }
    }
}

/// UI state shared across the window, menu bar and commands.
@MainActor
@Observable
final class AppModel {
    let store: AgentStore
    /// Reads one agent message aloud at a time (Listen on a reply, the voice preview in Settings).
    let narrator = Narrator()
    /// Files shared to a phone or tablet through a QR code (the popup's Share button).
    let fileShare = FileShare(peleScript: { MermaidRenderer.script })
    private var speechWarmed = false
    /// An agent opened full-window (double-click in Overview); nil shows Overview.
    var expandedId: UUID? {
        // Switching the full-window view to another agent lands on the tab that agent's review was left on.
        didSet { if reviewOpen, let id = expandedId, id != oldValue { reviewTab = reviewTabs[id] ?? .review } }
    }
    var showNewAgent = false {
        didSet { if showNewAgent { Perf.mark("new agent sheet") } }
    }
    /// What Overview lists: active agents, the schedules (and the selected one's runs), archived agents, or bookmarked ones (open and archived).
    enum OverviewMode { case agents, schedules, archived, bookmarks, board }
    var overviewMode: OverviewMode = .agents
    /// The board entry highlighted in the Board view; the right pane reads it.
    var selectedBoardId: UUID?
    /// Board filters: only unread entries; also the ones marked done.
    var boardUnreadOnly = false
    var boardShowDone = false

    /// The board entries Overview lists: newest activity first, narrowed by the filter box and the pills.
    var boardVisible: [BoardEntry] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        return store.boardSorted.filter { e in
            (boardShowDone || !e.done) && (!boardUnreadOnly || e.unread)
                && (q.isEmpty || e.title.lowercased().contains(q) || e.summary.lowercased().contains(q) || e.body.lowercased().contains(q) || e.agentTitle.lowercased().contains(q))
        }
    }

    /// Show one board entry (a notification click, a link).
    func showBoard(_ id: UUID) {
        collapse()
        overviewMode = .board
        selectedBoardId = id
        overviewPaneOpen = true
    }
    /// The schedule highlighted in the Schedules view; the right pane shows it.
    var selectedScheduleId: UUID?
    /// The schedule whose card is being edited in place (✎, double-click, or E on the selected card).
    var editingScheduleId: UUID?
    /// The planned agent whose card is being edited in place (Edit, or E on the selected card).
    var editingPlannedId: UUID?
    /// Writes a planned prompt that is still being typed, so Start doesn't use the older stored text.
    @ObservationIgnored var plannedCommits: [UUID: () -> Void] = [:]
    /// Start a planned agent, closing its card editor first.
    func startPlanned(_ a: AgentSession, mode: String? = nil) {
        plannedCommits[a.id]?()
        if editingPlannedId == a.id { editingPlannedId = nil }
        store.startPlanned(a, mode: mode)
    }
    /// Open the New Agent sheet already set to repeat.
    var newAgentRepeats = false

    /// Show a schedule (and its runs) in Overview.
    func showSchedule(_ id: UUID) {
        collapse()
        overviewMode = .schedules
        selectedScheduleId = id
        overviewPaneOpen = true
    }
    var newAgentPrefillProject: String?
    /// A `dashy://new` link waiting for the New Agent sheet to read it (the sheet clears it).
    var linkPrefill: LinkNew?
    /// The New Agent sheet's prompt when it closed without starting (Esc, Cancel) or the start failed; the next
    /// open puts it back, unless a link brings its own prompt. Cleared once an agent or schedule is made from it.
    var newAgentDraft: String?
    /// The link named a folder that exists, so the sheet opens on the message step with it chosen.
    var linkStartsAtMessage = false
    /// Agents whose composer text came from a `dashy://send` link, so the composer can say so until it's sent or cleared.
    var linkDrafts: Set<UUID> = []

    /// Handle a `dashy://` link. Nothing starts or sends by itself: `new` opens the pre-filled sheet and
    /// `send` fills the agent's composer, so you review it and press ↩. Problems show in the error alert.
    func handleLink(_ url: URL) {
        do {
            switch try LinkRouter.parse(url) {
            case .new(let l):
                // The sheet reads `linkPrefill` only as it opens, so a link arriving while it (or another sheet) is up
                // would be dropped and then pre-fill the next ⌘N. Refuse it instead, as `quick` does.
                guard !showNewAgent, NSApp.keyWindow?.attachedSheet == nil else {
                    throw LinkError("Close the open sheet first, then use the link again")
                }
                linkPrefill = l
                // A folder that's gone is called out in the sheet, which then asks you to pick one.
                let path = l.project.map { ($0 as NSString).expandingTildeInPath }
                newAgentPrefillProject = path.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
                linkStartsAtMessage = newAgentPrefillProject != nil
                showNewAgent = true
            case .quick(let prompt):
                // ⌘K in start mode with the text filled in: ↩ lets the helper decide, ⌘↩ makes an agent card. Nothing
                // runs until you press it. Text you were already typing stays, with the link's text on a new line.
                let existing = switcherOpen ? switcherQuery.trimmingCharacters(in: .whitespacesAndNewlines) : ""
                openQuickStart(text: existing.isEmpty ? prompt : existing + "\n" + prompt)
                guard quickStartOpen else { throw LinkError("Close the open sheet first, then use the link again") }
                quickStartFromLink = true
            case .send(let ref, let text):
                let a = try linkedAgent(ref)
                let existing = drafts[a.id] ?? ""
                drafts[a.id] = existing.isEmpty ? text : existing + "\n" + text
                linkDrafts.insert(a.id)
                filePopupState = nil  // a link sent from the file popup: close it so the filled composer is visible
                focus(a)
            case .open(let ref, let tab):
                let a = try linkedAgent(ref)
                focus(a)
                if let tab { agentTabs[a.id] = tab == "widgets" ? .widgets : tab == "files" ? .files : .thread }
            }
        } catch {
            store.lastError = "Couldn't use this link: \(error)"
        }
    }

    private func linkedAgent(_ ref: String) throws -> AgentSession {
        let roots = store.agents.filter { !$0.isSubagent }
        let id = try LinkRouter.match(ref, in: roots.map { ($0.id, $0.title) })
        guard let a = roots.first(where: { $0.id == id }) else { throw LinkError("No agent matches \"\(ref)\"") }
        return a
    }
    /// Review screen inside the full-window view.
    var reviewOpen = false {
        // Opening the review lands on the tab it was left on for that agent.
        didSet { if reviewOpen && !oldValue, let id = expandedId { reviewTab = reviewTabs[id] ?? .review } }
    }
    /// Each agent's review state (commit, file, folds, scroll positions), kept while the app runs so leaving to Overview and coming back changes nothing.
    @ObservationIgnored var reviewStates: [UUID: ReviewState] = [:]
    /// The tab (Review or Files) each agent's review was left on.
    @ObservationIgnored var reviewTabs: [UUID: ReviewTab] = [:]
    /// The image viewer (zoom, pan, step through the thread's images) over the window.
    var imageViewer: ImageViewerState?
    /// The review whose open file is shown in the popup sheet (from a diff's file button or a path in the chat).
    var filePopupState: ReviewState?
    /// The subagent whose thread is open in a sheet.
    var viewedSubagent: AgentSession?
    /// The archived agent whose session log is open, read-only, in a sheet.
    var viewedArchived: AgentRecord?
    /// The tab open under each agent's title (Thread when absent or when the tab has nothing to show any more).
    var agentTabs: [UUID: AgentTab] = [:]
    /// The subagent whose thread is open inside the Subagents tab of an agent.
    var openSubagent: [UUID: UUID] = [:]
    /// The background process selected in the Background tab of an agent (an adapter task id).
    var openProcess: [UUID: String] = [:]
    var reviewTab: ReviewTab = .review {
        didSet { if reviewOpen, let id = expandedId { reviewTabs[id] = reviewTab } }
    }
    var terminalOpen: Set<UUID> = []
    /// Height of the bottom terminal drawer, dragged by its grip and kept across launches.
    var terminalHeight: CGFloat = {
        let v = UserDefaults.standard.double(forKey: "terminalHeight")
        return v >= 120 ? CGFloat(v) : 300
    }() {
        didSet { UserDefaults.standard.set(Double(terminalHeight), forKey: "terminalHeight") }
    }
    // MARK: Notes drawer (⇧⌘J)
    var notes = NoteStore(directory: DashyPaths.appSupport.appendingPathComponent("notes", isDirectory: true))
    var notesOpen = false
    var selectedNoteId: String?
    /// Bump to put the caret in the open note.
    var notesFocusToken = 0
    /// The caret was in the drawer's note when the app lost focus.
    var notesHadFocus = false
    var notesHeight: CGFloat = {
        let v = UserDefaults.standard.double(forKey: "notesHeight")
        return v >= 140 ? CGFloat(v) : 280
    }() {
        didSet { UserDefaults.standard.set(Double(notesHeight), forKey: "notesHeight") }
    }
    /// The ⌘P search over notes (title and text).
    var notesSwitcherOpen = false
    var notesQuery = ""
    var notesCursor = 0
    var notesSwitcherToken = 0
    var notesLanguageOpen = false
    /// Markdown notes shown rendered instead of as source.
    var notesPreview = false
    /// Notes open in a window of their own. The drawer keeps them as tabs, marked ↗.
    var poppedNotes: Set<String> = []
    @ObservationIgnored private var notesPoll: Task<Void, Never>?

    /// ⇧⌘J: opens on the note you were last on (or the newest tab, or a fresh one). With the drawer open but
    /// the caret elsewhere it moves the caret into the note; with the caret already there it closes.
    func toggleNotes() {
        if notesOpen {
            if let window = NSApp.keyWindow, let editor = Self.notesEditor(in: window.contentView), window.firstResponder !== editor {
                window.makeFirstResponder(editor)
                return
            }
            closeNotes()
            return
        }
        notes.reload()
        openNotes(selecting: notes.lastOpened ?? notes.visibleTabs.last ?? notes.emptyOrNew())
    }

    private static func notesEditor(in view: NSView?) -> NotesTextView? {
        guard let view else { return nil }
        if let tv = view as? NotesTextView { return tv }
        for sub in view.subviews { if let found = notesEditor(in: sub) { return found } }
        return nil
    }

    /// Opens the drawer on a note (a click on a chip of the bottom strip).
    func openNotes(selecting id: String) {
        notesOpen = true
        selectNote(id)
        startNotesPoll()
    }

    /// Notes edited in another editor (or by an agent) show up while the drawer or a note window is open.
    private func startNotesPoll() {
        notesPoll?.cancel()
        notesPoll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, self.notesOpen || !self.poppedNotes.isEmpty else { return }
                await self.notes.reloadInBackground()
            }
        }
    }

    private func pruneNotes(keeping id: String? = nil) { notes.pruneEmpty(keeping: id, alsoKeeping: poppedNotes) }

    func closeNotes() {
        notes.flush()
        pruneNotes()
        notesOpen = false
        closeNotesSwitcher(refocus: false)
        overviewFocusToken += 1
    }

    /// Opens a note in a window of its own (a new one, or the one it already has, brought forward).
    func popOutNote(_ id: String, openWindow: () -> Void) {
        notes.flush()
        openWindow()
    }

    func noteWindowOpened(_ id: String) {
        poppedNotes.insert(id)
        startNotesPoll()
    }

    func noteWindowClosed(_ id: String) {
        poppedNotes.remove(id)
        notes.flush()
        pruneNotes()
    }

    /// A fresh note (an empty one is reused). With a title, that is its first line. `open` also opens the drawer.
    func newNote(titled title: String = "", open: Bool = false) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = trimmed.isEmpty ? notes.emptyOrNew() : notes.create(text: "# \(trimmed)\n\n")
        closeNotesSwitcher(refocus: false)
        if open && !notesOpen { openNotes(selecting: id) } else { selectNote(id) }
    }

    func selectNote(_ id: String) {
        pruneNotes(keeping: id)
        selectedNoteId = id
        notes.openTab(id)
        notesFocusToken += 1
    }

    /// Closes a tab; the note stays and can be found again with ⌘P. Closing the open one moves to its neighbour.
    func closeNoteTab(_ id: String) {
        let tabs = notes.visibleTabs
        notes.closeTab(id)
        guard id == selectedNoteId else { return }
        let next = tabs.firstIndex(of: id).flatMap { i in tabs.indices.contains(i + 1) ? tabs[i + 1] : (i > 0 ? tabs[i - 1] : nil) }
        selectNote(next ?? notes.emptyOrNew())
    }

    /// ⌘[ and ⌘] with the caret in a note: the previous or next tab, wrapping around.
    func stepNote(_ step: Int) {
        let tabs = notes.visibleTabs
        guard tabs.count > 1, let id = selectedNoteId, let i = tabs.firstIndex(of: id) else { return }
        selectNote(tabs[(i + step + tabs.count) % tabs.count])
    }

    /// Whether the caret is in the drawer's note editor (not a note's own window).
    static var caretInDrawerNote: Bool {
        guard let w = NSApp.keyWindow, !(w.identifier?.rawValue.lowercased().contains("note") ?? false) else { return false }
        return w.firstResponder is NotesTextView
    }

    /// ⌘W with the caret in a note.
    func closeCurrentNoteTab() {
        guard let id = selectedNoteId else { return }
        if notes.isPinned(id) { return }
        closeNoteTab(id)
    }

    func deleteNote(_ id: String) {
        let tabs = notes.visibleTabs
        notes.delete(id)
        guard id == selectedNoteId else { return }
        let next = tabs.firstIndex(of: id).flatMap { i in tabs.indices.contains(i + 1) ? tabs[i + 1] : (i > 0 ? tabs[i - 1] : nil) }
        selectNote(next.flatMap { notes.note($0) != nil ? $0 : nil } ?? notes.visibleTabs.first ?? notes.emptyOrNew())
    }

    func toggleNotesSwitcher() {
        if notesSwitcherOpen { closeNotesSwitcher() } else {
            notesQuery = ""
            notesCursor = 0
            notesSwitcherOpen = true
            notesSwitcherToken += 1
        }
    }

    func closeNotesSwitcher(refocus: Bool = true) {
        guard notesSwitcherOpen else { return }
        notesSwitcherOpen = false
        if refocus { notesFocusToken += 1 }
    }

    /// The highlighted card in Overview, which the right pane shows. Same as the store's selection.
    var overviewCursor: UUID? {
        get { store.selectedId }
        set { select(newValue) }
    }
    /// Bump to give keyboard focus back to the Overview grid (e.g. Esc in a card's message box).
    var overviewFocusToken = 0
    /// Agents whose terminals are in a pop-out window.
    var poppedOut: Set<UUID> = []
    /// Agents whose chat is in a pop-out window.
    var poppedChats: Set<UUID> = []
    /// The right pane (the highlighted agent), in Overview and beside Review.
    var overviewPaneOpen = true
    /// The same pane beside Review. Separate, so hiding it there doesn't leave Overview without its chat.
    var reviewPaneOpen = true
    /// Width of the right pane, dragged by its handle (double-click resets it) and kept across launches.
    static let defaultPaneWidth: CGFloat = 520
    var paneWidth: CGFloat = {
        let v = UserDefaults.standard.double(forKey: "paneWidth")
        return v >= 380 ? CGFloat(min(v, 1000)) : AppModel.defaultPaneWidth
    }() {
        didSet { UserDefaults.standard.set(Double(paneWidth), forKey: "paneWidth") }
    }
    var filter = ""
    /// Overview's State, Project and Tag pills, and whether the Pinned section is folded. Here rather than in the
    /// view so `reveal` can drop the ones hiding an agent.
    var overviewState: AgentStore.Group?
    var overviewProject: String?
    var overviewTag: String?
    /// The Provider pill (only listed once more than one provider is on).
    var overviewProvider: ProviderID?
    /// The "Near budget" pill: only agents close to or past a budget cap.
    var overviewNearBudget = false
    var pinnedCollapsed = false
    /// Folded sections of a grouped sort (`AgentStore.SortSection.id`). Not persisted.
    var collapsedSections: Set<String> = []
    /// The Later section at the bottom of Agents (snoozed and timed planned agents) is folded until opened. Not persisted.
    var laterOpen = false
    /// The pills and the ⇧⌘F text as one value.
    var overviewFilters: OverviewFilters {
        OverviewFilters(state: overviewState, project: overviewProject, tag: overviewTag, text: filter, nearBudget: overviewNearBudget, provider: overviewProvider)
    }
    /// The Agents tab's Sort menu, kept in settings (Manual is stored as nil).
    var overviewSort: AgentStore.Sort {
        get { store.settings.overviewSort.flatMap(AgentStore.Sort.init(rawValue:)) ?? .manual }
        set { store.settings.overviewSort = newValue == .manual ? nil : newValue.rawValue }
    }

    /// The projects a tab can be filtered to: only those with something in it.
    func overviewProjectOptions(for mode: OverviewMode) -> [String] {
        let paths: [String]
        switch mode {
        case .archived: paths = store.archived.map(\.projectPath)
        case .schedules: paths = store.schedules.map(\.projectPath)
        case .board: paths = []
        case .bookmarks: paths = store.bookmarkedActive.map(\.record.projectPath) + store.archived.filter(\.isBookmarked).map(\.projectPath)
        case .agents: paths = store.agents.map(\.record.projectPath)
        }
        return Array(Set(paths)).sorted()
    }

    /// The tags a tab can be filtered to: only those in use there.
    func overviewTagOptions(for mode: OverviewMode) -> [String] {
        let tags: [String?]
        switch mode {
        case .archived: tags = store.archived.map(\.tag)
        case .schedules, .board: tags = []
        case .bookmarks: tags = store.bookmarkedActive.map(\.record.tag) + store.archived.filter(\.isBookmarked).map(\.tag)
        case .agents: tags = store.agents.map(\.record.tag)
        }
        return Array(Set(tags.compactMap { $0 })).sorted()
    }
    var composerFocusToken = 0
    var filterFocusToken = 0
    var isActive = true
    /// Unsent composer text per agent, kept across agent switches.
    let drafts = Drafts()
    /// A commit an agent asked the Review to show; the review state takes it (and clears it) once it is on screen.
    var reviewPick: ReviewPick?

    struct ReviewPick: Equatable {
        var agent: UUID
        var repo: String
        var commit: String
        var token: Int
    }

    /// A file an agent asked the Review's Files tab to open (open_file, show_comment); taken and cleared like `reviewPick`.
    var filePick: FilePick?

    struct FilePick: Equatable {
        var agent: UUID
        var repo: String
        var path: String
        var line: Int?
        var endLine: Int?
        var token: Int
    }

    /// Unsent attachments per agent, kept alongside the draft.
    var attachments: [UUID: [Attachment]] = [:]

    /// The /btw side chat open over each agent's pane (a new one, or an earlier one being read), by agent id.
    var sideChats: [UUID: SideChat] = [:]

    /// `/btw question`: ask a throwaway fork of the agent. Reuses the open chat for a follow-up. A bare `/btw`
    /// just opens the card (nothing is forked until a question is asked).
    func askSideQuestion(_ a: AgentSession, _ question: String) {
        let chat = sideChats[a.id] ?? openSideChat(a)
        if !question.isEmpty { Task { await chat.ask(question) } }
    }

    /// The card with a new, empty chat. An open chat is saved and closed first.
    @discardableResult
    func openSideChat(_ a: AgentSession, resuming record: SideChatRecord? = nil) -> SideChat {
        sideChats.removeValue(forKey: a.id)?.close()
        let chat = store.makeSideChat(a, resuming: record)
        sideChats[a.id] = chat
        return chat
    }

    func closeSideChat(_ id: UUID) {
        sideChats.removeValue(forKey: id)?.close()
    }

    init(store: AgentStore) {
        self.store = store
        self.health = HealthModel(store: store)
        store.notes = notes
        store.onSendFailed = { [weak self] s, text in
            // Don't lose what you typed when the agent couldn't start.
            guard let self else { return }
            let existing = self.drafts[s.id] ?? ""
            self.drafts[s.id] = existing.isEmpty ? text : existing + "\n" + text
        }
        store.onOpen = { [weak self] s, target in
            guard let self else { return }
            switch target {
            case "agent": self.focus(s)
            case "review": self.openReview(s)
            default:
                // A tab switch only changes what the agent's own view shows; it never moves the window.
                let tab: AgentTab = target == "widgets" ? .widgets : target == "files" ? .files : .thread
                self.agentTabs[s.id] = tab
            }
        }
        store.onOpenCode = { [weak self] s, repo, path, line, endLine in
            // The agent wants you to read a file or comment: open its Review on the Files tab and let the state take it.
            guard let self else { return }
            self.openReview(s)
            self.reviewTab = .files
            self.filePick = FilePick(agent: s.id, repo: repo, path: path, line: line, endLine: endLine,
                                     token: (self.filePick?.token ?? 0) + 1)
        }
        store.onShowCommit = { [weak self] s, repo, commit in
            // The agent picked a commit for you to review: open its Review and let the review state select it.
            guard let self else { return }
            self.openReview(s)
            self.reviewTab = .review
            self.reviewPick = ReviewPick(agent: s.id, repo: repo, commit: commit, token: (self.reviewPick?.token ?? 0) + 1)
        }
        store.onTurnEnd = { [weak self] s, _ in
            // A turn that ends while you're looking at it isn't "unread".
            guard let self else { return }
            if self.isActive, self.isShowing(s) { s.markRead() }
            // A turn that answered a board reply without board_reply: its last message is the answer.
            self.store.boardTurnEnded(s)
            // Archive was asked for mid-turn: do it now that the turn is over.
            if self.archiveWhenDone.remove(s.id) != nil { self.archive(s, removeWorkspace: false) }
        }
        // Sending it something new means you want it to keep going.
        store.onUserSend = { [weak self] s in self?.archiveWhenDone.remove(s.id) }
        // Another session of a card took its place on screen: a subagent opened from the old one is gone from the new.
        store.onForegroundSwap = { [weak self] old, new in
            self?.openSubagent[new.id] = nil
            if let v = self?.viewedSubagent, old.descendants.contains(where: { $0.session === v }) { self?.viewedSubagent = nil }
        }
        // The agent decided it is finished (archive_when_done): same path as the card's "archive when done".
        store.onArchiveWhenDone = { [weak self] s in self?.archiveWhenDone.insert(s.id) }
    }

    /// Cut an agent's conversation back at a transcript entry. A rewound user message returns to its composer.
    func rewind(_ s: AgentSession, at entryId: String) {
        guard !s.isRewinding else { return }
        Task {
            do {
                if let text = try await store.rewind(s, at: entryId), !text.isEmpty {
                    let existing = drafts[s.id] ?? ""
                    drafts[s.id] = existing.isEmpty ? text : existing + "\n" + text
                    composerFocusToken += 1
                }
            } catch {
                store.lastError = "Couldn't rewind: \((error as? ACPError)?.message ?? "\(error)")"
            }
        }
    }

    /// A new version of the card that ends at a message, without putting your text back in the box (that is Rewind).
    func forkHere(_ s: AgentSession, at entryId: String) {
        guard !s.isRewinding else { return }
        Task {
            do { _ = try await store.rewind(s, at: entryId, kind: .fork) } catch {
                store.lastError = "Couldn't fork: \((error as? ACPError)?.message ?? (error as? ControlError)?.message ?? "\(error)")"
            }
        }
    }

    /// Replace everything after an agent message with a summary the agent writes. The summary shows in the chat
    /// and goes to the agent with the next message.
    func summarize(_ s: AgentSession, from entryId: String) {
        Task {
            do {
                try await store.summarize(s, from: entryId)
            } catch {
                store.lastError = "Couldn't summarize: \((error as? ACPError)?.message ?? "\(error)")"
            }
        }
    }

    /// Compact the conversation now. The compaction row shows in the chat and can be undone.
    func compact(_ s: AgentSession) {
        Task {
            do { try await store.compact(s) } catch {
                store.lastError = "Couldn't compact: \((error as? ACPError)?.message ?? "\(error)")"
            }
        }
    }

    /// Bring back the full history from before a compaction, or go back to the compacted one.
    func undoCompaction(_ s: AgentSession, id: String) {
        Task {
            do { try await store.undoCompaction(s, id: id) } catch {
                store.lastError = "Couldn't undo the compaction: \((error as? ACPError)?.message ?? "\(error)")"
            }
        }
    }

    func redoCompaction(_ s: AgentSession, id: String) {
        Task {
            do { try await store.redoCompaction(s, id: id) } catch {
                store.lastError = "Couldn't redo the compaction: \((error as? ACPError)?.message ?? "\(error)")"
            }
        }
    }

    var selected: AgentSession? { store.selected }
    var expanded: AgentSession? { store.agent(expandedId) }

    /// The agent is on screen: in a chat window of its own, in the right pane or full-window.
    func isShowing(_ s: AgentSession) -> Bool {
        OverviewNav.isShowing((s.parent ?? s).id, expanded: expandedId, paneOpen: overviewPaneOpen,
                              selected: store.selectedId, popped: poppedChats)
    }

    /// Selecting doesn't start an agent; a stopped one shows its session-log preview
    /// until you send a message or press Resume.
    func select(_ id: UUID?) {
        if id != store.selectedId {
            Perf.mark("select")
            if !navigating, let old = store.selectedId, id != nil {
                navBack.append(old)
                if navBack.count > 50 { navBack.removeFirst() }
                navForward = []
            }
        }
        store.selectedId = id
        guard let a = store.agent(id) else { return }
        a.markRead()
    }

    /// Agents visited before and after the current one (⌥⌘← and ⌥⌘→), like a browser's history.
    private var navBack: [UUID] = []
    private var navForward: [UUID] = []
    private var navigating = false
    /// What Overview lists right now, in order (filters and sort applied). Kept by OverviewView.
    var visibleAgentIds: [UUID] = []

    /// The agents ⌘1–⌘9 and archiving's "next card" work on: Overview's list, or all agents when a full-window view hides it.
    private var navigableIds: [UUID] {
        expandedId == nil && !visibleAgentIds.isEmpty ? visibleAgentIds : store.ordered.map(\.id)
    }

    /// Overview's list changed (a filter, a tab, an agent came or went). The pane shows the highlighted card and
    /// ⌘W, ⌘D, ⌘. and pin act on it, so a highlight that is no longer listed moves to the first card (none when
    /// nothing is listed). Board, Schedules and Archived list no agents and leave it alone.
    func overviewListed(_ ids: [UUID]) {
        if visibleAgentIds != ids { visibleAgentIds = ids }
        guard overviewMode == .agents || overviewMode == .bookmarks else { return }
        let next = OverviewNav.cursor(store.selectedId, listed: ids)
        if next != store.selectedId { select(next) }
    }

    /// Select an agent and make sure Overview lists it: on its tab (Bookmarks stays when it is bookmarked; otherwise
    /// Agents, with the Later section open for a snoozed agent) and without the filters that hide it. ⌘J, ⌘K, the palette, the menu
    /// bar, notifications and links all come through here, also when the agent is already the selected one.
    func reveal(_ a: AgentSession) {
        let root = a.parent ?? a
        let home: OverviewMode = .agents
        if root.record.isSnoozed, overviewMode != .bookmarks || !root.record.isBookmarked { laterOpen = true }
        if overviewMode != home, !(overviewMode == .bookmarks && root.record.isBookmarked) { overviewMode = home }
        var f = overviewFilters
        f.clear(hiding: root, stateApplies: overviewMode == .agents)
        if overviewState != f.state { overviewState = f.state }
        if overviewProject != f.project { overviewProject = f.project }
        if overviewTag != f.tag { overviewTag = f.tag }
        if overviewProvider != f.provider { overviewProvider = f.provider }
        if overviewNearBudget != f.nearBudget { overviewNearBudget = f.nearBudget }
        if filter != f.text { filter = f.text }
        if root.record.isPinned, pinnedCollapsed, overviewMode == .agents { pinnedCollapsed = false }
        if overviewMode == .agents, !collapsedSections.isEmpty {
            collapsedSections.remove("project:\(root.record.projectPath)")
            collapsedSections.remove("status:\(AgentStore.group(for: root.state).rawValue)")
        }
        select(root.id)
        if expandedId != nil { expandedId = root.id }
    }

    /// The "Clear filters" button of an empty Overview tab: the pills, the ⇧⌘F text and the Board's Unread pill.
    func clearOverviewFilters() {
        overviewState = nil
        overviewProject = nil
        overviewTag = nil
        overviewProvider = nil
        overviewNearBudget = false
        filter = ""
        boardUnreadOnly = false
    }

    /// What the ⇧⌘F field searches in the open tab, as its placeholder.
    var filterPlaceholder: String {
        switch overviewMode {
        case .agents: return "Filter agents"
        case .bookmarks: return "Filter bookmarks"
        case .schedules: return "Filter schedules"
        case .archived: return "Filter archived"
        case .board: return "Filter the board"
        }
    }

    private func go(to id: UUID) {
        if let a = store.agent(id) { reveal(a) } else { select(id) }
        composerFocusToken += 1
    }

    func goBack() { step(&navBack, pushingTo: &navForward) }
    func goForward() { step(&navForward, pushingTo: &navBack) }

    private func step(_ from: inout [UUID], pushingTo other: inout [UUID]) {
        while let id = from.popLast() {
            guard store.agents.contains(where: { $0.id == id }) else { continue }
            if let cur = store.selectedId { other.append(cur) }
            navigating = true
            go(to: id)
            navigating = false
            return
        }
    }

    /// ⌘[ / ⌘] and ⌘1–9 on Snoozed, Bookmarks, Schedules and Archived (OverviewView walks that tab's own cards, the
    /// way the arrow keys do). The token is bumped for each press.
    var cardJump = (token: 0, jump: OverviewNav.Jump.by(1))

    /// Whether ⌘[ / ⌘] and ⌘1–9 go to the open tab's own cards (`cardJump`) rather than to agents: on those tabs,
    /// while Overview shows. The Agents tab, the Board and the full-window view keep walking the agents.
    private var tabWalksOwnCards: Bool {
        guard expandedId == nil else { return false }
        switch overviewMode {
        case .bookmarks, .schedules, .archived: return true
        case .agents, .board: return false
        }
    }

    /// ⌘[ and ⌘]: the previous or next card.
    func stepCard(_ delta: Int) {
        if tabWalksOwnCards { cardJump = (cardJump.token + 1, .by(delta)); return }
        let ids = navigableIds
        guard !ids.isEmpty else { return }
        guard let i = ids.firstIndex(where: { $0 == store.selectedId }) else { go(to: ids[0]); return }
        go(to: ids[max(0, min(ids.count - 1, i + delta))])
    }

    /// ⇧⌘1–⇧⌘4: switch Overview tab.
    func showTab(_ mode: OverviewMode) {
        collapse()
        overviewMode = mode
    }

    /// ⇧⌘2: the Agents tab with the Later section open.
    func showLater() {
        showTab(.agents)
        laterOpen = true
    }

    /// ⌘1–⌘9: the nth card.
    func jump(toCard n: Int) {
        if tabWalksOwnCards { cardJump = (cardJump.token + 1, .nth(n)); return }
        let ids = navigableIds
        guard n >= 1, n <= ids.count else { return }
        go(to: ids[n - 1])
    }

    /// Show an agent in the right pane (or the full-window view if one is open) and put the cursor in its composer.
    func focus(_ a: AgentSession) {
        reveal(a)
        overviewPaneOpen = true
        composerFocusToken += 1
    }

    /// Enter in the ⇧⌘F filter: focus the composer of the highlighted card, or the first match.
    func focusFilteredAgent() {
        let id = visibleAgentIds.first { $0 == overviewCursor } ?? visibleAgentIds.first
        guard let a = store.agent(id) else { overviewFocusToken += 1; return }
        overviewCursor = a.id
        focus(a)
    }

    /// The agent's review state, made on first use and kept (also by the file popup, which can open before any Review).
    func reviewState(for agent: AgentSession) -> ReviewState {
        if let kept = reviewStates[agent.id] { return kept }
        let cwd = agent.record.cwd
        let fresh = ReviewState(agent: agent, store: store, primaryRoot: VCSDetector.root(of: cwd)?.root ?? cwd)
        // Let go of the reviews of agents that were archived or deleted since (their diffs, colours and lines).
        let live = Set(store.agents.map(\.id))
        reviewStates = reviewStates.filter { live.contains($0.key) }
        reviewStates[agent.id] = fresh
        return fresh
    }

    /// Shows a file in the popup sheet (the Review's file viewer) without leaving the current view.
    func openFilePopup(_ state: ReviewState, repo: String, path: String, line: Int? = nil, endLine: Int? = nil) {
        state.showFullFile(repo: repo, path: path, line: line, endLine: endLine)
        // Opened from chat before any Review: the repositories (for the file's VCS) aren't read yet.
        if state.repos.isEmpty { Task { await state.reload(quiet: true) } }
        filePopupState = state
    }

    /// Opens a file by absolute path in the popup (markdown and HTML render there). A file outside any
    /// repository falls back to the editor.
    func openFilePopup(agent: AgentSession, absolutePath: String) {
        let dir = (absolutePath as NSString).deletingLastPathComponent
        let root = VCSDetector.root(of: dir)?.root ?? agent.record.cwd
        guard absolutePath.hasPrefix(root + "/") else { openInEditor(absolutePath); return }
        openFilePopup(reviewState(for: agent.parent ?? agent), repo: root, path: String(absolutePath.dropFirst(root.count + 1)))
    }

    /// The popup's "Open in Files tab": the same file, in the agent's Review.
    func openFilePopupInFiles() {
        guard let s = filePopupState else { return }
        filePopupState = nil
        openReview(s.agent)
        reviewTab = .files
    }

    /// Open an agent's Review: the one full-window view, with the chat pane still on the right.
    func openReview(_ a: AgentSession) {
        let root = a.parent ?? a
        // Revealed too, so Overview lists it when you come back.
        reveal(root)
        expandedId = root.id
        reviewOpen = true
        composerFocusToken += 1
    }

    /// Back to Overview.
    func collapse() {
        expandedId = nil
        reviewOpen = false
        overviewFocusToken += 1
    }

    /// Agents waiting on you: a pending request or an error, the same grouping as the State pill, the menu bar
    /// and the switcher. The header's "N need you" counts these and ⌘J walks them.
    var needingYou: [AgentSession] { OverviewNav.needingYou(store.ordered) }

    /// Finished agents you haven't looked at, the one waiting longest first. The header's "N done" counts these and
    /// ⌘J walks them once nothing needs you. Selecting one marks it read, so it drops out as you go.
    var unreadAgents: [AgentSession] { OverviewNav.unread(store.ordered) }

    /// ⌘J: highlight the next agent waiting on you, or, when none is, the next finished one you haven't read (and
    /// switch the full-window view to it, if open).
    func jumpToNextNeedingYou() {
        let ordered = store.ordered
        let id = OverviewNav.nextJump(after: store.selectedId, waiting: OverviewNav.needingYou(ordered).map(\.id),
                                      unread: OverviewNav.unread(ordered).map(\.id))
        guard let a = store.agent(id) else { return }
        reveal(a)
        composerFocusToken += 1
    }

    /// The header's "N done" pill and the palette's "Next finished agent": the finished agent waiting longest.
    func jumpToNextFinished() {
        guard let id = OverviewNav.next(after: store.selectedId, in: unreadAgents.map(\.id)), let a = store.agent(id) else { return }
        reveal(a)
        composerFocusToken += 1
    }

    func toggleTerminal(_ a: AgentSession?) {
        guard let a, !poppedOut.contains(a.id) else { return }
        if terminalOpen.contains(a.id) { terminalOpen.remove(a.id) } else {
            terminalOpen.insert(a.id)
            TerminalManager.shared.focus(a)
        }
    }

    /// ⌘D. Review needs the width, so it opens in the full-window view.
    func toggleReview() {
        guard let a = expanded ?? selected else { return }
        if reviewOpen && expandedId == a.id {
            collapse()
        } else {
            openReview(a)
        }
    }

    func matchesFilter(_ a: AgentSession) -> Bool {
        a.matches(query: filter)
    }

    // MARK: Quick start (⌘K with no match)

    /// The start half of ⌘K: text that matches no agent or note goes to a helper that picks folder and settings,
    /// then an agent starts. The field is the switcher's (`switcherQuery`), so the text carries over as you type.
    var quickStartText: String {
        get { switcherQuery }
        set { switcherQuery = newValue }
    }
    /// ⌘K is showing the start panel (see `switcherStarting`).
    var quickStartOpen: Bool { switcherStarting }
    /// The panel's text came from a `dashy://quick` link; the panel says so until it closes.
    var quickStartFromLink = false
    var quickStartFocusToken = 0

    /// An answer the helper gave in the panel instead of starting an agent.
    struct QuickAnswer: Equatable { var question: String; var text: String; var sources: [String] }
    private(set) var quickStartAnswer: QuickAnswer?
    /// Every answer given since the panel opened; `quickStartAnswer` is the one on show (⌘↑ and ⌘↓ step through).
    private(set) var quickStartHistory: [QuickAnswer] = []
    /// The helper is working on a ↩ from the panel (the panel stays open for it).
    private(set) var quickStartThinking = false
    private(set) var quickStartError: String?
    /// What the helper is writing and doing while it works; the panel shows it in a small live area.
    private(set) var quickStartLive: AgentStore.QuickProgress?
    @ObservationIgnored private var quickStartAsk: Task<Void, Never>?

    /// A quick start in flight: the placeholder card in Overview. The helper picks (`picking`), then the card counts
    /// down so the pick can be changed (`countdown`), then the agent starts (`starting`) and the card goes away.
    @Observable @MainActor final class QuickStartJob: Identifiable {
        enum Phase: Equatable { case picking, countdown, starting, failed(String) }
        let id = UUID()
        let text: String
        var phase: Phase = .picking
        var plan = QuickStartPlan(projectPath: "")
        /// Added after the text in the prompt (an answer the helper gave before you made it an agent).
        var note: String?
        /// What the helper is doing while it picks ("Running gh pr view…").
        var activity = ""
        /// Whole seconds left; stops moving once `paused`.
        var secondsLeft = 10
        /// An edit pauses the countdown until Start.
        var paused = false
        /// Bookmark the agent as it is created.
        var starred = false
        @ObservationIgnored var task: Task<Void, Never>?
        init(text: String) { self.text = text }
        /// Any change to the pick stops the clock.
        func edit(_ change: (inout QuickStartPlan) -> Void) { change(&plan); paused = true }
    }

    private(set) var quickStartJobs: [QuickStartJob] = []

    /// Opens ⌘K straight in the start panel (a link, the palette's "Start an agent…", Cancel on a card).
    func openQuickStart(text: String = "") {
        if !switcherOpen { openSwitcher(query: text, start: true) } else if switcherTarget == nil {
            switcherForceStart = true
            if !text.isEmpty { switcherQuery = text }
            switcherFocusToken += 1
        }
    }

    private var quickStartDefaults: QuickStart.Defaults {
        let s = store.settings
        return QuickStart.Defaults(model: s.defaultModel, mode: s.defaultMode, effort: s.defaultEffort,
                                   isolation: s.defaultIsolation.flatMap(Isolation.init(rawValue:)) ?? .sameDirectory)
    }

    /// A job already in its countdown, for the snapshot scene.
    func addQuickStartDemo(text: String, plan: QuickStartPlan, secondsLeft: Int) {
        let job = QuickStartJob(text: text)
        job.plan = plan
        job.secondsLeft = secondsLeft
        job.phase = .countdown
        quickStartJobs.insert(job, at: 0)
    }

    /// A card for a task: the panel closes and the placeholder takes over (see `QuickStartJob`).
    private func addQuickStartJob(text: String, note: String? = nil, resolved: QuickStartPlan? = nil) {
        quickStartText = ""
        quickStartAnswer = nil
        quickStartHistory = []
        closeSwitcher(restoreFocus: true)
        let job = QuickStartJob(text: text)
        job.note = note
        quickStartJobs.insert(job, at: 0)
        runQuickStart(job, resolved: resolved)
    }

    /// ↩: the helper decides. A task becomes a card; a question is answered in the panel, which stays open.
    /// ⌘↩ (`forceAgent`): always a card. With an answer showing, ⌘↩ turns it into an agent that knows the answer.
    /// ⌘⇧↩ (`forceAnswer`): always answered in the panel, never a card.
    func commitQuickStart(forceAgent: Bool = false, forceAnswer: Bool = false) {
        let text = quickStartText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = quickStartAnswer, forceAgent, text.isEmpty {
            addQuickStartJob(text: a.question, note: "A quick answer was already given:\n\(a.text)")
            return
        }
        guard !text.isEmpty, !quickStartThinking else { return }
        if forceAgent { addQuickStartJob(text: text); return }
        let previous = (quickStartHistory.last ?? quickStartAnswer).map { (question: $0.question, answer: $0.text) }
        let defaults = quickStartDefaults
        let recents = store.recentProjects
        quickStartThinking = true
        quickStartError = nil
        quickStartLive = nil
        quickStartAsk = Task { [self] in
            do {
                let scanned = await Task.detached { ProjectIndex.scan() }.value
                let prepared = QuickStart.prepare(text: text, defaults: defaults, recents: recents, scanned: scanned, forceAnswer: forceAnswer, previous: previous,
                                                  provider: store.settings.defaultProviderID)
                let outcome = try await store.quickAsk(prepared) { [weak self] in self?.quickStartLive = $0 }
                try Task.checkCancellation()
                // The streaming area collapses into the finished answer (or the panel closes for an agent).
                withAnimation(.easeOut(duration: 0.2)) {
                    quickStartThinking = false
                    quickStartLive = nil
                    if case .answer(let answer, let sources) = outcome {
                        let a = QuickAnswer(question: text, text: answer, sources: sources)
                        quickStartHistory.append(a)
                        quickStartAnswer = a
                        quickStartText = ""
                    }
                }
                switch outcome {
                case .answer: quickStartFocusToken += 1
                case .agent(let plan): addQuickStartJob(text: text, resolved: plan)
                }
            } catch is CancellationError {
            } catch {
                quickStartThinking = false
                quickStartLive = nil
                quickStartError = "\(error)"
                quickStartFocusToken += 1
            }
        }
    }

    /// Ask the helper (unless it already answered), then count down (unless the setting is 0) and start.
    private func runQuickStart(_ job: QuickStartJob, resolved: QuickStartPlan? = nil) {
        job.phase = .picking
        job.paused = false
        let s = store.settings
        let defaults = quickStartDefaults
        let recents = store.recentProjects
        let wait = max(0, s.quickStartCountdown ?? 10)
        job.task?.cancel()
        job.task = Task { [self] in
            do {
                if let resolved {
                    job.plan = resolved
                } else {
                    let scanned = await Task.detached { ProjectIndex.scan() }.value
                    let prepared = QuickStart.prepare(text: job.text, defaults: defaults, recents: recents, scanned: scanned,
                                                      forceAgent: true, provider: store.settings.defaultProviderID)
                    guard case .agent(let plan) = try await store.quickAsk(prepared, onProgress: { job.activity = $0.activity })
                    else { throw QuickStart.Failure.unreadable }
                    job.plan = plan
                }
                try Task.checkCancellation()
                job.secondsLeft = wait
                job.phase = .countdown
                // The clock only runs while nothing has been edited; Start now ends the wait early.
                while job.secondsLeft > 0 {
                    try await Task.sleep(for: .seconds(1))
                    if !job.paused { job.secondsLeft -= 1 }
                }
                await startQuickStart(job)
            } catch is CancellationError {
            } catch {
                job.phase = .failed("\(error)")
            }
        }
    }

    /// Start the agent now (the button, or the clock reaching zero). The window's selection doesn't move.
    /// A time the helper read from the text (or you picked on the card) saves a planned agent that starts then;
    /// `ignoringTime` (Start now) starts it at once anyway.
    func startQuickStart(_ job: QuickStartJob, planOnly: Bool = false, ignoringTime: Bool = false) async {
        guard job.phase == .countdown else { return }
        job.phase = .starting
        let plan = job.plan
        let at = planOnly || ignoringTime ? nil : plan.startAt
        var prompt = plan.context.map { "\(job.text)\n\nContext from a quick look:\n\($0)" } ?? job.text
        if let note = job.note { prompt += "\n\n\(note)" }
        store.lastError = nil
        let created = await store.create(NewAgentRequest(prompt: prompt, projectPath: plan.projectPath, isolation: plan.isolation,
                                                         mode: plan.mode, model: plan.model, effort: plan.effort,
                                                         planOnly: planOnly || at != nil, display: job.text, startAt: at),
                                         keepSelection: true) { [self] agent in
            if job.starred { store.setBookmarked(agent.id, true) }
            // The agent takes the placeholder's slot (the front of the grid) instead of appearing as a second card.
            let first = store.ordered.first { $0.id != agent.id && !$0.record.isPinned }?.id
            store.moveAgent(agent.id, before: first)
            quickStartJobs.removeAll { $0.id == job.id }
        }
        if created == nil {
            job.phase = .failed(store.lastError ?? "Couldn't start the agent")
        }
    }

    /// Start now: skip what is left of the wait.
    func startQuickStartNow(_ job: QuickStartJob, planOnly: Bool = false, ignoringTime: Bool = false) {
        guard job.phase == .countdown else { return }
        job.task?.cancel()
        job.task = Task { await startQuickStart(job, planOnly: planOnly, ignoringTime: ignoringTime) }
    }

    /// Cancel or dismiss. The typed text goes back to the panel so nothing is lost.
    func cancelQuickStart(_ job: QuickStartJob, reopen: Bool = true) {
        guard job.phase != .starting else { return }
        job.task?.cancel()
        quickStartJobs.removeAll { $0.id == job.id }
        if reopen { openQuickStart(text: job.text) }
    }

    /// ⌘↑ / ⌘↓ in the panel: show an earlier or later answer.
    func stepQuickStartAnswer(_ delta: Int) {
        guard let cur = quickStartAnswer, let i = quickStartHistory.firstIndex(of: cur) else { return }
        let n = i + delta
        guard quickStartHistory.indices.contains(n) else { return }
        quickStartAnswer = quickStartHistory[n]
    }

    func retryQuickStart(_ job: QuickStartJob) { runQuickStart(job) }
    /// Esc in the panel: stop the helper if it is working, else close.
    func quickStartBack() {
        if quickStartThinking {
            quickStartAsk?.cancel()
            quickStartAsk = nil
            quickStartThinking = false
            quickStartLive = nil
            quickStartFocusToken += 1
        } else {
            closeSwitcher(restoreFocus: true)
        }
    }

    // MARK: ⌘K switcher

    /// The ⌘K switcher is open. It floats over the window; nothing behind it changes until you commit.
    private(set) var switcherOpen = false
    var switcherQuery = ""
    /// The row ↩ would pick (`SwitcherRow.id`); nil means the first.
    var switcherCursor: String?
    /// The start panel was asked for (⌥⌘↩, a link, "Start an agent…") even though something matches.
    var switcherForceStart = false
    /// The notes drawer had the caret when ⌘K opened, so its notes lead the list.
    private(set) var switcherNotesFirst = false
    /// The agent picked with ⌘↩: the field then holds the message for it.
    private(set) var switcherTarget: UUID?
    /// Bump to put the cursor in the switcher's field (on open, and when Esc steps back from the message).
    var switcherFocusToken = 0
    /// What had focus before the switcher opened, so Esc and "send, stay" give it back.
    @ObservationIgnored private var switcherReturnFocus: NSResponder?
    static let switcherLimit = 8
    static let switcherNoteLimit = 4
    static let switcherSettingLimit = 4
    /// Bump to move the caret into the preview's note editor (Tab); Esc there gives it back to the field.
    var switcherPaneToken = 0

    // MARK: ⇧⌘P command palette (logic in Palette.swift)

    var paletteOpen = false
    var paletteQuery = ""
    /// The row ↩ would run; nil means the first.
    var paletteCursor: String?
    /// A destructive row that ↩ already asked about; the next ↩ runs it.
    var paletteConfirm: String?
    var paletteFocusToken = 0
    @ObservationIgnored var paletteReturnFocus: NSResponder?
    /// A Settings page to show the next time the Settings window appears or is already open.
    var settingsPageRequest: SettingsPage?
    /// A setting to scroll to and flash once its page is up (⌘K → ↩ on a setting).
    var settingsTargetRequest: String?
    /// Settings → Health and the banner on Overview.
    let health: HealthModel

    func toggleSwitcher() {
        if switcherOpen { closeSwitcher(restoreFocus: true) } else { openSwitcher() }
    }

    /// Something floats over the window and has the keyboard: the ⌘K switcher, the ⇧⌘P palette, the ⇧⌘N panel or
    /// the image viewer. `KeyRouter.modalOpen` reads this, so closing one of them can't unlock the keys while another is up.
    var modalOpen: Bool { switcherOpen || paletteOpen || imageViewer != nil }

    func openSwitcher(query: String = "", start: Bool = false) {
        // Sheets own the keyboard while they are up, and so does the image viewer.
        guard !switcherOpen, !paletteOpen, imageViewer == nil, !showNewAgent, NSApp.keyWindow?.attachedSheet == nil else { return }
        switcherReturnFocus = NSApp.keyWindow?.firstResponder
        switcherNotesFirst = Self.caretInDrawerNote
        switcherQuery = query
        switcherCursor = nil
        switcherTarget = nil
        switcherForceStart = start
        quickStartAnswer = nil
        quickStartHistory = []
        quickStartError = nil
        switcherOpen = true
        switcherFocusToken += 1
    }

    func closeSwitcher(restoreFocus: Bool) {
        guard switcherOpen else { return }
        quickStartAsk?.cancel()
        quickStartAsk = nil
        quickStartThinking = false
        quickStartLive = nil
        quickStartFromLink = false
        switcherForceStart = false
        switcherOpen = false
        switcherTarget = nil
        let back = switcherReturnFocus
        switcherReturnFocus = nil
        guard restoreFocus else { return }
        DispatchQueue.main.async { [self] in
            if let back, let w = NSApp.keyWindow, back.acceptsFirstResponder { w.makeFirstResponder(back) } else if expandedId == nil { overviewFocusToken += 1 }
        }
    }

    /// The agent you were on before this one, like ⌘Tab's last window.
    var previousAgent: AgentSession? {
        navBack.reversed().lazy.compactMap { [store] in store.agent($0) }
            .first { $0.id != self.store.selectedId && !$0.isSubagent }
    }

    /// The rows: matches for the query. With nothing typed, the previous agent leads so ⌘K ↩ swaps back.
    var switcherAgentRows: [AgentSession] {
        let ranked = rankedAgents(matching: switcherQuery)
        guard switcherQuery.isEmpty, let prev = previousAgent else { return Array(ranked.prefix(Self.switcherLimit)) }
        return Array(([prev] + ranked.filter { $0.id != prev.id }).prefix(Self.switcherLimit))
    }

    /// Notes whose title has every word typed. Titles only: matching the text would find something for nearly any
    /// query, and then nothing would ever fall through to the start panel. Nothing typed, no notes.
    var switcherNoteRows: [NoteStore.Hit] {
        let words = NoteStore.parse(switcherQuery).words
        guard !words.isEmpty else { return [] }
        return Array(notes.search(switcherQuery).filter { h in
            let t = h.note.title.lowercased()
            return words.allSatisfy { t.contains($0) }
        }.prefix(Self.switcherNoteLimit))
    }

    /// Settings whose title or keywords have every word typed (not the help text, for the same reason as notes).
    var switcherSettingRows: [SettingMeta] {
        let words = switcherQuery.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        return Array(SettingsCatalog.all.filter { m in
            let hay = (m.title + " " + m.keywords + " " + m.page.title).lowercased()
            return words.allSatisfy { hay.contains($0) }
        }.prefix(Self.switcherSettingLimit))
    }

    /// Everything the list shows, in order: agents then notes then settings, notes first when the drawer had the caret.
    var switcherRows: [SwitcherRow] {
        let agents = switcherAgentRows.map(SwitcherRow.agent)
        let found = switcherNoteRows.map { SwitcherRow.note(id: $0.note.id, title: $0.note.title, snippet: $0.snippet) }
        let settings = switcherSettingRows.map { SwitcherRow.setting($0.id) }
        return (switcherNotesFirst ? found + agents : agents + found) + settings
    }

    /// Nothing matches what was typed (or the start panel was asked for, or the helper is on it): ⌘K is the quick
    /// agent. The answer stays up until it closes, whatever is typed next.
    var switcherStarting: Bool {
        guard switcherOpen, switcherTarget == nil else { return false }
        if switcherForceStart || quickStartThinking || quickStartAnswer != nil { return true }
        return !switcherQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && switcherRows.isEmpty
    }

    /// The row ↩ acts on: the locked agent, else the highlighted row.
    var switcherPickRow: SwitcherRow? {
        if let t = switcherTarget, let a = store.agent(t) { return .agent(a) }
        let rows = switcherRows
        return rows.first { $0.id == switcherCursor } ?? rows.first
    }

    /// The agent ↩ messages: only an agent row can take a message.
    var switcherPick: AgentSession? {
        if case .agent(let a)? = switcherPickRow { return a }
        return nil
    }

    func moveSwitcherCursor(_ delta: Int) {
        let rows = switcherRows
        guard !rows.isEmpty, !switcherStarting else { return }
        let i = rows.firstIndex { $0.id == switcherCursor } ?? 0
        switcherCursor = rows[min(rows.count - 1, max(0, i + delta))].id
    }

    /// ⌘↩: lock the highlighted agent in; the field becomes the message for it.
    func lockSwitcherTarget() {
        guard switcherTarget == nil, let a = switcherPick else { return }
        switcherTarget = a.id
        switcherFocusToken += 1
    }

    /// Esc: from the message back to the search, from the search out.
    func switcherBack() {
        if switcherStarting { quickStartBack(); return }
        if switcherTarget != nil {
            switcherTarget = nil
            switcherFocusToken += 1
        } else {
            closeSwitcher(restoreFocus: true)
        }
    }

    /// A row in ⌘K: an agent to go to or message, or a note to open.
    enum SwitcherRow: Identifiable {
        case agent(AgentSession)
        case note(id: String, title: String, snippet: String)
        case setting(String)
        var id: String {
            switch self {
            case .agent(let a): return "agent:\(a.id)"
            case .note(let id, _, _): return "note:\(id)"
            case .setting(let id): return "setting:\(id)"
            }
        }
    }

    enum SwitcherCommit {
        /// ↩: send what you typed, then go to the agent.
        case go
        /// ⌘↩: send and stay where you were.
        case stay
        /// ⌥↩: go to the agent with the text still in its composer.
        case composer
    }

    /// ⌘↩ on a setting row: flip it or move to its next value, right here.
    func stepSwitcherSetting() {
        guard case .setting(let id)? = switcherPickRow, let q = QuickSettings.make(id, store: store) else { return }
        q.step()
    }

    /// Tab: into the note's editor in the preview.
    func focusSwitcherPane() {
        guard case .note? = switcherPickRow else { return }
        switcherPaneToken += 1
    }

    func commitSwitcher(_ how: SwitcherCommit) {
        if case .setting(let id)? = switcherPickRow {
            closeSwitcher(restoreFocus: false)
            DispatchQueue.main.async { [self] in
                settingsTargetRequest = id
                openSettings(page: SettingsCatalog.meta(id).page)
            }
            return
        }
        if case .note(let id, _, _)? = switcherPickRow {
            closeSwitcher(restoreFocus: false)
            DispatchQueue.main.async { [self] in
                if notesOpen { selectNote(id) } else { openNotes(selecting: id) }
            }
            return
        }
        guard let a = switcherPick else { closeSwitcher(restoreFocus: true); return }
        let text = (drafts[a.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // Only a locked agent has a message to send; a draft you left in someone else's composer stays put.
        let sending = switcherTarget != nil && !text.isEmpty && how != .composer
        let stay = how == .stay && sending
        closeSwitcher(restoreFocus: stay)
        if sending {
            store.send(text, to: a, interrupt: false)
            drafts[a.id] = nil
        }
        guard !stay else { return }
        // After the overlay is gone, so the composer isn't fighting its field for focus.
        DispatchQueue.main.async { [self] in focus(a) }
    }

    // MARK: Menu bar popover

    /// Search text, keyboard cursor and compose target of the menu bar popover. Separate from the
    /// main window's selection so browsing the popover doesn't move it.
    var menuQuery = ""
    var menuCursor: UUID?
    var menuComposeTarget: UUID?
    /// Bump to put the cursor in the popover's text field (each time it opens).
    var menuFocusToken = 0
    /// Set by the menu bar controller; closes the popover.
    @ObservationIgnored var closeMenu: ((_ restorePreviousApp: Bool) -> Void)?

    /// Set from the main window; reopens it after it was closed.
    @ObservationIgnored var openMainWindow: (() -> Void)?

    /// Agents the popover offers, in display order, at most `menuLimit`: type to narrow down.
    /// Subagents and archived agents are left out.
    var menuAgents: [AgentSession] {
        Array(rankedAgents(matching: menuQuery).prefix(Self.menuLimit))
    }

    /// How many matching agents the popover leaves out past `menuLimit`, for its "+N more" row.
    var menuHiddenCount: Int {
        max(0, rankedAgents(matching: menuQuery).count - Self.menuLimit)
    }

    /// Every agent matching `query`, grouped by `MenuSection`. Shared by the menu bar popover and the ⌘K switcher.
    func rankedAgents(matching query: String) -> [AgentSession] {
        let all = store.ordered.filter { !$0.isSubagent && $0.matches(query: query) }
        return MenuSection.allCases.flatMap { s -> [AgentSession] in
            let inSection = all.filter { menuSection($0) == s }
            // Completed work reads newest first; running and waiting agents keep their own order.
            return s == .finished || s == .idle || s == .quiet
                ? inSection.sorted { $0.record.lastActivityAt > $1.record.lastActivityAt } : inSection
        }
    }
    static let menuLimit = 10

    /// The popover's grouping, in display order: what needs you, then everything that has completed
    /// (unread first, newest first), then what's still running, then idle agents untouched for
    /// `quietAfter` as a compact tail.
    enum MenuSection: Int, CaseIterable { case needsYou, finished, idle, working, quiet }
    static let quietAfter: TimeInterval = 30 * 60

    func menuSection(_ a: AgentSession) -> MenuSection {
        switch a.state {
        case .needsYou, .error: return .needsYou
        case .working, .connecting, .background: return .working
        case .unread: return .finished
        case .idle: return Date().timeIntervalSince(a.record.lastActivityAt) > Self.quietAfter ? .quiet : .idle
        }
    }

    /// Agents that are running or waiting on you, for the menu bar icon.
    var activeAgentCount: Int {
        store.ordered.filter { !$0.isSubagent && AgentStore.group(for: $0.state) != .idle }.count
    }

    func resetMenu() {
        menuQuery = ""
        menuCursor = nil
        menuComposeTarget = nil
    }

    func moveMenuCursor(_ delta: Int) {
        let list = menuAgents
        guard !list.isEmpty else { return }
        // Until you move, the first row is the highlighted one, so step from there.
        let i = list.firstIndex { $0.id == menuCursor } ?? 0
        menuCursor = list[min(list.count - 1, max(0, i + delta))].id
    }

    /// Bring Dashy forward from the menu bar picker. `NSApp.activate()` is ignored there: the picker is a
    /// non-activating panel, so macOS doesn't treat the click as a request from the active app. Asking
    /// LaunchServices to open our own bundle does activate it.
    func bringToFront() {
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg) { _, _ in }
        NSApp.activate()
    }

    /// Send the popover's draft for `a` and close it.
    func sendFromMenu(_ a: AgentSession, interrupt: Bool) {
        let t = (drafts[a.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        store.send(t, to: a, interrupt: interrupt)
        drafts[a.id] = nil
        closeMenu?(true)
    }

    // MARK: Fonts

    func setFonts(ui: String?? = .none, mono: String?? = .none, follow: Bool? = nil, scale: Double? = nil) {
        let fs = FontSettings.shared
        if let follow { fs.monoFollowsUI = follow; store.settings.monoFollowsUIFont = follow }
        if case .some(let u) = ui { fs.uiFamily = u; store.settings.uiFontFamily = u }
        if case .some(let m) = mono { fs.monoFamily = m; store.settings.monoFontFamily = m }
        if let scale {
            fs.scale = min(FontSettings.scaleRange.upperBound, max(FontSettings.scaleRange.lowerBound, scale))
            store.settings.fontScale = fs.scale
        }
    }

    func setFontWeights(ui: FontWeightChoice? = nil, mono: FontWeightChoice? = nil) {
        let fs = FontSettings.shared
        if let ui { fs.uiWeight = ui; store.settings.uiFontWeight = ui.rawValue }
        if let mono { fs.monoWeight = mono; store.settings.monoFontWeight = mono.rawValue }
    }

    func bumpFontSize(_ delta: Double) {
        FontSettings.shared.bump(delta)
        store.settings.fontScale = FontSettings.shared.scale
    }

    /// Continue from a copy of this agent's conversation in a new agent, and highlight it.
    func fork(_ a: AgentSession) {
        Task {
            do { focus(try await store.fork(a)) } catch {
                store.lastError = "Couldn't fork: \((error as? ControlError)?.message ?? "\(error)")"
            }
        }
    }

    /// Show another of the card's versions.
    func switchVersion(_ a: AgentSession, id: String) {
        Task {
            do { try await store.switchVersion(a, id: id) } catch {
                store.lastError = "Couldn't switch versions: \((error as? ACPError)?.message ?? (error as? ControlError)?.message ?? "\(error)")"
            }
        }
    }

    /// Start a new version at the end of the conversation, so the card has a line to continue and the current one stays.
    func branchAtEnd(_ a: AgentSession) {
        Task {
            do { try await store.branchAtEnd(a) } catch {
                store.lastError = "Couldn't fork: \((error as? ACPError)?.message ?? (error as? ControlError)?.message ?? "\(error)")"
            }
        }
    }

    /// A new card with the conversation up to a message; the card you forked from stays as it is.
    func forkToCard(_ a: AgentSession, at entryId: String) {
        Task {
            do { focus(try await store.fork(a, at: entryId)) } catch {
                store.lastError = "Couldn't fork: \((error as? ControlError)?.message ?? (error as? ACPError)?.message ?? "\(error)")"
            }
        }
    }

    /// The agent that is on screen: full-window, else the highlighted card.
    var activeAgent: AgentSession? {
        let a = expanded ?? selected
        return a?.isSubagent == true ? nil : a
    }

    /// Archive menu item (⌘W).
    func archiveActive() {
        guard let a = activeAgent, expandedId != nil || overviewMode == .agents || overviewMode == .bookmarks else { return }
        requestArchive(a)
    }

    /// Agents that archive themselves when their current turn ends. In memory only: after a quit they stay active.
    var archiveWhenDone: Set<UUID> = []

    /// Archive from the UI. A working agent isn't stopped: it is marked and archived when its turn ends,
    /// and asking again cancels. `archive` itself (stop and archive) stays for "Archive Now".
    func requestArchive(_ a: AgentSession) {
        guard a.isWorking, !a.isSubagent else { archive(a, removeWorkspace: false); return }
        if archiveWhenDone.remove(a.id) == nil { archiveWhenDone.insert(a.id) }
    }

    func archive(_ a: AgentSession, removeWorkspace: Bool) {
        Perf.mark("archive")
        archiveWhenDone.remove(a.id)
        // Highlight the neighbouring card, as shown, so several agents can be archived in a row.
        if store.selectedId == a.id {
            let ids = navigableIds
            if let i = ids.firstIndex(of: a.id) {
                let rest = ids.filter { $0 != a.id }
                store.selectedId = rest.isEmpty ? nil : rest[min(i, rest.count - 1)]
                if let n = store.agent(store.selectedId) { n.markRead() }
            }
        }
        TerminalManager.shared.closeAll(for: a.id)
        terminalOpen.remove(a.id)
        drafts[a.id] = nil
        attachments[a.id] = nil
        if expandedId == a.id { collapse() }
        // The highlighted neighbour's message box in the right pane takes focus.
        // The pane's composer is rebuilt for the new agent (and AppKit hands focus to the first field, the filter,
        // as the old one goes away), so ask again once that has settled.
        if overviewPaneOpen, expandedId == nil, store.selectedId != nil {
            composerFocusToken += 1
            Task { [weak self] in
                for ms in [60, 200] {
                    try? await Task.sleep(for: .milliseconds(ms))
                    self?.composerFocusToken += 1
                }
            }
        }
        let id = a.id, title = a.record.title
        Task {
            await store.archive(a, removeWorkspace: removeWorkspace, waitForRemoval: false)
            showUndoArchive(id: id, title: title)
        }
    }

    /// A short confirmation shown at the bottom of the window for a few seconds.
    var notice: (id: UUID, text: String)?
    private var noticeTask: Task<Void, Never>?

    func showNotice(_ text: String) {
        let id = UUID()
        notice = (id, text)
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled, self?.notice?.id == id { self?.notice = nil }
        }
    }

    /// The agent just archived, offered back as an Undo toast for a few seconds.
    var undoArchive: (id: UUID, title: String)?
    private var undoArchiveTask: Task<Void, Never>?

    private func showUndoArchive(id: UUID, title: String) {
        undoArchive = (id, title)
        archivedStack.append(id)
        if archivedStack.count > 20 { archivedStack.removeFirst() }
        undoArchiveTask?.cancel()
        undoArchiveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            // The toast stays while the pointer is on it.
            while !Task.isCancelled, self?.undoHovering == true { try? await Task.sleep(for: .seconds(1)) }
            if !Task.isCancelled { self?.undoArchive = nil }
        }
    }

    /// The pointer is on the undo toast.
    var undoHovering = false
    /// Archived this session, newest last; Undo Archive brings them back one at a time.
    private var archivedStack: [UUID] = []
    var canUndoArchive: Bool { archivedStack.contains { id in store.archived.contains { $0.id == id } } }

    /// Undo Archive: restore the agent archived last (and still archived).
    func undoLastArchive() {
        while let id = archivedStack.popLast() {
            guard store.archived.contains(where: { $0.id == id }) else { continue }
            undoArchiveTask?.cancel()
            undoArchive = nil
            store.unarchive(id)
            if let a = store.agents.first(where: { $0.id == id }) { focus(a) }
            return
        }
    }

    // MARK: Find, copy, shortcuts

    /// Bump to open the transcript search bar (⌘F).
    var findToken = 0
    /// An entry the chat of `agent` should scroll to; `token` changes on every request.
    var chatJump: (agent: UUID, entry: String, token: Int)?

    /// Show an agent's chat tab and scroll it to one entry (a tool call, a message).
    func jumpInChat(_ s: AgentSession, to entryId: String) {
        agentTabs[s.id] = .thread
        chatJump = (s.id, entryId, (chatJump?.token ?? 0) + 1)
    }
    /// Bump to focus Review's find-in-diff field (⌥⌘F); `reviewFindStep` steps to the next or previous match (⌘G, ⇧⌘G).
    var reviewFindToken = 0
    var reviewFindStep = (token: 0, delta: 1)
    /// The agent whose tag is being edited.
    var taggingId: UUID?
    /// The agent whose custom snooze time is being picked.
    var snoozingId: UUID?

    /// ⇧⌘C: copy the agent's last reply.
    // MARK: Reading aloud

    /// Owner of the Settings voice preview, so no agent pane shows the player for it.
    static let previewOwner = UUID()

    /// Read an agent message aloud, or stop when that message is already being read.
    func listen(_ agent: AgentSession, entry: TranscriptEntry) {
        if narrator.isReading(entry.id) { narrator.stop(); return }
        let s = store.settings
        narrator.speed = s.speechSpeed
        narrator.listen(messageId: entry.id, ownerId: agent.id, blocks: MarkdownText.speechBlocks(entry.text),
                        voice: s.speechVoice, codeMode: s.speechCodeMode)
    }

    /// Read the last finished reply of the agent on screen, or stop reading.
    func listenToLastReply() {
        if narrator.isActive { narrator.stop(); return }
        guard let a = activeAgent,
              let e = a.entries.last(where: { $0.kind == .agent && $0.messageId != nil }) else { return }
        listen(a, entry: e)
    }

    /// Speak a sample with a voice (nil = the system voice) at the current speed; again on the same voice stops it.
    func previewVoice(_ id: String?) {
        let key = "preview:\(id ?? "")"
        if narrator.isReading(key) { narrator.stop(); return }
        narrator.speed = store.settings.speechSpeed
        narrator.listen(messageId: key, ownerId: Self.previewOwner,
                        blocks: [SpeechBlock(kind: .text, text: SpeechVoices.previewText)], voice: id, codeMode: .skip)
    }

    func isPreviewing(_ id: String?) -> Bool { narrator.isReading("preview:\(id ?? "")") }

    func setSpeechSpeed(_ v: Double) {
        let speed = (min(max(v, 0.5), 3) * 20).rounded() / 20
        store.settings.speechRate = speed
        narrator.speed = speed
    }

    /// Load the voice once, in the background, the first time something hints that you may listen.
    func warmUpSpeech() {
        guard !speechWarmed else { return }
        speechWarmed = true
        narrator.warmUp(voice: store.settings.speechVoice)
    }

    /// What the transcript highlights for the message being read, per the Settings choice.
    func speechHighlight(_ c: SpeechCursor?) -> SpeechCursor? {
        guard var c else { return nil }
        switch store.settings.speechHighlight {
        case "off": return nil
        case "sentence": c.word = nil; return c
        default: return c
        }
    }

    func copyLastReply() {
        guard let a = activeAgent, let e = a.entries.last(where: { if case .agent = $0.kind { return true } else { return false } }) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(e.text, forType: .string)
        showNotice("Copied the last reply")
    }

    // MARK: External actions

    func openInTerminalApp(_ a: AgentSession) {
        let path = a.record.cwd
        let ghostty = URL(fileURLWithPath: "/Applications/Ghostty.app")
        let app = FileManager.default.fileExists(atPath: ghostty.path)
            ? ghostty : URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        let cfg = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: app, configuration: cfg)
    }

    func openInEditor(_ path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    /// Writes a plan to a temp `.md` file and opens it in Firefox (the default app for `.md` is an editor).
    func openPlanInBrowser(_ text: String, agent a: AgentSession) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dashy-plans", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(a.id.uuidString.prefix(8))-plan.md")
        guard (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil else {
            showNotice("Couldn't write the plan file")
            return
        }
        let firefox = URL(fileURLWithPath: "/Applications/Firefox.app")
        if FileManager.default.fileExists(atPath: firefox.path) {
            NSWorkspace.shared.open([url], withApplicationAt: firefox, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    func revealInFinder(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    /// The log worth reading for an agent: its Claude session log (JSONL). An agent that failed, or has no session
    /// log yet, gets the shared adapter's log instead, which is where its stderr goes (there is no per-agent log).
    func logFile(_ a: AgentSession) -> (url: URL, isSession: Bool) {
        let adapter = DashyPaths.logs.appendingPathComponent("adapter.log")
        if case .failed = a.status { return (adapter, false) }
        guard let file = a.sessionId.flatMap({ SessionLog.file(sessionId: $0, cwd: a.record.cwd) }) else { return (adapter, false) }
        return (file, true)
    }

    /// The menu title for `openLog`.
    func logTitle(_ a: AgentSession) -> String { logFile(a).isSession ? "Open Session Log" : "Open Adapter Log" }

    func openLog(_ a: AgentSession) {
        let url = logFile(a).url
        guard FileManager.default.fileExists(atPath: url.path) else { showNotice("No log yet"); return }
        // `.jsonl` often has no app to open it: show it in Finder then.
        if !NSWorkspace.shared.open(url) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}
