import AppKit
import DashyCore
import SwiftUI

struct ComposerView: View {
    let agent: AgentSession
    /// Overview's pane: the same 14pt inset as its header and thread.
    var compact = false
    @Environment(AppModel.self) private var model
    @ViewState private var text = ""
    @ViewState private var height: CGFloat = 22
    @ViewState private var isDropTargeted = false

    @ViewState private var commandIndex = 0

    /// Dashy's own command, offered next to the agent's.
    static let btwCommand = AvailableCommand(name: "btw", description: "Ask a side question without interrupting the agent")

    @ViewState private var caret = 0
    /// ↑/↓ stepping through the messages sent to this agent (see `MessageRecall`).
    @ViewState private var recall = MessageRecall()

    /// ↑ or ↓ for recall; false leaves the key to the text view (caret movement) or the menu.
    private func recallKey(_ key: SlashMenu.Key) -> Bool {
        let k: MessageRecall.Key
        switch key {
        case .up: k = .up
        case .down: k = .down
        default: return false
        }
        // Read only on a key press, never in `body`, so the composer doesn't observe the transcript.
        guard let next = recall.step(k, text: text, history: MessageRecall.history(agent.entries)) else { return false }
        if next != text {
            caret = (next as NSString).length
            text = next
        }
        return true
    }

    private var commandMatches: [AvailableCommand] {
        // /btw only means something at the very start of the text.
        let atStart = SlashMenu.token(in: text, caret: caret)?.range.location == 0
        return SlashMenu.matches(text, caret: caret, in: agent.availableCommands + (atStart ? [Self.btwCommand] : []))
    }

    private func pickCommand(_ c: AvailableCommand) {
        let r = SlashMenu.apply(c, to: text, caret: caret)
        caret = r.caret
        text = r.text
    }

