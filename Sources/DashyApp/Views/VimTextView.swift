import AppKit
import DashyCore

/// An NSTextView that can speak vim: keys go to a `VimEngine`, which reports the edits and selection to apply.
/// With `vim == nil` it is a plain text view. The caret tells the mode: a line in insert mode, a block otherwise.
class VimTextView: NSTextView {
    private(set) var vim: VimEngine?
    /// The pending command or `/` pattern, for the footer; nil when there is none.
    var onVimStatus: (String?) -> Void = { _ in }

    /// One undo step per vim command, and one per insert session, so `u` undoes `cw` plus what was typed in one go.
    /// Groups are opened lazily by the first edit and closed when a command ends: an empty group would stay on the
    /// stack as a step that undoes nothing.
    private let vimUndo: UndoManager = {
        let m = UndoManager()
        m.groupsByEvent = false
        return m
    }()
    var activeUndoManager: UndoManager? { vim == nil ? nil : vimUndo }

    private var lastStatus: String?
    /// A command (`2d`) or `/` pattern is half typed.
    var hasPendingVimStatus: Bool { lastStatus != nil }
    private var appliedHighlights: [NSRange] = []
    private var lastPasteboardCount = -1

    func setVim(_ on: Bool, startInsert: Bool = false) {
        if on {
            guard vim == nil else { return }
            vim = VimEngine(text: string, caret: selectedRange().location, mode: startInsert ? .insert : .normal)
        } else {
            guard vim != nil else { return }
            closeUndoGroup()
            vim = nil
            publishStatus()
            refreshHighlights()
        }
        updateInsertionPointStateAndRestartTimer(true)
        needsDisplay = true
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        guard let vim, !hasMarkedText() else { super.keyDown(with: event); return }
        syncVim()
        let key = Self.vimKey(event)
        // Typing in insert mode, and anything the engine does not own (arrows, function keys), is the text view's.
        guard let key, vim.mode != .insert || key == .escape else {
            super.keyDown(with: event)
            if vim.mode != .insert { syncVim(); afterVimKey() }
            return
        }
        if vim.mode != .insert {
            closeUndoGroup()
            breakUndoCoalescing()
        }
        loadClipboardRegister()
        let out = vim.handle(key)
        for e in out.edits { insertText(e.replacement, replacementRange: e.range) }
        if let y = out.yanked {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(y, forType: .string)
            lastPasteboardCount = NSPasteboard.general.changeCount
        }
        if out.undo || out.redo { undoStep(redo: out.redo) }
        if vim.mode != .insert { closeUndoGroup() }
        applySelection()
        afterVimKey()
    }

    /// ⌘Z and ⇧⌘Z go to the vim undo stack, which the menu cannot see while a group is open.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if vim != nil, event.type == .keyDown, !hasMarkedText(),
           event.modifierFlags.intersection([.command, .shift, .option, .control]).subtracting(.shift) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "z" {
            undoStep(redo: event.modifierFlags.contains(.shift))
            applySelection()
            afterVimKey()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if vim != nil {
            syncVim()
            afterVimKey()
        }
    }

    static func vimKey(_ e: NSEvent) -> VimKey? {
        switch e.keyCode {
        case 53: return .escape
        case 36, 76: return .enter
        case 51: return .backspace
        default: break
        }
        let mods = e.modifierFlags
        if mods.contains(.command) || mods.contains(.option) { return nil }
        if mods.contains(.control) {
            guard let c = e.charactersIgnoringModifiers?.first, c.isASCII else { return nil }
            return c == "[" ? .escape : .ctrl(Character(c.lowercased()))
        }
        guard let s = e.characters, s.count == 1, let scalar = s.unicodeScalars.first,
              scalar.value >= 0x20, scalar.value != 0x7F, !(0xF700...0xF8FF).contains(scalar.value) else { return nil }
        return .char(s.first!)
    }

    // MARK: Syncing

    /// Hands the engine what the view holds now (typing, clicks, arrow keys, a reload), then takes back its clamped caret.
    private func syncVim() {
        guard let vim else { return }
        vim.sync(text: string, selection: selectedRange())
        applySelection()
    }

    private func applySelection() {
        guard let vim else { return }
        let sel = vim.selection
        if sel != selectedRange() { setSelectedRange(sel) }
        scrollRangeToVisible(NSRange(location: min(vim.caret, (string as NSString).length), length: 0))
    }

    private func afterVimKey() {
        publishStatus()
        refreshHighlights()
        updateInsertionPointStateAndRestartTimer(true)
        needsDisplay = true
    }

    private func loadClipboardRegister() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastPasteboardCount else { return }
        lastPasteboardCount = pb.changeCount
        if let s = pb.string(forType: .string), !s.isEmpty { vim?.setRegister(s) }
    }

    private func publishStatus() {
        let s = vim?.status
        if s != lastStatus { lastStatus = s; onVimStatus(s) }
    }

    /// Called after the text changed, so search highlights follow it.
    func vimTextDidChange() {
        if vim?.highlightsOn == true { syncVim(); refreshHighlights() }
    }

    // MARK: Undo

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        if vim != nil, vimUndo.groupingLevel == 0 { vimUndo.beginUndoGrouping() }
        return super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    }

    private func closeUndoGroup() {
        while vimUndo.groupingLevel > 0 { vimUndo.endUndoGrouping() }
    }

    private func undoStep(redo: Bool) {
        guard let vim else { return }
        closeUndoGroup()
        if redo { vimUndo.redo() } else { vimUndo.undo() }
        // The view now holds the undone text; adopt it with a plain caret where the change was.
        let loc = min(selectedRange().location, (string as NSString).length)
        vim.sync(text: string, selection: NSRange(location: loc, length: 0))
        delegate?.textDidChange?(Notification(name: NSText.didChangeNotification, object: self))
    }

    // MARK: Search highlights

    private func refreshHighlights() {
        guard let lm = layoutManager else { return }
        let wanted = vim?.highlights ?? []
        guard wanted != appliedHighlights else { return }
        let all = NSRange(location: 0, length: (string as NSString).length)
        lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all)
        for r in wanted where NSMaxRange(r) <= all.length {
            lm.addTemporaryAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.35), forCharacterRange: r)
        }
        appliedHighlights = wanted
    }

    // MARK: Block caret

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        guard let vim, vim.mode != .insert else {
            super.drawInsertionPoint(in: rect, color: color, turnedOn: flag)
            return
        }
        var r = rect
        r.size.width = blockWidth()
        super.drawInsertionPoint(in: r, color: color.withAlphaComponent(0.5), turnedOn: flag)
    }

    /// The width of the character under the caret; a space's at a line end.
    private func blockWidth() -> CGFloat {
        let space = ((font ?? .monospacedSystemFont(ofSize: 12, weight: .regular)).maximumAdvancement.width)
        let ns = string as NSString
        let i = selectedRange().location
        guard i < ns.length, ns.character(at: i) != 10, let lm = layoutManager, let tc = textContainer else { return max(space, 6) }
        let glyph = lm.glyphIndexForCharacter(at: i)
        let w = lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tc).width
        return w > 1 ? min(w, space * 8) : max(space, 6)
    }
}
