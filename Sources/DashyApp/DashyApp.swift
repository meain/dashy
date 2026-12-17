import AppKit
import DashyCore
import SwiftUI

@main
enum Entry {
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot") {
            let scene = i + 1 < args.count ? args[i + 1] : "focus"
            let out = i + 2 < args.count ? args[i + 2] : "/tmp/dashy-\(scene).png"
            MainActor.assumeIsolated { SnapshotRunner.run(scene: scene, output: out) }
            return
        }
        if args.contains("--bench") {
            MainActor.assumeIsolated { BenchRunner.run() }
            return
        }
        // The login-shell PATH probe runs a shell; start it now so nothing waits for it on the main thread.
        ShellEnvironment.shared.warm()
        DashyApp.main()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var shared: AppDelegate!
    let model: AppModel
    let notifier: Notifier
    private(set) var menuBar: MenuBarController!
    let control: ControlService
    let remote: RemoteHost
    /// Created in init, so the header's pill has something to observe from its first render.
    let awake: AwakeKeeper

    override init() {
        // Stem darkening: macOS no longer smooths text by default, which makes thin and monospaced faces look spindly
        // on both retina and external displays. A registered default, so `defaults write ... AppleFontSmoothing` wins.
        UserDefaults.standard.register(defaults: ["AppleFontSmoothing": 2])
        let store = AgentStore()
        store.restore()
        FontSettings.shared.load(store.settings)
        model = AppModel(store: store)
        control = ControlService(store: store)
        remote = RemoteHost(store: store)
        notifier = Notifier(model: model)
        awake = AwakeKeeper(store: store)
        super.init()
        control.attach(remote: remote)
        let m = model
        // A `dashy://` link clicked in rendered markdown (board entry, widget, chat) goes to the same handler as
        // one opened from outside, so it only pre-fills a sheet or a message box.
        MarkdownText.dashyLinkHandler = { m.handleLink($0) }
        control.attach(debug: { cmd, args in try await DebugChannel.handle(model: m, cmd: cmd, args: args) })
        AppDelegate.shared = self
    }

    /// ⌘W belongs to archiving, so the menu's own Close item gives it up. SwiftUI rebuilds menus, so this runs
    /// on every app update; it only walks a few dozen items.
    private func freeCommandW() {
        func walk(_ menu: NSMenu) {
            for item in menu.items {
                if item.action == #selector(NSWindow.performClose(_:)), item.keyEquivalent == "w" { item.keyEquivalent = "" }
                if let sub = item.submenu { walk(sub) }
            }
        }
        if let m = NSApp.mainMenu { walk(m) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(forName: NSApplication.didUpdateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.freeCommandW() }
        }
        KeyRouter.shared.install()
        HangWatchdog.shared.start(enabled: model.store.settings.catchesFreezes)
        MermaidRenderer.shared.warmUp()
        FontSettings.shared.loadFamilies()
        notifier.start()
        model.store.startHost()
        model.store.startScheduler()
        model.store.startIdleCompaction()
        model.store.startSnoozeWatcher()
        awake.start()
        do { try control.start() } catch { model.store.lastError = "Remote control is off: \(error)" }
        // DASHY_REMOTE_PORT starts it regardless of Settings (a debug instance, tests).
        if let p = ProcessInfo.processInfo.environment["DASHY_REMOTE_PORT"].flatMap(Int.init) {
            remote.start(port: p, iroh: model.store.settings.irohEnabled)
        } else if model.store.settings.remoteEnabled == true {
            remote.start(port: model.store.settings.remotePort ?? RemoteHost.defaultPort, iroh: model.store.settings.irohEnabled)
        }
        menuBar = MenuBarController(model: model)
        if let first = model.store.ordered.first, model.store.selectedId == nil { model.select(first.id) }
        if Perf.enabled {
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
                if e.modifierFlags.contains(.command), e.charactersIgnoringModifiers == "," { Perf.mark("settings") }
                return e
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.isActive = true
        // A turn that finished while you were away is read once you're looking at it.
        if let s = model.expanded ?? (model.overviewPaneOpen ? model.selected : nil) { s.markRead() }
        // Left from a note: come back to it.
        if model.notesHadFocus, model.notesOpen {
            model.notesHadFocus = false
            model.notesFocusToken += 1
            return
        }
        // Coming back lands in the active agent's message box, unless a sheet or the switcher is up.
        if model.selected != nil, !model.switcherOpen, !model.showNewAgent, NSApp.keyWindow?.attachedSheet == nil {
            model.composerFocusToken += 1
        }
    }
    func applicationDidResignActive(_ notification: Notification) {
        model.isActive = false
        // The first responder outlives the window losing key, so this still sees the note's caret.
        model.notesHadFocus = model.notesOpen && NSApp.windows.contains { w in
            w.isVisible && !(w.identifier?.rawValue.lowercased().contains("note") ?? false) && w.firstResponder is NotesTextView
        }
    }

    /// `dashy://` links. The store is restored in init, so a link that launched the app is safe to handle here.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { model.handleLink(url) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        for a in model.store.agents { TerminalManager.shared.closeAll(for: a.id) }
        model.notes.flush()
        control.stop()
        remote.stop()
        awake.stop()
        model.store.shutdown()
    }
}

