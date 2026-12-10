import AppKit
import DashyCore
import SwiftUI

/// The text view of a note: in markdown a click on a `[ ]` ticks it. Esc does nothing here (⇧⌘J closes the drawer).
final class NotesTextView: VimTextView {
    var ticksCheckboxes = true
    /// Set where Esc should hand the keyboard back (the ⌘K preview): it fires when vim isn't in the middle of
    /// something, so Esc still leaves insert and visual mode first.
    var onEscape: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, let onEscape, !hasMarkedText(), vim == nil || (vim?.mode == .normal && !hasPendingVimStatus) {
            onEscape()
            return
        }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if ticksCheckboxes {
            let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
            for run in MarkdownStyle.runs(string) {
                guard case .checkbox(let done) = run.kind, index >= run.range.location, index <= run.range.location + run.range.length else { continue }
                let mid = NSRange(location: run.range.location + 1, length: 1)
                // Through the text system, so it is undoable and the delegate hears about it.
                if shouldChangeText(in: mid, replacementString: done ? " " : "x") {
                    replaceCharacters(in: mid, with: done ? " " : "x")
                    didChangeText()
                }
                return
            }
        }
        super.mouseDown(with: event)
    }
}

/// Source editor for one note: monospace, coloured by the note's language (markdown included, as source: nothing is rendered).
/// The colours are attributes only, so the text is never touched.
struct NoteEditor: NSViewRepresentable {
    @Binding var text: String
    var ext: String
    var focusToken: Int
    /// False where the editor sits next to a field that already has the caret (the ⌘K preview): it only takes it
    /// when `focusToken` changes.
    var focusOnAppear = true
    var vim = false
    var onVimStatus: (String?) -> Void = { _ in }
    /// See `NotesTextView.onEscape`.
    var onEscape: (() -> Void)?

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NoteEditor
        weak var textView: NotesTextView?
        var synced = ""
        var lastFocusToken = -1
        var lastExt = ""
        private var pending: Task<Void, Never>?
        init(_ p: NoteEditor) { parent = p }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            synced = tv.string
            parent.text = tv.string
            (tv as? VimTextView)?.vimTextDidChange()
            rehighlight(delay: 0.25)
        }

        /// Vim keeps its own undo stack so one command (or insert session) is one step.
        func undoManager(for view: NSTextView) -> UndoManager? { (view as? VimTextView)?.activeUndoManager }

        func rehighlight(delay: Double = 0) {
            pending?.cancel()
            let path = "note." + parent.ext
            pending = Task { [weak self] in
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled, let tv = self?.textView, !tv.hasMarkedText() else { return }
                let snapshot = tv.string
                let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let runs = await CodeHighlighter.shared.colors(snapshot, path: path, dark: dark)
                // Edited again meanwhile: the next pass colours the newer text.
                guard !Task.isCancelled, tv.string == snapshot, let storage = tv.textStorage else { return }
                storage.beginEditing()
                storage.addAttribute(.foregroundColor, value: NSColor.textColor, range: NSRange(location: 0, length: storage.length))
                for run in runs where run.rgb.count == 3 {
                    storage.addAttribute(.foregroundColor, value: NSColor(srgbRed: run.rgb[0], green: run.rgb[1], blue: run.rgb[2], alpha: 1), range: run.range)
                }
                storage.endEditing()
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        let tv = NotesTextView()
        tv.isRichText = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.font = FontSettings.shared.nsMono(size: 12.5)
        tv.textColor = .textColor
        tv.textContainerInset = NSSize(width: 14, height: 10)
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.delegate = context.coordinator
        tv.ticksCheckboxes = ext == "md"
        tv.string = text
        tv.onVimStatus = onVimStatus
        tv.onEscape = onEscape
        // A new note (empty, or just a title line) starts in insert mode so you can type at once.
        let lines = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n", omittingEmptySubsequences: true)
        tv.setVim(vim, startInsert: lines.isEmpty || (lines.count == 1 && lines[0].hasPrefix("#") && text.hasSuffix("\n")))
        context.coordinator.synced = text
        context.coordinator.lastExt = ext
        if !focusOnAppear { context.coordinator.lastFocusToken = focusToken }
        context.coordinator.textView = tv
        scroll.documentView = tv
        context.coordinator.rehighlight()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.parent = self
        guard let tv = scroll.documentView as? NotesTextView else { return }
        tv.ticksCheckboxes = ext == "md"
        tv.onVimStatus = onVimStatus
        tv.onEscape = onEscape
        tv.setVim(vim)
        if text != c.synced {
            // Changed on disk (or by an agent) while the note was open.
            let caret = tv.selectedRange()
            tv.string = text
            c.synced = text
            tv.setSelectedRange(NSRange(location: min(caret.location, (text as NSString).length), length: 0))
            c.rehighlight()
        }
        if ext != c.lastExt {
            c.lastExt = ext
            c.rehighlight()
        }
        if focusToken != c.lastFocusToken {
            c.lastFocusToken = focusToken
            DispatchQueue.main.async { [weak tv] in
                guard let tv, let window = tv.window else { return }
                window.makeFirstResponder(tv)
                tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
            }
        }
    }
}

