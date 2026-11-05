import AppKit
import DashyCore
import SwiftUI

/// The text view of a note: Esc closes the drawer, and a click on a `[ ]` ticks it.
final class NotesTextView: NSTextView {
    var onEscape: () -> Void = {}

    override func cancelOperation(_ sender: Any?) { onEscape() }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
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
        super.mouseDown(with: event)
    }
}

/// Live-styled markdown editor for one note. The text is never touched by the styling, only its attributes.
struct NoteEditor: NSViewRepresentable {
    @Binding var text: String
    var focusToken: Int
    var onEscape: () -> Void

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NoteEditor
        weak var textView: NotesTextView?
        var synced = ""
        var lastFocusToken = -1
        init(_ p: NoteEditor) { parent = p }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            synced = tv.string
            parent.text = tv.string
            if !tv.hasMarkedText() { NoteEditor.restyle(tv) }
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
        tv.textContainerInset = NSSize(width: 16, height: 10)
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
        tv.onEscape = onEscape
        tv.string = text
        context.coordinator.synced = text
        context.coordinator.textView = tv
        scroll.documentView = tv
        NoteEditor.restyle(tv)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.parent = self
        guard let tv = scroll.documentView as? NotesTextView else { return }
        tv.onEscape = onEscape
        if text != c.synced {
            // Changed on disk while the note was open.
            let caret = tv.selectedRange()
            tv.string = text
            c.synced = text
            tv.setSelectedRange(NSRange(location: min(caret.location, (text as NSString).length), length: 0))
            NoteEditor.restyle(tv)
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

    // MARK: Styling

    @MainActor
    static func restyle(_ tv: NSTextView) {
        guard let storage = tv.textStorage else { return }
        let fonts = FontSettings.shared
        let body = fonts.nsUI(size: 13.5)
        let mono = fonts.nsMono(size: 12.5)
        let full = NSRange(location: 0, length: storage.length)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 2.5
        let base: [NSAttributedString.Key: Any] = [.font: body, .foregroundColor: NSColor.textColor, .paragraphStyle: para]
        tv.typingAttributes = base
        let codeBg = NSColor.labelColor.withAlphaComponent(0.08)
        func traits(_ f: NSFont, _ t: NSFontTraitMask) -> NSFont { NSFontManager.shared.convert(f, toHaveTrait: t) }

        storage.beginEditing()
        storage.setAttributes(base, range: full)
        for run in MarkdownStyle.runs(storage.string) where NSMaxRange(run.range) <= storage.length {
            var a: [NSAttributedString.Key: Any] = [:]
            switch run.kind {
            case .heading(let n):
                let size: CGFloat = [20, 17, 15, 14, 13.5, 13.5][min(n, 6) - 1]
                a = [.font: traits(fonts.nsUI(size: size), .boldFontMask)]
            case .bold: a = [.font: traits(body, .boldFontMask)]
            case .italic: a = [.font: traits(body, .italicFontMask)]
            case .code, .fence: a = [.font: mono, .backgroundColor: codeBg]
            case .quote: a = [.foregroundColor: NSColor.secondaryLabelColor, .font: traits(body, .italicFontMask)]
            case .bullet: a = [.foregroundColor: NSColor.controlAccentColor, .font: traits(body, .boldFontMask)]
            case .checkbox(let done): a = [.font: mono, .foregroundColor: done ? NSColor.secondaryLabelColor : NSColor.controlAccentColor]
            case .done: a = [.foregroundColor: NSColor.secondaryLabelColor, .strikethroughStyle: NSUnderlineStyle.single.rawValue]
            case .link: a = [.foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue]
            case .markup: a = [.foregroundColor: NSColor.tertiaryLabelColor]
            }
            storage.addAttributes(a, range: run.range)
        }
        storage.endEditing()
    }
}

/// ⌥⌘J: the scratchpad. A list of notes on the left, the open note on the right.
struct NotesDrawer: View {
    @Environment(AppModel.self) private var model
    @ViewState private var dragStart: CGFloat?
    @ViewState private var confirmDelete = false

    var body: some View {
        VStack(spacing: 0) {
            grip
            HStack(spacing: 0) {
                rail.frame(width: 220)
                Rectangle().fill(Palette.line).frame(width: 1)
                editor
            }
        }
        .frame(height: model.notesHeight)
        .background(Palette.card)
        .shadow(color: .black.opacity(0.12), radius: 10, y: -2)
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

    private var rail: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Notes").font(Typo.ui(size: 12, weight: .semibold))
                Text("\(model.notes.notes.count)").font(Typo.ui(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button { model.newNote() } label: { Image(systemName: "plus") }
                    .buttonStyle(.dashyBorderless).help("New note")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(model.notes.notes) { n in NoteRow(note: n, selected: n.id == model.selectedNoteId) }
                }
                .padding(.horizontal, 6).padding(.bottom, 6)
            }
        }
    }

    @ViewBuilder private var editor: some View {
        if let id = model.selectedNoteId, model.notes.note(id) != nil {
            NoteEditor(
                text: Binding(get: { model.notes.note(id)?.text ?? "" }, set: { model.notes.update(id, text: $0) }),
                focusToken: model.notesFocusToken,
                onEscape: { model.closeNotes() })
                .id(id)
                .overlay(alignment: .topTrailing) {
                    HStack(spacing: 2) {
                        Button { confirmDelete = true } label: { Image(systemName: "trash") }
                            .buttonStyle(.dashyBorderless).help("Delete note (kept in the notes .trash folder)")
                        Button { model.closeNotes() } label: { Image(systemName: "xmark") }
                            .buttonStyle(.dashyBorderless).help("Close (esc)")
                    }
                    .padding(6)
                }
                .confirmationDialog("Delete this note?", isPresented: $confirmDelete) {
                    Button("Delete", role: .destructive) { model.deleteNote(id) }
                }
        } else {
            Text("No note open").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct NoteRow: View {
    let note: NoteStore.Note
    let selected: Bool
    @Environment(AppModel.self) private var model
    @ViewState private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(note.title).font(Typo.ui(size: 12.5, weight: .medium)).lineLimit(1)
                Spacer(minLength: 4)
                Text(Self.age(note.modified)).font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary)
            }
            if !note.preview.isEmpty {
                Text(note.preview).font(Typo.ui(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Palette.accentSoft : (hovering ? Palette.subtle : .clear), in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { model.selectNote(note.id) }
        .contextMenu { Button("Delete", role: .destructive) { model.deleteNote(note.id) } }
    }

    static func age(_ d: Date) -> String {
        let s = Date().timeIntervalSince(d)
        if s < 60 { return "now" }
        if s < 3600 { return "\(Int(s / 60))m" }
        if s < 86400 { return "\(Int(s / 3600))h" }
        return "\(Int(s / 86400))d"
    }
}
