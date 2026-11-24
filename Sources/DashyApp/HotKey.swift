import AppKit
import Carbon.HIToolbox
import DashyCore
import SwiftUI

/// Global hotkey through Carbon's `RegisterEventHotKey`, which needs no Accessibility permission.
@MainActor
final class HotKeyManager {
    static let defaultKeyCode = UInt32(kVK_ANSI_D)
    static let defaultModifiers = UInt32(controlKey | optionKey)

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    fileprivate var action: (() -> Void)?

    /// False when another app already owns the chord: Carbon fails silently, so surface it.
    @discardableResult
    func register(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) -> Bool {
        unregister()
        self.action = action
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: OSType(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userData -> OSStatus in
            guard let userData else { return noErr }
            let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { MainActor.assumeIsolated { manager.action?() } }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        let id = EventHotKeyID(signature: 0x6461_7368, id: 1)
        return RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef) == noErr
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
        hotKeyRef = nil
        eventHandler = nil
    }
}

/// "⌃⌥D" for a Carbon key code and modifier mask.
enum HotKeyFormatter {
    private static let keys: [UInt32: String] = {
        var m: [UInt32: String] = [:]
        let letterCodes: [UInt32] = [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6]
        for (l, c) in zip("ABCDEFGHIJKLMNOPQRSTUVWXYZ", letterCodes) { m[c] = String(l) }
        let digitCodes: [UInt32] = [29, 18, 19, 20, 21, 23, 22, 26, 28, 25]
        for (d, c) in zip("0123456789", digitCodes) { m[c] = String(d) }
        m[UInt32(kVK_Space)] = "Space"
        m[UInt32(kVK_Return)] = "↩"
        m[UInt32(kVK_Tab)] = "⇥"
        m[UInt32(kVK_LeftArrow)] = "←"
        m[UInt32(kVK_RightArrow)] = "→"
        m[UInt32(kVK_UpArrow)] = "↑"
        m[UInt32(kVK_DownArrow)] = "↓"
        return m
    }()

    static func string(keyCode: UInt32, modifiers: UInt32) -> String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + (keys[keyCode] ?? "?")
    }
}

/// Captures the next chord (with ⌘, ⌃ or ⌥ in it) typed while recording.
struct HotKeyRecorder: View {
    let keyCode: UInt32
    let modifiers: UInt32
    let onCapture: (UInt32, UInt32) -> Void
    @ViewState private var recording = false
    @ViewState private var monitor: Any?

    var body: some View {
        HStack {
            Text(recording ? "Press the new shortcut…" : HotKeyFormatter.string(keyCode: keyCode, modifiers: modifiers))
                .font(Typo.mono(size: 12.5))
            Spacer()
            Button(recording ? "Cancel" : "Record") { recording ? stop() : start() }.buttonStyle(.dashy)
        }
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == UInt16(kVK_Escape) { stop(); return nil }
            var mods: UInt32 = 0
            if e.modifierFlags.contains(.control) { mods |= UInt32(controlKey) }
            if e.modifierFlags.contains(.option) { mods |= UInt32(optionKey) }
            if e.modifierFlags.contains(.shift) { mods |= UInt32(shiftKey) }
            if e.modifierFlags.contains(.command) { mods |= UInt32(cmdKey) }
            // A bare key, or ⇧ with one, would hijack typing everywhere: wait for a chord with ⌘, ⌃ or ⌥.
            guard HotKeyChord.isUsable(modifiers: mods) else { return e }
            stop()
            onCapture(UInt32(e.keyCode), mods)
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