// MARK: Panel

/// The drawer's content: the tab strip over the open note.
struct NotesPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            NoteTabStrip()
            Rectangle().fill(Palette.line).frame(height: 1)
            if let id = model.selectedNoteId {
                NoteBody(noteId: id, inWindow: false, preview: $model.notesPreview, languageOpen: $model.notesLanguageOpen,
                         onTop: nil, focusToken: model.notesFocusToken)
                    .id(id)
            } else {
                Text("No note open").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Palette.card)
        .overlay(alignment: .top) { if model.notesSwitcherOpen { NoteSwitcher() } }
    }
}

/// One note: its source (or the rendered markdown) and the footer. Used in the drawer and in a note's own window.
struct NoteBody: View {
    let noteId: String
    var inWindow: Bool
    @Binding var preview: Bool
    @Binding var languageOpen: Bool
    /// Only in a note's own window: keep it above other windows.
    var onTop: Binding<Bool>?
    var focusToken: Int
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @ViewState private var confirmDelete = false
    /// The vim command being typed (`2d`) or `/` pattern, shown in the footer.
    @ViewState private var vimStatus: String?

    var body: some View {
        VStack(spacing: 0) {
            content
            Rectangle().fill(Palette.line).frame(height: 1)
            footer
        }
        .background {
            Group {
                Button("") { languageOpen.toggle() }.shortcut(.noteLanguage)
                Button("") { preview.toggle() }.shortcut(.notePreview)
            }
            .frame(width: 0, height: 0).opacity(0).allowsHitTesting(false)
        }
        // An HTML note opens rendered; Edit in the footer (⌥⌘P) switches to the source.
        .onAppear { if model.notes.note(noteId)?.ext == "html" { preview = true } }
        .confirmationDialog("Delete this note?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { model.deleteNote(noteId) }
        } message: { Text("The file moves to the notes .trash folder.") }
    }

