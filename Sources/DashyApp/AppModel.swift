import AppKit
import DashyCore
import Observation
import SwiftUI

enum MainMode: String, CaseIterable, Identifiable {
    case overview = "Overview", focus = "Focus"
    var id: String { rawValue }
}

enum ReviewTab: String, CaseIterable, Identifiable {
    case changes = "Changes", history = "History"
    var id: String { rawValue }
}

/// UI state shared across the window, menu bar and commands.
@MainActor
@Observable
final class AppModel {
    let store: AgentStore
    var mode: MainMode = .overview
    var showNewAgent = false
    var newAgentPrefillProject: String?
    var reviewOpen = false
    var reviewTab: ReviewTab = .changes
    var terminalOpen: Set<UUID> = []
    /// The highlighted card in Overview (keyboard target).
    var overviewCursor: UUID?
    /// Bump to give keyboard focus back to the Overview grid (e.g. Esc in a card's message box).
    var overviewFocusToken = 0
    /// Agents whose terminals are in a pop-out window.
    var poppedOut: Set<UUID> = []
    var inspectorOpen = true
    /// Right pane in Overview with the highlighted agent's last message.
    var overviewPaneOpen = true
    var filter = ""
    var composerFocusToken = 0
    var filterFocusToken = 0
    var isActive = true
    /// Unsent composer text per agent, kept across agent switches.
    var drafts: [UUID: String] = [:]

    init(store: AgentStore) {
        self.store = store
        store.onSendFailed = { [weak self] s, text in
            // Don't lose what you typed when the agent couldn't start.
            guard let self else { return }
            let existing = self.drafts[s.id] ?? ""
            self.drafts[s.id] = existing.isEmpty ? text : existing + "\n" + text
        }
        store.onTurnEnd = { [weak self] s, _ in
            // A turn that ends while you're looking at it isn't "unread".
            guard let self else { return }
            if self.isActive, self.mode == .focus, self.store.selectedId == s.id { s.markRead() }
        }
    }

    var selected: AgentSession? { store.selected }

    /// Selecting doesn't start an agent; a stopped one shows its session-log preview
    /// until you send a message or press Resume.
    func select(_ id: UUID?) {
        store.selectedId = id
        guard let a = store.agent(id) else { return }
        a.markRead()
    }

    func focus(_ a: AgentSession) {
        mode = .focus
        select(a.id)
        composerFocusToken += 1
    }

    /// ⌘J. In Overview this moves the highlighted card; it only opens Focus from Focus.
    func jumpToNextNeedingYou() {
        if mode == .overview {
            let waiting = store.ordered.filter { $0.state == .needsYou }
            guard !waiting.isEmpty else { return }
            let i = waiting.firstIndex { $0.id == overviewCursor }.map { ($0 + 1) % waiting.count } ?? 0
            overviewCursor = waiting[i].id
            return
        }
        guard let next = store.nextNeedingAttention() else { return }
        select(next.id)
    }

    func toggleTerminal(_ a: AgentSession?) {
        guard let a, !poppedOut.contains(a.id) else { return }
        if terminalOpen.contains(a.id) { terminalOpen.remove(a.id) } else { terminalOpen.insert(a.id) }
    }

    func toggleReview() {
        guard selected != nil else { return }
        reviewOpen.toggle()
        if reviewOpen { mode = .focus }
    }

    var filteredGroups: [(AgentStore.Group, [AgentSession])] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return store.grouped }
        return store.grouped.compactMap { g, items in
            let f = items.filter {
                $0.title.lowercased().contains(q) || $0.record.projectName.lowercased().contains(q)
                    || $0.record.cwd.lowercased().contains(q)
            }
            return f.isEmpty ? nil : (g, f)
        }
    }

    // MARK: Fonts

    func setFonts(ui: String?? = .none, mono: String?? = .none, scale: Double? = nil) {
        let fs = FontSettings.shared
        if case .some(let u) = ui { fs.uiFamily = u; store.settings.uiFontFamily = u }
        if case .some(let m) = mono { fs.monoFamily = m; store.settings.monoFontFamily = m }
        if let scale {
            fs.scale = min(FontSettings.scaleRange.upperBound, max(FontSettings.scaleRange.lowerBound, scale))
            store.settings.fontScale = fs.scale
        }
    }

    func bumpFontSize(_ delta: Double) {
        FontSettings.shared.bump(delta)
        store.settings.fontScale = FontSettings.shared.scale
    }

    func archive(_ a: AgentSession, removeWorkspace: Bool) {
        TerminalManager.shared.closeAll(for: a.id)
        terminalOpen.remove(a.id)
        drafts[a.id] = nil
        if store.selectedId == a.id { reviewOpen = false }
        Task { await store.archive(a, removeWorkspace: removeWorkspace) }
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

    func revealInFinder(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func openLog(_ a: AgentSession) {
        let url = DashyPaths.logs.appendingPathComponent("\(a.id.uuidString).log")
        NSWorkspace.shared.open(url)
    }
}