struct DashyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        Window("Dashy", id: "main") {
            RootView()
                .environment(delegate.model)
                .font(Typo.ui(size: 13))
                .frame(minWidth: 980, minHeight: 620)
                .background(OpenWindowBridge(model: delegate.model))
        }
        .defaultSize(width: 1440, height: 900)
        .commands { DashyCommands(model: delegate.model) }

        WindowGroup("Chat", id: "chat", for: UUID.self) { $agentId in
            ChatWindow(agentId: agentId).dashyControls()
                .environment(delegate.model)
        }
        .defaultSize(width: 560, height: 800)

        WindowGroup("Terminal", id: "terminal", for: UUID.self) { $agentId in
            TerminalWindow(agentId: agentId).dashyControls()
                .environment(delegate.model)
        }
        .defaultSize(width: 900, height: 520)

        // One note per window; the id is the note's.
        WindowGroup("Note", id: "note", for: String.self) { $noteId in
            NoteWindow(noteId: noteId).dashyControls()
                .environment(delegate.model)
        }
        .defaultSize(width: 560, height: 420)

        // One widget per window, a live clone of its card in the Widgets tab.
        WindowGroup("Widget", id: "widget", for: WidgetRef.self) { $ref in
            WidgetWindow(ref: ref).dashyControls()
                .environment(delegate.model)
        }
        .defaultSize(width: 420, height: 380)

        // One board entry per window; the id is the entry's.
        WindowGroup("Board", id: "board", for: UUID.self) { $entryId in
            BoardWindow(entryId: entryId).dashyControls()
                .environment(delegate.model)
        }
        .defaultSize(width: 520, height: 640)

        Settings {
            SettingsView().environment(delegate.model).dashyControls()
        }
    }
}