    @ViewBuilder private var content: some View {
        if let note = model.notes.note(noteId) {
            let id = noteId
            if preview && note.ext == "html" {
                NoteHTMLView(text: note.text)
            } else if preview && note.ext == "md" {
                ScrollView {
                    MarkdownText(text: note.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
            } else {
                NoteEditor(
                    text: Binding(get: { model.notes.note(id)?.text ?? "" }, set: { model.notes.update(id, text: $0) }),
                    ext: note.ext,
                    focusToken: focusToken,
                    vim: model.store.settings.vimNotes != false,
                    onVimStatus: { vimStatus = $0 })
                    .id(id)
            }
        } else {
            Text("No note open").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var footer: some View {
        let note = model.notes.note(noteId)
        let lang = NoteLanguage.forExt(note?.ext ?? "md")
        let lines = note.map { $0.text.isEmpty ? 0 : $0.text.split(separator: "\n", omittingEmptySubsequences: false).count } ?? 0
        return HStack(spacing: 8) {
            Button { languageOpen.toggle() } label: {
                HStack(spacing: 3) { Text(lang.name); Image(systemName: "chevron.up.chevron.down").imageScale(.small) }
                    .font(Typo.ui(size: 11))
            }
            .buttonStyle(.dashy).help("Language (⌥⌘L)")
            .popover(isPresented: $languageOpen, arrowEdge: .top) { LanguageMenu(noteId: noteId, isPresented: $languageOpen) }
            if note?.ext == "md" || note?.ext == "html" {
                Button { preview.toggle() } label: {
                    Label(preview ? "Edit" : "Preview", systemImage: preview ? "pencil" : "eye").font(Typo.ui(size: 11))
                }
                .buttonStyle(.dashy).help(note?.ext == "html" ? "Show the page rendered (⌥⌘P)" : "Show the markdown rendered (⌥⌘P)")
            }
            Text("\(lines) line\(lines == 1 ? "" : "s")").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
            if let vimStatus {
                Text(vimStatus).font(Typo.mono(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            let pinned = model.notes.isPinned(noteId)
            IconButton(pinned ? "pin.fill" : "pin", help: pinned ? "Unpin" : "Pin as a tab", role: pinned ? .active : .muted) { model.notes.setPinned(noteId, !pinned) }
            IconButton("trash", help: "Delete note") { confirmDelete = true }
            if let onTop {
                IconButton(keepOnTopSymbol(onTop.wrappedValue), help: "Keep this window above others", role: onTop.wrappedValue ? .active : .muted) { onTop.wrappedValue.toggle() }
            }
            if !inWindow {
                IconButton("arrow.up.forward.app", help: "Open this note in its own window") { model.popOutNote(noteId) { openWindow(id: "note", value: noteId) } }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Palette.subtle.opacity(0.4))
    }
}

/// The recent and pinned notes as tabs, a way to start a new one, and the search.
private struct NoteTabStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(model.notes.visibleTabs, id: \.self) { id in
                        if let n = model.notes.note(id) { NoteTab(note: n, selected: id == model.selectedNoteId) }
                    }
                    IconButton("plus", help: "New note (⌥⌘N)", size: .small) { model.newNote() }
                        .padding(.horizontal, 6)
                        // Dropping a tab here sends it to the end of its group.
                        .dropDestination(for: String.self) { items, _ in
                            guard let id = items.first, model.notes.note(id) != nil else { return false }
                            model.notes.moveTab(id, before: nil)
                            return true
                        }
                }
                .padding(.horizontal, 6)
            }
            .wheelScrollsHorizontally()
            Spacer(minLength: 0)
            Button { model.toggleNotesSwitcher() } label: {
                HStack(spacing: 5) { Icon("magnifyingglass", size: .small, framed: false); Text("\(model.notes.notes.count)").font(Typo.ui(size: 11)) }
            }
            .buttonStyle(.dashyBorderless).help("Find a note with filters (title or text, lang:, state:)").padding(.horizontal, 6)
            IconButton("chevron.down", help: "Collapse (⇧⌘J)", size: .small) { model.closeNotes() }
                .padding(.trailing, 8)
        }
        .frame(height: 30)
        .background(Palette.subtle.opacity(0.4))
    }
}

private struct NoteTab: View {
    let note: NoteStore.Note
    let selected: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @ViewState private var hovering = false
    @ViewState private var confirmDelete = false

    var body: some View {
        let pinned = model.notes.isPinned(note.id)
        let popped = model.poppedNotes.contains(note.id)
        HStack(spacing: 5) {
            if pinned { Icon("pin.fill", size: .small, framed: false) }
            Text(note.title).font(Typo.ui(size: 12, weight: selected ? .medium : .regular)).lineLimit(1)
                .frame(maxWidth: 150, alignment: .leading)
                .help(note.title)
            if popped { Icon("arrow.up.forward.app", size: .small, role: .active, framed: false).help("Open in its own window") }
            if !pinned {
                IconButton("xmark", help: "Close tab (the note stays)", size: .small) { model.closeNoteTab(note.id) }
                    .opacity(selected || hovering ? 1 : 0)
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background(selected ? Palette.card : (hovering ? Palette.subtle : .clear), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Palette.line : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // Click selects (and brings its window forward if it has one), double-click opens it in a window,
        // and dragging the tab out of the strip tears it off, like a browser tab.
        .gesture(TapGesture(count: 2).onEnded { popOut() })
        .simultaneousGesture(TapGesture().onEnded {
            model.selectNote(note.id)
            if popped { openWindow(id: "note", value: note.id) }
        })
        .simultaneousGesture(DragGesture(minimumDistance: 14).onEnded { g in
            if abs(g.translation.height) > 40 { popOut() }
        })
        // Drag sideways onto another tab to put this one before it.
        .draggable(note.id)
        .dropDestination(for: String.self) { items, _ in
            guard let id = items.first, model.notes.note(id) != nil else { return false }
            model.notes.moveTab(id, before: note.id)
            return true
        }
        .contextMenu {
            Button("Copy name") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(note.title, forType: .string)
            }
            Divider()
            Button("Move left") { model.notes.shiftTab(note.id, by: -1) }
            Button("Move right") { model.notes.shiftTab(note.id, by: 1) }
            Divider()
            Button(popped ? "Show window" : "Open in window") { popOut() }
            Button(pinned ? "Unpin" : "Pin") { model.notes.setPinned(note.id, !pinned) }
            if !pinned { Button("Close tab") { model.closeNoteTab(note.id) } }
            Divider()
            Button("Delete note…", role: .destructive) { confirmDelete = true }
        }
        // Same confirm as the footer's trash button.
        .confirmationDialog("Delete this note?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { model.deleteNote(note.id) }
        } message: { Text("The file moves to the notes .trash folder.") }
    }

    private func popOut() { model.popOutNote(note.id) { openWindow(id: "note", value: note.id) } }
}

// MARK: Search

/// ⌘P: find a note by title or text.
private struct NoteSwitcher: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    var body: some View {
        let hits = model.notes.search(model.notesQuery)
        let completions = typeCompletions()
        let count = completions.items.isEmpty ? hits.count : completions.items.count
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.tertiary)
                TextField("Find a note by title or text…  (lang:go, lang:all, state:archived)", text: Bindable(model).notesQuery)
                    .textFieldStyle(.plain).font(Typo.ui(size: 13.5))
                    .focused($focused)
                    .onChange(of: model.notesQuery) { model.notesCursor = 0 }
                    .onKeyPress(.downArrow) { model.notesCursor = min(model.notesCursor + 1, max(0, count - 1)); return .handled }
                    .onKeyPress(.upArrow) { model.notesCursor = max(0, model.notesCursor - 1); return .handled }
                    .onKeyPress(.escape) { model.closeNotesSwitcher(); return .handled }
                    .onKeyPress(.tab) {
                        guard completions.items.indices.contains(model.notesCursor) else { return .ignored }
                        complete(completions.items[model.notesCursor].ext, key: completions.key)
                        return .handled
                    }
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.command) {
                            model.newNote(titled: model.notesQuery)
                        } else if completions.items.indices.contains(model.notesCursor) {
                            complete(completions.items[model.notesCursor].ext, key: completions.key)
                        } else if hits.indices.contains(model.notesCursor) {
                            model.selectNote(hits[model.notesCursor].id)
                            model.closeNotesSwitcher()
                        }
                        return .handled
                    }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            if !completions.items.isEmpty {
                VStack(spacing: 1) {
                    ForEach(Array(completions.items.enumerated()), id: \.element.ext) { i, c in
                        HStack(spacing: 8) {
                            Text(c.ext).font(Typo.mono(size: 11)).foregroundStyle(.secondary).frame(width: 46, alignment: .leading)
                            Text(c.name).font(Typo.ui(size: 12.5))
                            Spacer(minLength: 6)
                            Text("\(c.count)").font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(i == model.notesCursor ? Palette.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                        .onTapGesture { complete(c.ext, key: completions.key) }
                    }
                }
            } else if hits.isEmpty {
                Text("No note matches. ⌘↩ makes one with this title.").font(Typo.ui(size: 12)).foregroundStyle(.tertiary).padding(8)
            } else {
                ScrollView {
                    VStack(spacing: 1) {
                        ForEach(Array(hits.prefix(30).enumerated()), id: \.element.id) { i, hit in
                            row(hit, highlighted: i == model.notesCursor)
                                .onTapGesture { model.selectNote(hit.id); model.closeNotesSwitcher() }
                        }
                    }
                }
                .frame(height: min(190, CGFloat(min(hits.count, 30)) * 29))
            }
            Text(footer(completing: completions.key)).font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary).padding(.horizontal, 8)
        }
        .padding(8)
        .frame(width: 520)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line))
        .shadow(color: .black.opacity(0.22), radius: 18, y: 6)
        .padding(.top, 8)
        .task(id: model.notesSwitcherToken) {
            for delay in [0, 60, 150] {
                try? await Task.sleep(for: .milliseconds(delay))
                if Task.isCancelled { return }
                focused = true
            }
        }
    }

    /// Suggestions for the `lang:` word being typed (the last word, with no space after it yet).
    private func typeCompletions() -> (key: String?, items: [(ext: String, name: String, count: Int)]) {
        let q = model.notesQuery
        guard let last = q.split(separator: " ", omittingEmptySubsequences: false).last?.lowercased() else { return (nil, []) }
        if last.hasPrefix("lang:") { return ("lang", model.notes.typeCompletions(prefix: String(last.dropFirst(5)))) }
        if last.hasPrefix("state:") { return ("state", model.notes.stateCompletions(prefix: String(last.dropFirst(6)))) }
        return (nil, [])
    }

    private func complete(_ ext: String, key: String?) {
        var words = model.notesQuery.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        if !words.isEmpty { words.removeLast() }
        model.notesQuery = (words + ["\(key ?? "lang"):\(ext) "]).joined(separator: " ")
    }

    private func footer(completing key: String?) -> String {
        if let key { return "↩ or ⇥ pick a \(key == "state" ? "state" : "language") · esc close" }
        let base = "↩ open · ⌘↩ new note with this title · esc close"
        return NoteStore.parse(model.notesQuery).isDefault ? "markdown only · lang: picks another, lang:all every language, state:archived closed notes (state:active is the default) · " + base : base
    }

    private func row(_ hit: NoteStore.Hit, highlighted: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: model.notes.isPinned(hit.id) ? "pin.fill" : "note.text").imageScale(.small).foregroundStyle(.tertiary).frame(width: 14)
            Text(hit.note.title).font(Typo.ui(size: 12.5, weight: .medium)).lineLimit(1)
            Text(hit.snippet).font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 6)
            let ext = NoteLanguage.forExt(hit.note.ext).ext
            if ext != NoteLanguage.markdown.ext { Text(ext).font(Typo.mono(size: 10)).foregroundStyle(.secondary) }
            Text(NoteAge.text(hit.note.modified)).font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(highlighted ? Palette.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }
}

