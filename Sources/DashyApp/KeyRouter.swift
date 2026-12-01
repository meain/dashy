import AppKit
import SwiftTerm

/// Bare-key shortcuts (digits to answer questions, `m` to mark a commit reviewed).
/// SwiftUI key equivalents fire before the focused text view sees the key, so these are routed
/// through a local event monitor that steps aside whenever a text input or terminal has focus.
@MainActor
final class KeyRouter {
    static let shared = KeyRouter()

    /// A floating panel (the ⌘K switcher, the palette, the quick-agent panel, the image viewer) has the keyboard:
    /// ⌘W must not archive the agent behind it. Read from the model (`AppModel.modalOpen`, set as `modal` by
    /// RootView) rather than stored, so one panel closing can't clear it while another is still up.
    static var modalOpen: Bool { shared.modal?() ?? false }
    var modal: (() -> Bool)?

    private var digit: (owner: UUID, handler: (Int) -> Void)?
    /// Esc outside text inputs (leaves the full-window agent view). Returns whether it handled it.
    private var escape: (() -> Bool)?

    func setEscape(_ handler: @escaping () -> Bool) { escape = handler }
    private var letters: [Character: (owner: UUID, handler: () -> Void)] = [:]
    private var monitor: Any?

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            let chars = e.charactersIgnoringModifiers
            let mods = e.modifierFlags.intersection([.command, .control, .option])
            let isEscape = e.keyCode == 53
            let handled = MainActor.assumeIsolated {
                let chord = ShortcutStore.chord(of: e)
                // The next/previous card keys (⌘] and ⌘[ by default) in a note switch notes instead of stepping cards.
                if let chord, let h = self.noteStep {
                    if chord == Shortcut.nextCard.chord, h(1) { return true }
                    if chord == Shortcut.previousCard.chord, h(-1) { return true }
                }
                // Archive (⌘W) and undo archive (⇧⌘W) are taken here, ahead of the menu, so the window isn't closed;
                // sheets, Settings and pop-out terminals keep ⌘W as their close.
                // Menu chords (⌘J, ⌘], ⌘W, …) would change the selection under the panel. Text editing, ⌘K, ⌘Q and ⌘↩ stay.
                // The palette's own toggle also stays; a plain ⌘P opens ⌘K like ⌘K does.
                let togglesPalette = chord != nil && chord == Shortcut.palette.chord
                if KeyRouter.modalOpen, mods.contains(.command), e.keyCode != 36, !togglesPalette, !"kvcxazq".contains(chars?.lowercased() ?? "") { return true }
                if let chord, chord == Shortcut.archive.chord || chord == Shortcut.undoArchive.chord, let h = self.archive, !KeyRouter.keyWindowClosesWithCommandW {
                    h(chord == Shortcut.undoArchive.chord)
                    return true
                }
                if isEscape { return mods.isEmpty && !KeyRouter.textInputFocused && (self.escape?() ?? false) }
                return self.handle(chars: chars, mods: mods)
            }
            return handled ? nil : e
        }
    }

    /// ⌘[ (-1) and ⌘] (1) with the caret in a note. Returns whether it handled the key.
    var noteStep: ((Int) -> Bool)?

    /// ⌘W (false) and ⇧⌘W (true).
    var archive: ((_ undo: Bool) -> Void)?

    static var keyWindowClosesWithCommandW: Bool {
        guard let w = NSApp.keyWindow else { return true }
        let id = w.identifier?.rawValue.lowercased() ?? ""
        return w.isSheet || id.contains("terminal") || id.contains("note") || id.contains("widget") || id.contains("settings") || w.attachedSheet != nil
    }

    /// The window the debug channel is sending keys to right now (see DebugChannel.send); nil otherwise.
    static weak var debugTarget: NSWindow?

    static var textInputFocused: Bool {
        // `keyWindow` is nil while the app isn't active (the debug channel types into a window without activating
        // Dashy), and then bare keys would be taken from a focused text field.
        guard let r = (NSApp.keyWindow ?? debugTarget)?.firstResponder else { return false }
        return r is NSText || r is TerminalView
    }

    private func handle(chars: String?, mods: NSEvent.ModifierFlags) -> Bool {
        guard mods.isEmpty, !KeyRouter.textInputFocused, let c = chars?.first else { return false }
        if let n = c.wholeNumberValue, n >= 1, n <= 9, let d = digit {
            d.handler(n)
            return true
        }
        if let h = letters[c] {
            h.handler()
            return true
        }
        return false
    }

    func setDigits(owner: UUID, _ handler: @escaping (Int) -> Void) { digit = (owner, handler) }
    func clearDigits(owner: UUID) { if digit?.owner == owner { digit = nil } }

    func setLetter(_ c: Character, owner: UUID, _ handler: @escaping () -> Void) { letters[c] = (owner, handler) }
    func clearLetter(_ c: Character, owner: UUID) { if letters[c]?.owner == owner { letters[c] = nil } }
    /// Everything one owner registered, whatever the keys were bound to when it did.
    func clearLetters(owner: UUID) { letters = letters.filter { $0.value.owner != owner } }
}
