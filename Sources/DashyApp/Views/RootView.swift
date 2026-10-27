import DashyCore
import SwiftUI

/// A quiet label on the debug instance, so it isn't mistaken for the primary one.
struct DebugPill: View {
    var body: some View {
        Text("debug")
            .font(Typo.mono(size: 9.5))
            .foregroundStyle(Color.orange.opacity(0.75))
            .padding(10)
            .allowsHitTesting(false)
    }
}

/// One screen: Overview. Double-clicking a card opens that agent full-window until you go back.
struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            if let a = model.expanded {
                if model.reviewOpen {
                    ReviewView(agent: a).id("review-\(a.id)")
                } else {
                    FocusView(agent: a).id(a.id)
                }
            } else if model.store.agents.isEmpty && model.store.archived.isEmpty {
                EmptyStateView()
            } else {
                OverviewView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomLeading) { if DashyPaths.isDebugInstance { DebugPill() } }
        .dashyControls()
        .mainToolbars()
        // Overview and Review draw their own header (and traffic lights); the chat view keeps the system toolbar.
        .toolbar(model.expanded == nil || model.reviewOpen ? .hidden : .automatic, for: .windowToolbar)
        .background(HiddenWindowTitle(toolbarVisible: model.expanded != nil && !model.reviewOpen))
        .sheet(isPresented: $model.showNewAgent) {
            NewAgentSheet().environment(model).dashyControls()
        }
        .sheet(isPresented: Binding(get: { model.editingScheduleId != nil }, set: { if !$0 { model.editingScheduleId = nil } })) {
            if let id = model.editingScheduleId { ScheduleEditorSheet(scheduleId: id).environment(model).dashyControls() }
        }
        .sheet(isPresented: Binding(get: { model.taggingId != nil }, set: { if !$0 { model.taggingId = nil } })) {
            if let id = model.taggingId { TagSheet(agentId: id).environment(model).dashyControls() }
        }
        .sheet(item: $model.viewedSubagent) { c in
            SubagentSheet(agent: c).environment(model).dashyControls()
        }
        .onAppear {
            // Esc (outside text inputs) leaves the full-window view.
            let app = self.model
            KeyRouter.shared.archive = { [weak app] undo in
                if undo { app?.undoLastArchive() } else { app?.archiveActive() }
            }
            KeyRouter.shared.setEscape { [weak app] in
                guard let app, app.expandedId != nil else { return false }
                if app.reviewOpen { app.reviewOpen = false } else { app.collapse() }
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
                    Text("Archived \(u.title)" + (model.store.archived.first { $0.id == u.id }?.isBookmarked == true ? " · it stays under Bookmarks" : ""))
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
        .alert("Archive a working agent?", isPresented: Binding(
            get: { model.confirmArchive != nil },
            set: { if !$0 { model.confirmArchive = nil } })
        ) {
            Button("Archive") {
                if let a = model.store.agent(model.confirmArchive) { model.archive(a, removeWorkspace: false) }
                model.confirmArchive = nil
            }
            Button("Cancel", role: .cancel) { model.confirmArchive = nil }
        } message: {
            Text("\(model.store.agent(model.confirmArchive)?.title ?? "This agent") is in the middle of a turn. Archiving stops it; ⇧⌘W brings it back.")
        }
        .sheet(isPresented: $model.showShortcuts) {
            ShortcutsSheet().environment(model).dashyControls()
        }
    }
}

/// The leading toolbar content: the Dashy label, or the back button in a full-window view.
struct NavLeading: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.expanded != nil {
            Button { model.collapse() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                    Text("Overview")
                    Kbd("esc")
                }
            }
            .buttonStyle(.dashyBorderless)
            .help("Back to Overview (esc)")
        } else {
            Text("Dashy").font(Typo.ui(size: 13, weight: .semibold)).padding(.leading, 4)
        }
    }
}

/// macOS 26 draws a glass capsule around toolbar items; this drops it from the leading one.
@available(macOS 26.0, *)
struct NavToolbar: ToolbarContent {
    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) { NavLeading() }
            .sharedBackgroundVisibility(.hidden)
    }
}

struct NavToolbarLegacy: ToolbarContent {
    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) { NavLeading() }
    }
}