enum NoteAge {
    static func text(_ d: Date) -> String {
        let s = Date().timeIntervalSince(d)
        if s < 60 { return "now" }
        if s < 3600 { return "\(Int(s / 60))m" }
        if s < 86400 { return "\(Int(s / 3600))h" }
        return "\(Int(s / 86400))d"
    }
}

// MARK: Language

/// The footer chip's menu: type to narrow, ↩ picks the first.
private struct LanguageMenu: View {
    let noteId: String
    @Binding var isPresented: Bool
    @Environment(AppModel.self) private var model
    @ViewState private var query = ""
    @FocusState private var focused: Bool

    var body: some View {
        let current = model.notes.note(noteId)?.ext ?? "md"
        let q = query.lowercased()
        let list = NoteLanguage.all.filter { q.isEmpty || $0.name.lowercased().contains(q) || $0.ext.contains(q) }
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.tertiary)
                TextField("Language", text: $query).textFieldStyle(.plain).font(Typo.ui(size: 12.5)).focused($focused)
                    .onSubmit { if let l = list.first { pick(l) } }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(list) { l in
                        Button { pick(l) } label: {
                            HStack {
                                Text(l.name).font(Typo.ui(size: 12.5))
                                Spacer()
                                Text(".\(l.ext)").font(Typo.mono(size: 10.5)).foregroundStyle(.tertiary)
                                Image(systemName: "checkmark").opacity(l.ext == current ? 1 : 0).imageScale(.small)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 4).contentShape(Rectangle())
                        }
                        .buttonStyle(.dashyBorderless)
                    }
                }
            }
            .frame(maxHeight: 240)
        }
        .padding(6).frame(width: 220)
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    private func pick(_ l: NoteLanguage) {
        model.notes.setExtension(noteId, l.ext)
        isPresented = false
        model.notesFocusToken += 1
    }
}