    /// The question after `/btw `, or nil when the text isn't a /btw command.
    static func btwQuestion(_ text: String) -> String? {
        guard text == "/btw" || text.hasPrefix("/btw ") || text.hasPrefix("/btw\n") else { return nil }
        return String(text.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !commandMatches.isEmpty {
                SlashMenu(commands: commandMatches, selected: commandIndex) { pickCommand($0) }
                    .padding(.bottom, 6)
            }
            if model.linkDrafts.contains(agent.id), !text.isEmpty {
                HStack(spacing: 8) {
                    Text("From a link. Review the text, then press ↩ to send.").font(Typo.ui(size: 11.5, weight: .medium))
                    Spacer()
                    Button("Clear") { text = "" }.buttonStyle(.dashyBorderless).font(Typo.ui(size: 11.5))
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Palette.needBackground, in: RoundedRectangle(cornerRadius: 8))
                .padding(.bottom, 6)
            }
            if agent.record.afterFree != nil {
                QueuedBanner(agent: agent).padding(.bottom, 6)
            }
            VStack(alignment: .leading, spacing: 2) {
                if !attached.isEmpty {
                    AttachmentStrip(attachments: attached) { a in
                        model.attachments[agent.id]?.removeAll { $0.id == a.id }
                    }
                }
                ComposerTextView(text: $text, height: $height, placeholder: placeholder,
                                 focusToken: model.composerFocusToken, caret: $caret,
                                 onPaste: { pb in
                                     let found = pb.attachments()
                                     guard !found.isEmpty else { return false }
                                     model.attachments[agent.id, default: []] += found
                                     return true
                                 },
                                 onDragTarget: { isDropTargeted = $0 },
                                 onSubmit: submit,
                                 onMenuKey: { key in
                                     // ↑/↓ recall earlier messages while the composer is empty or still shows an
                                     // unmodified recalled one (a recalled "/command" mustn't hand them to the menu).
                                     if text.isEmpty || text == recall.shown, recallKey(key) { return true }
                                     return SlashMenu.handle(key, matches: commandMatches, index: $commandIndex) { pickCommand($0) }
                                 },
                                 onEscape: {
                                     if model.store.cancelShell(in: agent) { return true }
                                     guard agent.isWorking else { return false }
                                     agent.stopTurn()
                                     return true
                                 },
                                 onOptionReturn: { submitWhenFree() })
                    .frame(height: min(160 * FontSettings.shared.scale, max(22 * FontSettings.shared.scale, height)))
                HStack(spacing: 8) {
                    IconButton("paperclip", help: "Attach images or files (or paste / drop them)") { pickFiles() }
                    if shellMode {
                        Text("SHELL").font(Typo.ui(size: 10, weight: .bold)).foregroundStyle(Palette.need)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Palette.needBackground, in: RoundedRectangle(cornerRadius: 4))
                        Text("↩ run and send to agent · ⌘↩ run, context only")
                            .font(Typo.ui(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                    } else if hasContent {
                        Text(hintText).font(Typo.ui(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                    }
                    Spacer()
                    sendButton
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isDropTargeted ? Color.accentColor : shellMode ? Palette.need : Color(nsColor: .separatorColor),
                              lineWidth: isDropTargeted ? 2 : 1))
        }
        .padding(.horizontal, compact ? 14 : 20)
        .padding(.bottom, 14)
        .padding(.top, 4)
        .onAppear { text = model.drafts[agent.id] ?? "" }
        .onChange(of: text) { _, t in
            model.drafts[agent.id] = t.isEmpty ? nil : t
            if t.isEmpty { model.linkDrafts.remove(agent.id) }
            commandIndex = 0
        }
        // Text put in the draft from outside (a `dashy://send` link) shows up in an already open composer.
        .onChange(of: model.drafts[agent.id] ?? "") { _, d in if d != text { text = d } }
    }

    private var placeholder: String {
        if agent.pending.contains(where: { if case .question = $0.kind { return true }; return false }) {
            return "Or just reply in your own words — the questions are skipped and your message goes to the agent…"
        }
        if agent.status != .ready && agent.status != .connecting { return "Message the agent… (resumes the session)" }
        return agent.isWorking ? "Steer this agent…" : "Message the agent…"
    }

    private var attached: [Attachment] { model.attachments[agent.id] ?? [] }

    /// Something to send: text or attachments.
    private var hasContent: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attached.isEmpty
    }

    private var held: HeldModifiers { HeldModifiers.shared }

    /// Shown only while there is something to send. Holding ⌥ or ⌘ narrows it to what that key does.
    private var hintText: String {
        if held.option { return "⌥↩ queue until repo is free" }
        if held.command && agent.isWorking { return "⌘↩ interrupt and send" }
        return agent.isWorking ? "⌘↩ interrupt · ⌥↩ queue · esc cancel turn" : "⇧↩ newline · ⌥↩ queue"
    }

    /// One button, one icon per state: plane sends, clock (⌥ held) queues, bolt (⌘ held, working) interrupts,
    /// and stop cancels the turn when there is nothing to send. esc cancels in every state.
    @ViewBuilder private var sendButton: some View {
        if !hasContent {
            if agent.liveShell != nil {
                IconButton("stop.fill", help: "Cancel command (esc)", size: .regular, role: .tint(.primary)) { model.store.cancelShell(in: agent) }
            } else if agent.isWorking {
                IconButton("stop.fill", help: "Cancel turn (esc)", size: .regular, role: .tint(.primary)) { agent.stopTurn() }
            } else {
                Icon("paperplane", size: .regular, role: .tint(Color.secondary.opacity(0.6))).help("Nothing to send yet")
            }
        } else if shellMode {
            IconButton("paperplane", help: "Run (↩)", size: .regular, role: .active) { submit(false) }
        } else if held.option {
            IconButton("clock", help: "Queue until the repo is free (⌥↩)", size: .regular, role: .active) { submitWhenFree() }
        } else if held.command && agent.isWorking {
            IconButton("bolt", help: "Interrupt and send (⌘↩)", size: .regular, role: .tint(Palette.need)) { submit(true) }
        } else {
            IconButton("paperplane", help: "Send (↩)", size: .regular, role: .active) { submit(false) }
        }
    }

    /// The draft starts with "!": ↩ runs it as a shell command.
    private var shellMode: Bool { text.hasPrefix("!") }

    private func add(_ new: [Attachment]) {
        guard !new.isEmpty else { return }
        model.attachments[agent.id, default: []] += new
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Attach images or files"
        guard panel.runModal() == .OK else { return }
        add(panel.urls.compactMap(Attachment.from(url:)))
    }

    private func submit(_ interrupt: Bool) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty || !attached.isEmpty else { return }
        // A leading "!" is a shell command: ↩ runs it and sends the output, ⌘↩ only adds it to the context.
        if t.hasPrefix("!") {
            guard let command = BangShell.command(in: t), agent.runningShell == nil else { return }
            model.store.runShell(command, in: agent, send: !interrupt)
            text = ""
            recall.reset()
            return
        }
        if let q = Self.btwQuestion(t) {
            model.askSideQuestion(agent, q)
            text = ""
            return
        }
        let msg = Attachment.compose(t, attached)
        // Starts (resumes) the agent first when it isn't running.
        model.store.send(blocks: msg.blocks, display: msg.display, to: agent, interrupt: interrupt)
        text = ""
        recall.reset()
        model.attachments[agent.id] = nil
    }

    /// ⌥↩: hold the message until no other agent in this repo is busy (ProjectQueue.swift).
    private func submitWhenFree() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty || !attached.isEmpty, Self.btwQuestion(t) == nil else { return }
        let msg = Attachment.compose(t, attached)
        model.store.sendWhenFree(blocks: msg.blocks, display: msg.display, to: agent)
        text = ""
        recall.reset()
        model.attachments[agent.id] = nil
    }
}

