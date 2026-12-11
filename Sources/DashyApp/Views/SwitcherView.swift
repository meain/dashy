import DashyCore
import SwiftUI

/// ⌘K: find an agent or a note by typing and go to it (or message the agent without leaving where you are). Text that
/// matches neither is a task or a question: the same panel becomes the quick agent, where ↩ lets the helper answer or
/// start an agent card, ⌘↩ always starts one and ⇧↩ adds a line.
struct SwitcherView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.14)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { model.closeSwitcher(restoreFocus: true) }
            VStack(alignment: .leading, spacing: 0) {
                if model.switcherStarting, model.quickStartFromLink, model.quickStartAnswer == nil, !model.quickStartThinking {
                    // A strip across the top of the panel, so it reads before the text does.
                    LinkStrip(message: "Opened from a link · nothing has run yet")
                }
                VStack(alignment: .leading, spacing: 6) {
                    field
                    if model.switcherStarting { start } else if model.switcherTarget == nil { split }
                }
                .padding(8)
            }
            .frame(width: 880)
            .background(Palette.card)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line))
            .shadow(color: .black.opacity(0.22), radius: 22, y: 8)
            .padding(.top, 84)
        }
        .task(id: model.switcherFocusToken &+ model.quickStartFocusToken) {
            focused = true
            for delay in [30, 120] {
                try? await Task.sleep(for: .milliseconds(delay))
                if Task.isCancelled { return }
                focused = true
            }
        }
    }

    // MARK: Field

    @ViewBuilder private var field: some View {
        if let a = model.store.agent(model.switcherTarget) {
            messageBlock(a)
        } else {
            let starting = model.switcherStarting
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: starting ? "sparkles" : "magnifyingglass").foregroundStyle(.tertiary).padding(.top, 3)
                // One field for both halves, so the text and the caret stay put when the list gives way to the start panel.
                TextField("", text: Bindable(model).switcherQuery, axis: .vertical)
                    .lineLimit(1...6)
                    .overlay(alignment: .topLeading) {
                        // Drawn here, not as the field's prompt, so it is always the faded colour.
                        if model.switcherQuery.isEmpty {
                            Text(verbatim: model.quickStartAnswer != nil ? "Ask something else, or ⌘↩ to make it an agent"
                                 : "Find an agent or note, or describe a task…")
                                .font(Typo.ui(size: 14)).foregroundStyle(.tertiary).lineLimit(1)
                                .allowsHitTesting(false)
                        }
                    }
                    .textFieldStyle(.plain).font(Typo.ui(size: 14))
                    .focused($focused)
                    .onChange(of: model.switcherQuery) { model.switcherCursor = nil }
                    .modifier(SwitcherKeys())
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
        }
    }

    /// Two lines, as in the menu bar popover: who it goes to (with the keys), then the message.
    private func messageBlock(_ a: AgentSession) -> some View {
        let text = Binding(get: { model.drafts[a.id] ?? "" },
                           set: { model.drafts[a.id] = $0.isEmpty ? nil : $0 })
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                StateDot(state: a.state)
                Text("To \(a.title)").font(Typo.ui(size: 11.5, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 8)
                Text("\(a.isWorking ? "↩ queue, go" : "↩ send, go") · ⌘↩ stay · ⌥↩ composer · ⎋ back")
                    .font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1)
            }
            .padding(.horizontal, 4)
            TextField(a.messagePlaceholder, text: text)
                .textFieldStyle(.plain).font(Typo.ui(size: 14))
                .focused($focused)
                .modifier(SwitcherKeys())
                .padding(.horizontal, 9).padding(.vertical, 7)
                .background(Palette.subtle.opacity(0.5), in: RoundedRectangle(cornerRadius: 7))
        }
        .padding(.horizontal, 4).padding(.vertical, 2)
        // The search field is replaced by this one, so the focus has to be asked for again once it is on screen.
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    // MARK: Rows

    /// The list on the left and, for the highlighted row, its preview on the right; the key hints under both.
    @ViewBuilder private var split: some View {
        let list = model.switcherRows
        if list.isEmpty {
            rows
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 0) {
                    ScrollView { rows }
                        .frame(width: 290)
                    Rectangle().fill(Palette.line).frame(width: 1)
                    if let pick = model.switcherPickRow {
                        SwitcherPreview(row: pick).id(pick.id)
                    }
                }
                .frame(height: 330)
                .background(Palette.subtle.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
                hintBar
            }
        }
    }

    @ViewBuilder private var hintBar: some View {
        let pick = model.switcherPickRow
        if model.switcherQuery.isEmpty {
            hints(["↩ go", "⌘↩ message", "esc close"])
        } else {
            switch pick {
            case .note?: hints(["↩ open", "tab edit here", "⌘↩ message", "⌥⌘↩ start a task instead", "esc close"])
            case .setting(let id)?:
                hints(["↩ open in Settings", QuickSettings.ids.contains(id) ? "⌘↩ change it here" : "⌘↩ message", "⌥⌘↩ start a task instead", "esc close"])
            default: hints(["↩ go", "⌘↩ message", "⌥⌘↩ start a task instead", "esc close"])
            }
        }
    }

    @ViewBuilder private var rows: some View {
        let list = model.switcherRows
        let pick = model.switcherPickRow
        if list.isEmpty {
            // Only an empty list with nothing typed gets here (the rest is the start panel).
            Text("No agents yet").font(Typo.ui(size: 12)).foregroundStyle(.tertiary)
                .padding(.horizontal, 10).padding(.vertical, 8)
        } else {
            VStack(spacing: 1) {
                ForEach(Array(list.enumerated()), id: \.element.id) { i, item in
                    if showsHeader(list, i) { header(item) }
                    switch item {
                    case .agent(let a):
                        row(a, highlighted: item.id == pick?.id, previous: model.switcherQuery.isEmpty && a.id == model.previousAgent?.id)
                    case .note(let id, let title, _):
                        noteRow(id: id, title: title, highlighted: item.id == pick?.id)
                    case .setting(let id):
                        settingRow(id, highlighted: item.id == pick?.id)
                    }
                }
            }
            .padding(5)
        }
    }

    /// Headers only when both kinds are in the list, so a plain agent list looks as it always did.
    private static func kind(_ r: AppModel.SwitcherRow) -> Int {
        switch r { case .agent: 0; case .note: 1; case .setting: 2 }
    }

    private func showsHeader(_ list: [AppModel.SwitcherRow], _ i: Int) -> Bool {
        guard Set(list.map(Self.kind)).count > 1 else { return false }
        return i == 0 || Self.kind(list[i - 1]) != Self.kind(list[i])
    }

    private func header(_ item: AppModel.SwitcherRow) -> some View {
        Text({ switch item { case .agent: "AGENTS"; case .note: "NOTES"; case .setting: "SETTINGS" } }())
            .font(Typo.ui(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
            .padding(.horizontal, 10).padding(.top, 5).padding(.bottom, 1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func noteRow(id: String, title: String, highlighted: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "note.text").foregroundStyle(.tertiary).frame(width: 8)
            Text(title).font(Typo.ui(size: 13, weight: .medium)).lineLimit(1)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(highlighted ? Color.accentColor.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .onTapGesture { model.switcherCursor = "note:\(id)"; model.commitSwitcher(.go) }
        .onHover { if $0 { model.switcherCursor = "note:\(id)" } }
    }

    private func settingRow(_ id: String, highlighted: Bool) -> some View {
        let meta = SettingsCatalog.meta(id)
        return HStack(spacing: 8) {
            Image(systemName: "gearshape").foregroundStyle(.tertiary).frame(width: 8)
            Text(meta.title).font(Typo.ui(size: 13, weight: .medium)).lineLimit(1)
            Text(meta.page.title).font(Typo.ui(size: 11.5)).foregroundStyle(.tertiary).lineLimit(1)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(highlighted ? Color.accentColor.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .onTapGesture { model.switcherCursor = "setting:\(id)"; model.commitSwitcher(.go) }
        .onHover { if $0 { model.switcherCursor = "setting:\(id)" } }
    }

    private func row(_ a: AgentSession, highlighted: Bool, previous: Bool) -> some View {
        HStack(spacing: 8) {
            StateDot(state: a.state)
            Text(a.title).font(Typo.ui(size: 13, weight: .medium)).lineLimit(1)
            Text(URL(fileURLWithPath: a.record.projectPath).lastPathComponent)
                .font(Typo.ui(size: 11.5)).foregroundStyle(.tertiary).lineLimit(1)
            Spacer(minLength: 8)
            if previous {
                Text("previous").font(Typo.ui(size: 11, weight: .semibold)).foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(highlighted ? Color.accentColor.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .onTapGesture { model.switcherCursor = "agent:\(a.id)"; model.commitSwitcher(.go) }
        .onHover { if $0 { model.switcherCursor = "agent:\(a.id)" } }
    }

    // MARK: Start (the quick agent)

    @ViewBuilder private var start: some View {
        if let a = model.quickStartAnswer { answer(a) }
        if model.quickStartThinking {
            live
        } else if let e = model.quickStartError {
            Text(e).font(Typo.ui(size: 11.5)).foregroundStyle(Palette.need).lineLimit(3)
                .padding(.horizontal, 10).padding(.bottom, 2)
        } else {
            Text(model.quickStartAnswer == nil ? "↩ answer or start · ⌘↩ start an agent · ⇧↩ new line · esc close"
                 : "↩ ask · ⌘↩ make it an agent\(model.quickStartHistory.count > 1 ? " · ⌘↑↓ earlier answers" : "") · esc close")
                .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                .padding(.horizontal, 10).padding(.bottom, 2)
        }
    }

    private func answer(_ a: AppModel.QuickAnswer) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            let n = model.quickStartHistory.count, i = (model.quickStartHistory.firstIndex(of: a) ?? n - 1) + 1
            Text(n > 1 ? "\(a.question)  ·  \(i) of \(n)" : a.question)
                .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
            ScrollView {
                Text(Self.markdown(a.text)).font(Typo.ui(size: 13)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 260)
            .fixedSize(horizontal: false, vertical: true)
            if !a.sources.isEmpty {
                Text(a.sources.joined(separator: " · ")).font(Typo.ui(size: 11)).foregroundStyle(.tertiary).lineLimit(2)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .overlay(alignment: .top) { Divider() }
    }

    /// The small streaming window: what the helper is doing, and the answer as it is written. It collapses into the
    /// finished answer (or away, for an agent) when the helper is done.
    private var live: some View {
        let p = model.quickStartLive
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(p?.activity ?? "Starting…").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 4)
                Text("esc stop").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
            }
            if let text = p?.answer, !text.isEmpty {
                ScrollView {
                    Text(Self.markdown(text)).font(Typo.ui(size: 13))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
                .fixedSize(horizontal: false, vertical: true)
                .defaultScrollAnchor(.bottom)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Palette.subtle.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 2).padding(.bottom, 2)
        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
    }

    /// Inline markdown with line breaks kept; falls back to the plain text.
    static func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    private func pill(_ title: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Typo.ui(size: 10.5, weight: .semibold))
                .foregroundStyle(filled ? Color.white : Color.primary)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(filled ? Color.accentColor : Palette.card, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(filled ? Color.clear : Palette.line))
        }
        .buttonStyle(.plain)
    }

    private func hints(_ items: [String]) -> some View {
        HStack(spacing: 14) {
            ForEach(items, id: \.self) { Text($0).font(Typo.ui(size: 11)).foregroundStyle(.tertiary) }
        }
        .padding(.horizontal, 10).padding(.bottom, 2)
    }
}

/// The keys both phases of the field share.
private struct SwitcherKeys: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .onKeyPress(keys: [.downArrow], phases: [.down, .repeat]) { press in
                if model.switcherStarting, press.modifiers.contains(.command) { model.stepQuickStartAnswer(1); return .handled }
                model.moveSwitcherCursor(1); return .handled
            }
            .onKeyPress(keys: [.upArrow], phases: [.down, .repeat]) { press in
                if model.switcherStarting, press.modifiers.contains(.command) { model.stepQuickStartAnswer(-1); return .handled }
                model.moveSwitcherCursor(-1); return .handled
            }
            // ⌃N and ⌃P are cursor moves in a text field, so they have to be taken here.
            .onKeyPress(characters: CharacterSet(charactersIn: "np"), phases: .down) { press in
                guard press.modifiers == .control else { return .ignored }
                model.moveSwitcherCursor(press.characters == "n" ? 1 : -1)
                return .handled
            }
            .onKeyPress(.escape) { model.switcherBack(); return .handled }
            // Tab goes into the preview's note editor (Esc there comes back to this field).
            .onKeyPress(.tab) {
                guard !model.switcherStarting, model.switcherTarget == nil, case .note? = model.switcherPickRow else { return .ignored }
                model.focusSwitcherPane()
                return .handled
            }
            .onKeyPress(.return, phases: .down) { press in
                let cmd = press.modifiers.contains(.command)
                if model.switcherStarting {
                    // The quick agent: ↩ lets the helper decide, ⌘↩ always makes a card, ⇧↩ a line, ⌘⇧↩ always answers.
                    if press.modifiers.contains(.shift) {
                        if cmd { model.commitQuickStart(forceAnswer: true) } else { model.switcherQuery += "\n" }
                    } else { model.commitQuickStart(forceAgent: cmd) }
                    return .handled
                }
                // ⌥⌘↩ starts a task with the text even though something matches it.
                if cmd, press.modifiers.contains(.option), model.switcherTarget == nil {
                    model.switcherForceStart = true
                    model.commitQuickStart(forceAgent: true)
                    return .handled
                }
                // As in the menu bar popover: ⌘↩ on a row turns the field into a message for it.
                if cmd {
                    if case .setting? = model.switcherPickRow, model.switcherTarget == nil { model.stepSwitcherSetting() }
                    else if model.switcherTarget == nil { model.lockSwitcherTarget() } else { model.commitSwitcher(.stay) }
                }
                else if press.modifiers.contains(.option) { model.commitSwitcher(.composer) }
                else { model.commitSwitcher(.go) }
                return .handled
            }
    }
}