// MARK: Hosts

/// ⇧⌘J: the scratchpad drawer along the bottom.
struct NotesDrawer: View {
    @Environment(AppModel.self) private var model
    @ViewState private var dragStart: CGFloat?

    var body: some View {
        VStack(spacing: 0) {
            grip
            NotesPanel()
        }
        .frame(height: model.notesHeight)
        .background(Palette.card)
    }

    private var grip: some View {
        Rectangle().fill(Palette.line).frame(height: 1)
            .overlay {
                Color.clear.frame(height: 9).contentShape(Rectangle())
                    .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { g in
                        let s = dragStart ?? model.notesHeight
                        dragStart = s
                        model.notesHeight = min(700, max(140, s - g.translation.height))
                    }.onEnded { _ in dragStart = nil })
            }
    }
}

/// One note in a window of its own. The drawer keeps the note as a tab (marked ↗) and both edit the same file.
struct NoteWindow: View {
    let noteId: String?
    @Environment(AppModel.self) private var model
    @ViewState private var preview = false
    @ViewState private var languageOpen = false
    @ViewState private var onTop = false
    @ViewState private var focusToken = 0

    var body: some View {
        Group {
            if let id = noteId, let note = model.notes.note(id) {
                NoteBody(noteId: id, inWindow: true, preview: $preview, languageOpen: $languageOpen,
                         onTop: $onTop, focusToken: focusToken)
                    .background(Palette.card)
                    .navigationTitle(note.title)
                    .background(WindowLevelSetter(onTop: onTop))
                    .onAppear { model.noteWindowOpened(id); focusToken += 1 }
                    .onDisappear { model.noteWindowClosed(id) }
            } else {
                Text("This note is gone").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 420, minHeight: 260)
    }
}

/// Floats the window above others while on.
struct WindowLevelSetter: NSViewRepresentable {
    let onTop: Bool
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { view.window?.level = onTop ? .floating : .normal }
    }
}