struct MainToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            let needs = model.store.needsYouCount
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
            if let awake = AppDelegate.shared?.awake, awake.isHolding {
                Button {
                    model.store.settings.keepAwakeWhileWorking = false
                    awake.update()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "moon.fill").font(Typo.ui(size: 10))
                        Text("awake · \(awake.working) working")
                    }
                    .font(Typo.ui(size: 11.5)).foregroundStyle(Palette.work)
                    .padding(.horizontal, 8).padding(.vertical, 2.5)
                    .background(Palette.work.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Dashy is keeping the Mac awake while agents work. Click to turn this off.")
            }
            Text("\(model.store.totalAgentCount) agents")
                .help(model.store.archived.isEmpty ? "" : "\(model.store.agents.count) active, \(model.store.archived.count) archived")
                .font(Typo.ui(size: 12))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
            Button { model.showNewAgent = true } label: { Image(systemName: "plus").font(Typo.ui(size: 14)) }
                .buttonStyle(.dashyBorderless)
                .help("New agent (⌘N)")
        }
    }
}

struct EmptyStateView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkles.rectangle.stack").font(Typo.ui(size: 40)).foregroundStyle(.tertiary)
            Text("No agent selected").font(Typo.ui(size: 16, weight: .semibold))
            Text("Start one with ⌘N, or pick one from the sidebar.").foregroundStyle(.secondary)
            Button("New Agent…") { model.showNewAgent = true }.keyboardShortcut(.defaultAction)
        }
    }
}

extension View {
    func mainToolbars() -> some View {
        modifier(MainToolbars())
    }
}

private struct MainToolbars: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.toolbar { NavToolbar() }.toolbar { MainToolbar() }
        } else {
            content.toolbar { NavToolbarLegacy() }.toolbar { MainToolbar() }
        }
    }
}

/// Hides the system window title (the toolbar shows our own label) without
/// `.toolbar(removing: .title)`, which also pulls the right-hand toolbar group to the left.
struct HiddenWindowTitle: NSViewRepresentable {
    /// False on Overview, which draws its own header; only the traffic lights remain then.
    var toolbarVisible: Bool

    /// Re-applies after resizes and full-screen changes, which make AppKit lay the lights out again.
    final class Coordinator: @unchecked Sendable {
        var show = false
        var observers: [NSObjectProtocol] = []
        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let show = toolbarVisible
        let c = context.coordinator
        c.show = show
        DispatchQueue.main.async { [c] in
            Self.apply(v.window, toolbarVisible: show)
            guard let w = v.window else { return }
            let names: [Notification.Name] = [NSWindow.didResizeNotification, NSWindow.didExitFullScreenNotification,
                                              NSWindow.didEnterFullScreenNotification, NSWindow.didEndLiveResizeNotification]
            let reapply: @Sendable (Notification) -> Void = { [weak c, weak w] _ in
                MainActor.assumeIsolated {
                    guard let c else { return }
                    Self.apply(w, toolbarVisible: c.show)
                }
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
        let show = toolbarVisible
        context.coordinator.show = show
        DispatchQueue.main.async { Self.apply(v.window, toolbarVisible: show) }
        // Hiding the toolbar can hide the title bar container after this first pass; re-assert.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { Self.apply(v.window, toolbarVisible: show) }
    }

    private static func toolbarViews(in v: NSView) -> [NSView] {
        v.subviews.flatMap { s in
            String(describing: type(of: s)).contains("NSToolbarView") ? [s] : toolbarViews(in: s)
        }
    }

    /// No title, and content that runs under a transparent title bar: Overview draws its own headers there.
    private static func apply(_ w: NSWindow?, toolbarVisible: Bool) {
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
        // On Overview the header draws its own lights (`HeaderTrafficLights`): AppKit keeps moving the
        // system ones (e.g. while a sheet is up), so hide them there.
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            w.standardWindowButton(b)?.isHidden = !toolbarVisible
        }
        // Unhiding the title bar container above also revealed the toolbar; keep it hidden on Overview.
        if let root = w.contentView?.superview {
            for t in toolbarViews(in: root) { t.isHidden = !toolbarVisible }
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
            light(Color(red: 1, green: 0.373, blue: 0.341), "xmark") { window?.performClose(nil) }
            light(Color(red: 0.996, green: 0.737, blue: 0.18), "minus") { window?.miniaturize(nil) }
            light(Color(red: 0.157, green: 0.784, blue: 0.251), "plus") { window?.zoom(nil) }
        }
        .onHover { hovering = $0 }
    }

    private func light(_ color: Color, _ glyph: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Circle().fill(active == .inactive ? Color.secondary.opacity(0.35) : color)
                Circle().strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5)
                if hovering {
                    Image(systemName: glyph).font(Typo.ui(size: 7.5, weight: .bold)).foregroundStyle(Color.black.opacity(0.6))
                }
            }
            .frame(width: 14, height: 14)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
    }
}

/// Lets a header drag the window, since there is no title bar to grab.
struct WindowDragRegion: NSViewRepresentable {
    final class V: NSView { override var mouseDownCanMoveWindow: Bool { true } }
    func makeNSView(context: Context) -> NSView { V() }
    func updateNSView(_ v: NSView, context: Context) {}
}
