import DashyCore
import SwiftUI

/// One screen: Overview. Double-clicking a card opens that agent full-window until you go back.
struct RootView: View {
    @Environment(AppModel.self) private var model

    /// Nothing at all to list in any tab: no agents (live, starting or archived), schedules or board entries.
    private var nothingYet: Bool {
        model.store.agents.isEmpty && model.store.archived.isEmpty && model.quickStartJobs.isEmpty
            && model.store.schedules.isEmpty && model.store.board.isEmpty
    }

    var body: some View {
        @Bindable var model = model
        Group {
            if let a = model.expanded, model.reviewOpen {
                ReviewView(agent: a).id("review-\(a.id)")
            } else if nothingYet {
                EmptyStateView()
            } else {
                // Its tabs say why they are empty, so Schedules, Board and Archived stay reachable with no agents.
                OverviewView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            // Beside the chat pane, not over it.
            if model.notesOpen {
                let paneShown = model.reviewOpen ? model.reviewPaneOpen : model.overviewPaneOpen
                NotesDrawer().padding(.trailing, paneShown ? model.paneWidth : 0)
                    .transition(.move(edge: .bottom))
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.notesOpen)
        .overlay { if model.switcherOpen { SwitcherView() } }
        .overlay { if model.paletteOpen { PaletteView() } }
        .overlay { if let v = model.imageViewer { ImageViewerView(state: v).id(v.id) } }
        .dashyControls()
        // Every view draws its own header (and traffic lights), so the system toolbar stays hidden.
        .toolbar(.hidden, for: .windowToolbar)
        .background(HiddenWindowTitle())
        .sheet(isPresented: $model.showNewAgent) {
            NewAgentSheet(startAtMessage: model.linkStartsAtMessage).environment(model).dashyControls()
        }
        .sheet(isPresented: Binding(get: { model.taggingId != nil }, set: { if !$0 { model.taggingId = nil } })) {
            if let id = model.taggingId { TagSheet(agentId: id).environment(model).dashyControls() }
        }
        .sheet(isPresented: Binding(get: { model.snoozingId != nil }, set: { if !$0 { model.snoozingId = nil } })) {
            if let id = model.snoozingId { SnoozeSheet(agentId: id).environment(model).dashyControls() }
        }
        .sheet(isPresented: Binding(get: { model.filePopupState != nil }, set: { if !$0 { model.filePopupState = nil } })) {
            if let s = model.filePopupState { FilePopupSheet(state: s).environment(model).dashyControls() }
        }
        .sheet(item: $model.viewedSubagent) { c in
            SubagentSheet(agent: c).environment(model).dashyControls()
        }
        // The banner's check: at launch, and when coming back to Dashy at most every five minutes.
        .task { model.health.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.health.refresh(minInterval: 300)
        }
        .onAppear {
            // Esc (outside text inputs) leaves the full-window view.
            let app = self.model
            KeyRouter.shared.modal = { [weak app] in app?.modalOpen ?? false }
            KeyRouter.shared.archive = { [weak app] undo in
                if undo { app?.undoLastArchive() }
                // ⌘W with the caret in a note closes its tab, not the agent behind the drawer.
                else if app?.notesOpen == true, NSApp.keyWindow?.firstResponder is NotesTextView { app?.closeCurrentNoteTab() }
                else { app?.archiveActive() }
            }
            KeyRouter.shared.noteStep = { [weak app] step in
                guard let app, app.notesOpen, AppModel.caretInDrawerNote else { return false }
                app.stepNote(step)
                return true
            }
            KeyRouter.shared.setEscape { [weak app] in
                if app?.imageViewer != nil { app?.imageViewer = nil; return true }
                guard let app, app.expandedId != nil else { return false }
                app.collapse()
                return true
            }
        }
        .overlay(alignment: .bottom) {
            if let n = model.notice {
                HStack(spacing: 10) {
                    Image(systemName: "clock").foregroundStyle(.secondary)
                    Text(n.text).font(Typo.ui(size: 12.5)).lineLimit(2)
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator))
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let u = model.undoArchive {
                HStack(spacing: 10) {
                    Image(systemName: "archivebox").foregroundStyle(.secondary)
                    Text("\(u.title)" + (model.store.archived.first { $0.id == u.id }?.isBookmarked == true ? " · it stays under Bookmarks" : ""))
                        .font(Typo.ui(size: 12.5)).lineLimit(1)
                    Button("Undo") { model.undoLastArchive() }.buttonStyle(.dashy).controlSize(.small)
                }
                .onHover { model.undoHovering = $0 }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator))
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.undoArchive?.id)
        .animation(.easeOut(duration: 0.2), value: model.notice?.id)
        .alert("Something went wrong", isPresented: Binding(
            get: { model.store.lastError != nil },
            set: { if !$0 { model.store.lastError = nil } })
        ) {
            Button("OK") { model.store.lastError = nil }
        } message: {
            Text(model.store.lastError ?? "")
        }
    }
}

/// First launch, or everything deleted: Overview's header (lights, drag region, ⌘N button) over a welcome.
struct EmptyStateView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(spacing: 0) {
            OverviewHeader().padding(.trailing, 22)
            HealthBanner()
            if model.store.settings.showsWelcome {
                WelcomeView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
            VStack(spacing: 14) {
                Image(systemName: "sparkles.rectangle.stack").font(Typo.ui(size: 40)).foregroundStyle(.tertiary)
                Text("No agents yet").font(Typo.ui(size: 16, weight: .semibold))
                VStack(spacing: 4) {
                    Text("⌘N starts an agent in a folder you pick.")
                    Text("⌘K takes a question or a task: it answers, or picks the folder and starts one.")
                }
                .font(Typo.ui(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack(spacing: 8) {
                    Button("New Agent…") { model.showNewAgent = true }.buttonStyle(.dashyProminent)
                    Button("Quick Agent…") { model.openQuickStart() }.buttonStyle(.dashy)
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            NotesLauncher()
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
    }
}

/// Hides the system window title and toolbar: every view draws its own header and traffic lights.
struct HiddenWindowTitle: NSViewRepresentable {
    /// Re-applies after resizes and full-screen changes, which make AppKit lay the lights out again.
    final class Coordinator: @unchecked Sendable {
        var observers: [NSObjectProtocol] = []
        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let c = context.coordinator
        DispatchQueue.main.async { [c] in
            Self.apply(v.window)
            guard let w = v.window else { return }
            let names: [Notification.Name] = [NSWindow.didResizeNotification, NSWindow.didExitFullScreenNotification,
                                              NSWindow.didEnterFullScreenNotification, NSWindow.didEndLiveResizeNotification]
            let reapply: @Sendable (Notification) -> Void = { [weak w] _ in
                MainActor.assumeIsolated { Self.apply(w) }
            }
            c.observers = (names + [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification]).map {
                NotificationCenter.default.addObserver(forName: $0, object: w, queue: .main, using: reapply)
            }
            // A sheet closing makes AppKit lay the lights out again with no window-level event: watch them directly.
            for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                guard let button = w.standardWindowButton(b) else { continue }
                button.postsFrameChangedNotifications = true
                c.observers.append(NotificationCenter.default.addObserver(
                    forName: NSView.frameDidChangeNotification, object: button, queue: .main, using: reapply))
            }
        }
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        DispatchQueue.main.async { Self.apply(v.window) }
        // Hiding the toolbar can hide the title bar container after this first pass; re-assert.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { Self.apply(v.window) }
    }

    private static func toolbarViews(in v: NSView) -> [NSView] {
        v.subviews.flatMap { s in
            String(describing: type(of: s)).contains("NSToolbarView") ? [s] : toolbarViews(in: s)
        }
    }

    /// No title, and content that runs under a transparent title bar: each view draws its own header there.
    private static func apply(_ w: NSWindow?) {
        guard let w else { return }
        w.titleVisibility = .hidden
        // The debug instance gets a faintly warm window background, so it can be told apart from the primary one.
        if DashyPaths.isDebugInstance {
            w.backgroundColor = NSColor(name: nil) { a in
                a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(red: 0.17, green: 0.15, blue: 0.12, alpha: 1) : NSColor(red: 0.97, green: 0.94, blue: 0.89, alpha: 1)
            }
        }
        w.titlebarAppearsTransparent = true
        w.styleMask.insert(.fullSizeContentView)
        // The traffic lights must stay visible even when the toolbar is hidden.
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = w.standardWindowButton(b) else { continue }
            button.isHidden = false
            button.alphaValue = 1
            var s = button.superview
            while let v = s, v !== w.contentView {
                v.isHidden = false
                v.alphaValue = 1
                s = v.superview
            }
        }
        // The headers draw their own lights (`HeaderTrafficLights`): AppKit keeps moving the
        // system ones (e.g. while a sheet is up), so hide them.
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            w.standardWindowButton(b)?.isHidden = true
        }
        // Unhiding the title bar container above also revealed the toolbar; keep it hidden.
        if let root = w.contentView?.superview {
            for t in toolbarViews(in: root) { t.isHidden = true }
        }
    }
}

/// Close, minimize and zoom drawn by us for Overview, so they stay put whatever AppKit does to the title bar.
struct HeaderTrafficLights: View {
    @Environment(\.controlActiveState) private var active
    @ViewState private var hovering = false