extension Attachment {
    /// The reverse of `compose`: a sent message's text and attachments, for putting a queued message back in
    /// the composer (Edit). "Attached file: path" paragraphs at the end become file attachments again.
    static func decompose(_ blocks: [ContentBlock]) -> (text: String, attachments: [Attachment]) {
        var texts: [String] = []
        var files: [Attachment] = []
        var images: [Attachment] = []
        for b in blocks {
            switch b {
            case .text(let t):
                var paras = t.components(separatedBy: "\n\n")
                var found: [Attachment] = []
                while let last = paras.last, last.hasPrefix("Attached file: "), !last.contains("\n") {
                    let path = String(last.dropFirst("Attached file: ".count))
                    found.insert(Attachment(name: (path as NSString).lastPathComponent, payload: .file(path: path), thumbnail: nil), at: 0)
                    paras.removeLast()
                }
                files += found
                let rest = paras.joined(separator: "\n\n")
                if !rest.isEmpty { texts.append(rest) }
            case .image(let data, let mime):
                let thumb = Data(base64Encoded: data).flatMap(NSImage.init(data:))
                images.append(Attachment(name: "Image", payload: .image(base64: data, mimeType: mime), thumbnail: thumb))
            default:
                break
            }
        }
        return (texts.joined(separator: "\n\n"), files + images)
    }
}

/// The "/" popup: slash commands and skills matching what's typed.
struct SlashMenu: View {
    let commands: [AvailableCommand]
    let selected: Int
    let pick: (AvailableCommand) -> Void

    enum Key { case up, down, tab, enter }

    static func token(in text: String, caret: Int) -> (range: NSRange, query: String)? {
        SlashCompletion.token(in: text, caret: caret)
    }

    static func apply(_ command: AvailableCommand, to text: String, caret: Int) -> (text: String, caret: Int) {
        SlashCompletion.apply(command, to: text, caret: caret)
    }

    static func matches(_ text: String, caret: Int, in all: [AvailableCommand]) -> [AvailableCommand] {
        SlashCompletion.matches(text, caret: caret, in: all)
    }