struct DashyCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Agent…") { model.showNewAgent = true }.shortcut(.newAgent)
        }
        CommandGroup(after: .toolbar) {
            // "=" so plain ⌘= (the ⌘+ key without shift) works on US layouts.
            Button("Bigger Text") { model.bumpFontSize(0.1) }.shortcut(.biggerText)
            Button("Smaller Text") { model.bumpFontSize(-0.1) }.shortcut(.smallerText)
            Button("Actual Size") { model.setFonts(scale: 1) }.shortcut(.actualSize)
            SwiftUI.Divider()
        }
        CommandMenu("Agents") {
            Button("Command Palette…") { model.togglePalette() }.shortcut(.palette)
            Button("Go to Agent, Note or Start…") { model.toggleSwitcher() }.shortcut(.goToAgent)
            Button("Filter Agents") { model.collapse(); model.filterFocusToken += 1 }.shortcut(.filter)
            Button("Next Agent Needing You or Finished") { model.jumpToNextNeedingYou() }.shortcut(.nextNeeding)
            // The system's Close ⌘W is stripped from the menu (AppDelegate.freeCommandW); sheets, Settings and
            // pop-out terminals still close with it.
            Button("Archive Agent") {
                if KeyRouter.keyWindowClosesWithCommandW { NSApp.keyWindow?.performClose(nil) } else { model.archiveActive() }
            }.shortcut(.archive)
            Button("Undo Archive") { model.undoLastArchive() }.shortcut(.undoArchive)
            Button("Next Card") { model.stepCard(1) }.shortcut(.nextCard)
            Button("Previous Card") { model.stepCard(-1) }.shortcut(.previousCard)
            Button("Focus Message Box") { model.overviewPaneOpen = true; model.reviewPaneOpen = true; model.composerFocusToken += 1 }.shortcut(.focusComposer)
            Button("Find in Chat") { model.findToken += 1 }.shortcut(.findChat)
            Button("Find in Diff") { model.reviewFindToken += 1 }.shortcut(.findDiff)
            Button("Next Match in Diff") { model.reviewFindStep = (model.reviewFindStep.token + 1, 1) }.shortcut(.nextMatch)
            Button("Previous Match in Diff") { model.reviewFindStep = (model.reviewFindStep.token + 1, -1) }.shortcut(.previousMatch)
            Button("Copy Last Reply") { model.copyLastReply() }.shortcut(.copyReply)
            Button(model.narrator.isActive ? "Stop Reading" : "Read Last Reply Aloud") { model.listenToLastReply() }
                .shortcut(.readAloud)
            Button("Previous Agent") { model.goBack() }.shortcut(.historyBack)
            Button("Next Agent in History") { model.goForward() }.shortcut(.historyForward)
            Menu("Go to Agent") {
                ForEach(1...9, id: \.self) { n in
                    Button("Agent \(n)") { model.jump(toCard: n) }
                        .keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: .command)
                        .disabled(model.showNewAgent)
                }
            }
            Menu("Show") {
                Button("Agents") { model.showTab(.agents) }.shortcut(.tabAgents)
                Button("Later") { model.showLater() }.shortcut(.tabSnoozed).disabled(model.store.snoozed.isEmpty)
                Button("Bookmarks") { model.showTab(.bookmarks) }.shortcut(.tabBookmarks)
                Button("Schedules") { model.showTab(.schedules) }.shortcut(.tabSchedules)
                Button("Archived") { model.showTab(.archived) }.shortcut(.tabArchived)
                Button("Board") { model.showTab(.board) }.shortcut(.tabBoard)
            }
            Button("Pop Out Chat") {
                if let id = model.selected?.id { openWindow(id: "chat", value: id) }
            }.shortcut(.popOutChat)
            Button("Back to Overview") { model.collapse() }.disabled(model.expandedId == nil)
            SwiftUI.Divider()
            Button("Review Changes") { model.toggleReview() }.shortcut(.review)
            Button("Toggle Terminal") { model.toggleTerminal(model.selected) }.shortcut(.terminal)
            Button("Notes") { model.toggleNotes() }.shortcut(.notes)
            Button("New Note") { model.newNote(open: true) }.shortcut(.newNote)
            Button("Find Note…") { model.toggleSwitcher() }.shortcut(.findNote)
            Button("Pop Out Terminal") {
                if let id = model.selected?.id {
                    model.terminalOpen.remove(id)
                    openWindow(id: "terminal", value: id)
                }
            }.shortcut(.popOutTerminal)
            Button("Toggle Side Pane") {
                if model.reviewOpen { model.reviewPaneOpen.toggle() } else { model.overviewPaneOpen.toggle() }
            }.shortcut(.sidePane)
            SwiftUI.Divider()
            Button(model.selected?.record.isBookmarked == true ? "Remove Bookmark" : "Bookmark Agent") {
                if let a = model.selected { model.store.setBookmarked(a.id, !a.record.isBookmarked) }
            }.shortcut(.bookmark)
            Button(model.selected?.record.isPinned == true ? "Unpin Agent" : "Pin Agent") {
                if let a = model.selected { model.store.setPinned(a.id, !a.record.isPinned) }
            }
            Button("Cancel Turn") { model.selected?.cancel() }.shortcut(.cancelTurn)
            Button("Restart Agent") { if let a = model.selected { model.store.restart(a) } }
            Button("Open in Terminal App") { if let a = model.selected { model.openInTerminalApp(a) } }
        }
    }
}