    private var window: NSWindow? { NSApp.mainWindow ?? NSApp.keyWindow }

    var body: some View {
        HStack(spacing: 9) {
            light(Color(red: 1, green: 0.373, blue: 0.341), "xmark", "Close", help: "Close") { window?.performClose(nil) }
            light(Color(red: 0.996, green: 0.737, blue: 0.18), "minus", "Minimise", help: "Minimise") { window?.miniaturize(nil) }
            light(Color(red: 0.157, green: 0.784, blue: 0.251), "arrow.up.left.and.arrow.down.right", "Full Screen",
                  help: "Enter Full Screen · ⌥ click to zoom") {
                // Like the system button: Option-click zooms, a plain click toggles full screen.
                if NSEvent.modifierFlags.contains(.option) { window?.zoom(nil) } else { window?.toggleFullScreen(nil) }
            }
        }
        .onHover { hovering = $0 }
    }

    private func light(_ color: Color, _ glyph: String, _ label: String, help: String,
                       action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Circle().fill(active == .inactive ? Color.secondary.opacity(0.35) : color)
                Circle().strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5)
                if hovering {
                    Image(systemName: glyph).font(Typo.ui(size: 7.5, weight: .bold)).foregroundStyle(Color.black.opacity(0.6))
                }
            }
            .frame(width: 14, height: 14)
            .padding(3)
            .contentShape(Rectangle())
            .padding(-3)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel(label)
        .help(help)
    }
}

/// Lets a header drag the window, since there is no title bar to grab.
struct WindowDragRegion: NSViewRepresentable {
    final class V: NSView { override var mouseDownCanMoveWindow: Bool { true } }
    func makeNSView(context: Context) -> NSView { V() }
    func updateNSView(_ v: NSView, context: Context) {}
}