    /// Returns true when the key was used by the menu (so the text view should ignore it).
    @MainActor
    static func handle(_ key: Key, matches: [AvailableCommand], index: Binding<Int>, pick: (AvailableCommand) -> Void) -> Bool {
        guard !matches.isEmpty else { return false }
        let i = min(index.wrappedValue, matches.count - 1)
        switch key {
        case .up: index.wrappedValue = max(0, i - 1)
        case .down: index.wrappedValue = min(matches.count - 1, i + 1)
        case .tab, .enter: pick(matches[i])
        }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(commands.enumerated()), id: \.element.name) { i, c in
                Button { pick(c) } label: {
                    HStack {
                        Text("/\(c.name)").font(Typo.ui(size: 12, design: .monospaced))
                        Text(c.description).font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(i == min(selected, commands.count - 1) ? Color.accentColor.opacity(0.12) : .clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
        .card()
    }
}

/// NSTextView wrapper: ↩ submits, ⇧↩ inserts a newline, ⌘↩ submits as interrupt, ⌥↩ (when set) queues, esc cancels.
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var placeholder: String
    var focusToken: Int
    /// The caret as a UTF-16 offset, kept in step with the text view. Setting it from outside (with new text) moves the caret.
    var caret: Binding<Int>?
    /// Called on ⌘V and on a drop; return true when the pasteboard held attachments and was consumed.
    var onPaste: (NSPasteboard) -> Bool = { _ in false }
    /// Files or images are being dragged over the text.
    var onDragTarget: (Bool) -> Void = { _ in }
    var onSubmit: (Bool) -> Void
    /// Up, down, tab and plain ↩ go here first while a command menu is open; true means it was used.
    var onMenuKey: (SlashMenu.Key) -> Bool = { _ in false }
    /// Returns true when it handled the key (a turn was cancelled).
    var onEscape: () -> Bool
    var onFocusChange: (Bool) -> Void = { _ in }
    /// Take focus as soon as the view is in a window (for a composer that appears when a step changes).
    var autofocus = false
    var fontSize: CGFloat = 13
    /// Plain ↩ inserts a newline and only ⌘↩ submits (for multi-line prompts that start something).
    var returnInsertsNewline = false
    /// ⌘⇧↩. Nil leaves it as a newline like any ⇧↩.
    var onCommandShiftReturn: (() -> Void)?
    /// ⌥↩ (send when the project is free). Nil leaves it as a newline.
    var onOptionReturn: (() -> Void)?

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let tv = SubmitTextView()
        tv.isRichText = false
        tv.allowsUndo = true
        tv.font = FontSettings.shared.nsUI(size: fontSize)
        tv.drawsBackground = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isContinuousSpellCheckingEnabled = true
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.textContainer?.widthTracksTextView = true
        tv.autoresizingMask = [.width]
        tv.delegate = context.coordinator
        tv.coordinator = context.coordinator
        tv.autofocus = autofocus
        tv.onFocusChange = { f in context.coordinator.parent.onFocusChange(f) }
        scroll.documentView = tv
        context.coordinator.textView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? SubmitTextView else { return }
        let font = FontSettings.shared.nsUI(size: fontSize)
        if tv.font != font { tv.font = font; context.coordinator.recalc() }
        if tv.string != text {
            tv.string = text
            // A caret set from outside (a menu pick) differs from the last one we reported.
            if let c = caret?.wrappedValue, c != context.coordinator.reportedCaret {
                tv.setSelectedRange(NSRange(location: min(c, (text as NSString).length), length: 0))
            }
            context.coordinator.recalc()
        }
        tv.placeholder = placeholder
        tv.needsDisplay = true
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        weak var textView: SubmitTextView?
        var lastFocusToken: Int
        var reportedCaret = 0

        init(_ p: ComposerTextView) {
            parent = p
            lastFocusToken = p.focusToken
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            reportCaret(tv, now: true)
            parent.text = tv.string
            recalc()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = textView else { return }
            reportCaret(tv)
        }

        /// `now` is for typing, so the caret and text change together. Selection changes can arrive during a view
        /// update, where state must not be written, so those go on the next turn.
        private func reportCaret(_ tv: NSTextView, now: Bool = false) {
            guard let binding = parent.caret else { return }
            let loc = tv.selectedRange().location
            reportedCaret = loc
            guard binding.wrappedValue != loc else { return }
            if now { binding.wrappedValue = loc } else { Task { @MainActor in binding.wrappedValue = loc } }
        }

        func recalc() {
            guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let h = lm.usedRect(for: tc).height
            Task { @MainActor in self.parent.height = max(18, h) }
        }
    }
}

final class SubmitTextView: NSTextView {
    weak var coordinator: ComposerTextView.Coordinator?
    var placeholder = ""

