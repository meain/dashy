import AppKit
import SwiftTerm

/// Bare-key shortcuts (digits to answer questions, `m` to mark a commit reviewed).
/// SwiftUI key equivalents fire before the focused text view sees the key, so these are routed
/// through a local event monitor that steps aside whenever a text input or terminal has focus.
@MainActor
final class KeyRouter {
    static let shared = KeyRouter()

    private var digit: (owner: UUID, handler: (Int) -> Void)?
    /// Esc outside text inputs (leaves the full-window agent view). Returns whether it handled it.
    private var escape: (() -> Bool)?

    /// ⌘A (false) and ⇧⌘A (true).
    var archive: ((_ undo: Bool) -> Void)?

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
                // ⌘A archives and ⇧⌘A undoes it, but only where ⌘A isn't Select All: no text input, no sheet.
                if chars?.lowercased() == "a", e.modifierFlags.intersection([.command, .control, .option]) == .command,
                   !KeyRouter.textInputFocused || KeyRouter.focusedTextIsEmpty, NSApp.keyWindow?.isSheet != true, let h = self.archive {
                    h(e.modifierFlags.contains(.shift))
                    return true
                }
                if isEscape { return mods.isEmpty && !KeyRouter.textInputFocused && (self.escape?() ?? false) }
                return self.handle(chars: chars, mods: mods)
            }
            return handled ? nil : e
        }
    }

    /// A text field has focus but nothing in it, so Select All has nothing to do. The Overview's message
    /// boxes grab focus when a card is clicked, which would otherwise swallow ⌘A.
    static var focusedTextIsEmpty: Bool {
        guard let t = NSApp.keyWindow?.firstResponder as? NSText else { return false }
        return t.string.isEmpty
    }

    static var textInputFocused: Bool {
        guard let r = NSApp.keyWindow?.firstResponder else { return false }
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
}
