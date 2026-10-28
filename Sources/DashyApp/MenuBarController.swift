import AppKit
import Observation
import SwiftUI

/// A borderless panel that takes keyboard focus without activating Dashy, so the hotkey doesn't raise the main window.
private final class PickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// The menu bar icon and its picker. An `NSStatusItem` + non-activating panel rather than `MenuBarExtra`
/// or `NSPopover`: the global hotkey has to open it from code, and neither lets you type without activating the app.
@MainActor
@Observable
final class MenuBarController {
    private let model: AppModel
    @ObservationIgnored private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    @ObservationIgnored private let hotKey = HotKeyManager()
    @ObservationIgnored private let panel: PickerPanel
    @ObservationIgnored private let host: NSHostingView<AnyView>
    @ObservationIgnored private var resignObserver: Any?

    /// The chosen chord is taken by another app.
    private(set) var hotKeyFailed = false

    init(model: AppModel) {
        self.model = model
        host = NSHostingView(rootView: AnyView(EmptyView()))
        panel = PickerPanel(contentRect: NSRect(x: 0, y: 0, width: 372, height: 300),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false

        let blur = NSVisualEffectView()
        blur.material = .popover
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 10
        blur.layer?.masksToBounds = true
        host.translatesAutoresizingMaskIntoConstraints = false
        blur.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: blur.leadingAnchor), host.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
            host.topAnchor.constraint(equalTo: blur.topAnchor), host.bottomAnchor.constraint(equalTo: blur.bottomAnchor),
        ])
        panel.contentView = blur

        model.closeMenu = { [weak self] _ in self?.close() }
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(toggle)
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        updateLabel()
        registerHotKey()
    }

    var hotKeyCode: UInt32 { model.store.settings.hotKeyCode ?? HotKeyManager.defaultKeyCode }
    var hotKeyModifiers: UInt32 { model.store.settings.hotKeyModifiers ?? HotKeyManager.defaultModifiers }

    func setHotKey(code: UInt32, modifiers: UInt32) {
        model.store.settings.hotKeyCode = code
        model.store.settings.hotKeyModifiers = modifiers
        registerHotKey()
    }

    private func registerHotKey() {
        hotKeyFailed = !hotKey.register(keyCode: hotKeyCode, modifiers: hotKeyModifiers) { [weak self] in
            self?.toggle()
        }
    }

    @objc func toggle() {
        panel.isVisible ? close() : open()
    }

    func open() {
        guard !panel.isVisible else { return }
        model.resetMenu()
        host.rootView = content
        resize()
        panel.makeKeyAndOrderFront(nil)
        trackSize()
        // The text field can't take focus until the panel is key.
        DispatchQueue.main.async { [weak self] in self?.model.menuFocusToken += 1 }
    }

    func close() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        // A hidden hosting view still re-evaluates its body on every agent update.
        host.rootView = AnyView(EmptyView())
    }

    private var content: AnyView { AnyView(MenuBarContent().environment(model)) }

    /// Fit the panel to its content, hanging from the menu bar under the icon (or the mouse if the icon is hidden).
    private func resize() {
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let anchor: NSRect
        if let b = statusItem.button, let w = b.window { anchor = w.convertToScreen(b.convert(b.bounds, to: nil)) }
        else { anchor = NSRect(origin: NSEvent.mouseLocation, size: .zero) }
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = min(max(anchor.midX - size.width / 2, visible.minX + 8), visible.maxX - size.width - 8)
        let top = min(anchor.minY - 4, visible.maxY)
        let frame = NSRect(x: x, y: top - size.height, width: size.width, height: size.height)
        // Tracking fires on every state change of a listed agent; most don't change the height.
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    /// Keep the panel's height following the list while it's open. Re-armed on every change.
    private func trackSize() {
        guard panel.isVisible else { return }
        withObservationTracking {
            _ = model.menuAgents.map(\.state)
            _ = model.menuComposeTarget
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, self.panel.isVisible else { return }
                self.resize()
                self.trackSize()
            } }
        }
    }

    /// Icon plus the number of agents running or waiting on you; the icon fills while a request waits
    /// on you (the Dock badge counts those). Re-armed on every change.
    private func updateLabel() {
        let (pending, active) = withObservationTracking {
            (model.store.allPending.count, model.activeAgentCount)
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateLabel() } }
        }
        guard let button = statusItem.button else { return }
        button.image = NSImage(systemSymbolName: pending > 0 ? "circle.hexagongrid.fill" : "circle.hexagongrid",
                               accessibilityDescription: "Dashy")
        button.imagePosition = active > 0 ? .imageLeading : .imageOnly
        button.title = active > 0 ? " \(active)" : ""
    }
}