    var onFocusChange: ((Bool) -> Void)?
    var autofocus = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard autofocus, window != nil else { return }
        // SwiftUI may still be handing focus around as the previous step goes away, so check again shortly after.
        for delay in [0.0, 0.12] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, let w = self.window, w.firstResponder !== self else { return }
                w.makeFirstResponder(self)
            }
        }
    }

    override func paste(_ sender: Any?) {
        if coordinator?.parent.onPaste(.general) == true { return }
        super.paste(sender)
    }

    // NSTextView takes drops itself (a file becomes its path as text, an image is refused), so files and
    // images have to be claimed here, before the SwiftUI drop destination around us ever sees them.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.hasAttachments {
            coordinator?.parent.onDragTarget(true)
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.hasAttachments ? .copy : super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        coordinator?.parent.onDragTarget(false)
        super.draggingExited(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        coordinator?.parent.onDragTarget(false)
        if coordinator?.parent.onPaste(sender.draggingPasteboard) == true { return true }
        return super.performDragOperation(sender)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocusChange?(false) }
        return ok
    }

    override func keyDown(with event: NSEvent) {
        // Let an input method finish composing before we interpret return/esc.
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Arrow keys always carry .function (and .numericPad), so those flags don't count as modifiers here.
        if mods.subtracting([.function, .numericPad, .capsLock]).isEmpty {
            let menuKey: SlashMenu.Key? = switch event.keyCode {
            case 126: .up
            case 125: .down
            case 48: .tab
            case 36, 76: .enter
            default: nil
            }
            if let menuKey, coordinator?.parent.onMenuKey(menuKey) == true { return }
        }
        if isReturn {
            if mods.contains(.command), mods.contains(.shift), let plan = coordinator?.parent.onCommandShiftReturn {
                plan()
            } else if mods.contains(.option), !mods.contains(.command), !mods.contains(.shift), let free = coordinator?.parent.onOptionReturn {
                free()
            } else if mods.contains(.shift) || mods.contains(.option) || (coordinator?.parent.returnInsertsNewline == true && !mods.contains(.command)) {
                insertNewline(nil)
            } else {
                coordinator?.parent.onSubmit(mods.contains(.command))
            }
            return
        }
        if event.keyCode == 53, coordinator?.parent.onEscape() == true { return }
        super.keyDown(with: event)
    }

    /// ⌘↩ arrives as a key equivalent, not keyDown.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if window?.firstResponder === self, (event.keyCode == 36 || event.keyCode == 76), mods == .command, !hasMarkedText() {
            coordinator?.parent.onSubmit(true)
            return true
        }
        if window?.firstResponder === self, (event.keyCode == 36 || event.keyCode == 76), mods == [.command, .shift], !hasMarkedText(),
           let plan = coordinator?.parent.onCommandShiftReturn {
            plan()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.placeholderTextColor, .font: font ?? .systemFont(ofSize: 13)]
        (placeholder as NSString).draw(at: NSPoint(x: textContainerInset.width, y: textContainerInset.height), withAttributes: attrs)
    }
}


/// Whether ⌥ or ⌘ is down right now, so the composer's button can show what the held key would do.
@MainActor @Observable final class HeldModifiers {
    static let shared = HeldModifiers()
    var option = false
    var command = false
    private var monitor: Any?

    private init() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            let flags = e.modifierFlags
            self?.option = flags.contains(.option)
            self?.command = flags.contains(.command)
            return e
        }
    }
}
