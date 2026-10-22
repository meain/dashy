import AppKit
import Observation
import SwiftUI

/// The menu bar icon and its popover. An `NSStatusItem` + `NSPopover` rather than `MenuBarExtra`,
/// because the global hotkey has to open the popover from code.
@MainActor
@Observable
final class MenuBarController {
    private let model: AppModel
    @ObservationIgnored private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    @ObservationIgnored private let popover = NSPopover()
    @ObservationIgnored private let hotKey = HotKeyManager()
    /// The app that was frontmost when the popover opened, so Esc and Send hand focus back to it.
    @ObservationIgnored private var previousApp: NSRunningApplication?

    /// The chosen chord is taken by another app.
    private(set) var hotKeyFailed = false

    init(model: AppModel) {
        self.model = model
        popover.behavior = .transient
        let host = NSHostingController(rootView: MenuBarContent().environment(model))
        // Let the popover follow the content's height as agents come and go.
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        model.closeMenu = { [weak self] restore in self?.close(restorePreviousApp: restore) }

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(toggle)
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
        popover.isShown ? close(restorePreviousApp: true) : open()
    }

    func open() {
        guard let button = statusItem.button, !popover.isShown else { return }
        previousApp = NSWorkspace.shared.frontmostApplication
        model.resetMenu()
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        // The text field can't take focus until the window is key.
        DispatchQueue.main.async { [weak self] in
            self?.popover.contentViewController?.view.window?.makeKey()
            self?.model.menuFocusToken += 1
        }
    }

    func close(restorePreviousApp: Bool) {
        popover.performClose(nil)
        if restorePreviousApp, previousApp != NSRunningApplication.current { previousApp?.activate() }
    }

    /// Icon plus the number of requests waiting on you, same as the Dock badge. Re-armed on every change.
    private func updateLabel() {
        let n = withObservationTracking {
            model.store.allPending.count
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateLabel() } }
        }
        guard let button = statusItem.button else { return }
        button.image = NSImage(systemSymbolName: n > 0 ? "circle.hexagongrid.fill" : "circle.hexagongrid",
                               accessibilityDescription: "Dashy")
        button.imagePosition = n > 0 ? .imageLeading : .imageOnly
        button.title = n > 0 ? " \(n)" : ""
    }
}