// MARK: Launcher

/// The always-visible strip along the bottom of Overview: opens the drawer, on a pinned or recent note, or on a new one.
struct NotesLauncher: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(chips, id: \.self) { id in
                        if let n = model.notes.note(id) { chip(n) }
                    }
                    IconButton("plus", help: "New note", size: .small) { model.newNote(open: true) }
                }
            }
            .wheelScrollsHorizontally()
            Spacer(minLength: 0)
            if !model.notes.notes.isEmpty {
                Text("\(model.notes.notes.count) note\(model.notes.notes.count == 1 ? "" : "s")").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
            }
            if DashyPaths.isDebugInstance {
                Text("debug").font(Typo.mono(size: 9.5)).foregroundStyle(Color.orange.opacity(0.75))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Palette.subtle.opacity(0.35))
        .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 1) }
    }

    /// Pinned and open tabs, topped up with the newest notes.
    private var chips: [String] {
        var ids = model.notes.visibleTabs
        for n in model.notes.notes where ids.count < 5 && !ids.contains(n.id) && !n.text.isEmpty && !model.notes.closed.contains(n.id) { ids.append(n.id) }
        return ids
    }

    private func chip(_ n: NoteStore.Note) -> some View {
        Button { model.openNotes(selecting: n.id) } label: {
            HStack(spacing: 4) {
                if model.notes.isPinned(n.id) { Image(systemName: "pin.fill").imageScale(.small).foregroundStyle(.secondary) }
                Text(n.title).font(Typo.ui(size: 11.5)).lineLimit(1).frame(maxWidth: 130, alignment: .leading)
            }
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 3).fill(model.notes.isPinned(n.id) ? Color.yellow.opacity(0.18) : Palette.card))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Palette.line))
        }
        .buttonStyle(.plain)
        .help(n.preview.isEmpty ? n.title : n.preview)
    }
}
