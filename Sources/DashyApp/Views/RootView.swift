import DashyCore
import SwiftUI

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
        .dashyControls()
        .mainToolbars()
        .toolbar(model.expanded == nil ? .hidden : .automatic, for: .windowToolbar)
        .background(HiddenWindowTitle(toolbarVisible: model.expanded != nil))
        .sheet(isPresented: $model.showNewAgent) {
            NewAgentSheet().environment(model).dashyControls()
        }
        .sheet(isPresented: Binding(get: { model.editingScheduleId != nil }, set: { if !$0 { model.editingScheduleId = nil } })) {
            if let id = model.editingScheduleId { ScheduleEditorSheet(scheduleId: id).environment(model).dashyControls() }
        }
        .sheet(item: $model.viewedSubagent) { c in
            SubagentSheet(agent: c).environment(model).dashyControls()
        }
        .onAppear {
            // Esc (outside text inputs) leaves the full-window view.
            let app = self.model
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
            .keyboardShortcut("[", modifiers: .command)
            .help("Back to Overview (⌘[ or esc)")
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

    /// The system's own y for each light, remembered before we move them.
    private static var systemY: [UInt: CGFloat] = [:]

    /// Re-applies after resizes and full-screen changes, which make AppKit lay the lights out again.
    final class Coordinator {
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
        DispatchQueue.main.async {
            Self.apply(v.window, toolbarVisible: show)
            guard let w = v.window else { return }
            let names: [Notification.Name] = [NSWindow.didResizeNotification, NSWindow.didExitFullScreenNotification,
                                              NSWindow.didEnterFullScreenNotification, NSWindow.didEndLiveResizeNotification]
            let reapply: (Notification) -> Void = { [weak c, weak w] _ in
                guard let c else { return }
                Self.apply(w, toolbarVisible: c.show)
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
        // On Overview, line the lights up with the header's vertical centre; elsewhere use the system spot.
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = w.standardWindowButton(b), let parent = button.superview else { continue }
            let key = b.rawValue
            if systemY[key] == nil { systemY[key] = button.frame.origin.y }
            var y = systemY[key] ?? button.frame.origin.y
            if !toolbarVisible {
                let headerMid = 20 * max(1, FontSettings.shared.scale)
                let inWindow = NSPoint(x: 0, y: w.frame.height - headerMid)
                y = parent.convert(inWindow, from: nil).y - button.frame.height / 2
            }
            if abs(button.frame.origin.y - y) > 0.5 { button.setFrameOrigin(NSPoint(x: button.frame.origin.x, y: y)) }
        }
        // Unhiding the title bar container above also revealed the toolbar; keep it hidden on Overview.
        if let root = w.contentView?.superview {
            for t in toolbarViews(in: root) { t.isHidden = !toolbarVisible }
        }
    }
}

/// Lets a header drag the window, since there is no title bar to grab.
struct WindowDragRegion: NSViewRepresentable {
    final class V: NSView { override var mouseDownCanMoveWindow: Bool { true } }
    func makeNSView(context: Context) -> NSView { V() }
    func updateNSView(_ v: NSView, context: Context) {}
}
