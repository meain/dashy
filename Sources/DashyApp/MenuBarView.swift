import AppKit
import DashyCore
import SwiftUI

/// The popover under the menu bar icon: find an agent, jump to it, or message it without opening Dashy.
struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @FocusState private var fieldFocused: Bool

    private var cursorId: UUID? { cursorId(in: model.menuAgents) }

    /// Taken from the list `body` already ranked: each row asking `cursorId` re-ranked every agent.
    private func cursorId(in list: [AgentSession]) -> UUID? {
        if let c = model.menuCursor, list.contains(where: { $0.id == c }) { return c }
        return list.first?.id
    }

    /// The global shortcut, shown next to Settings where it can be changed.
    private var hotKeyLabel: String {
        let s = model.store.settings
        return HotKeyFormatter.string(keyCode: s.hotKeyCode ?? HotKeyManager.defaultKeyCode,
                                      modifiers: s.hotKeyModifiers ?? HotKeyManager.defaultModifiers)
    }

    var body: some View {
        let agents = model.menuAgents
        let cursor = cursorId(in: agents)
        VStack(alignment: .leading, spacing: 2) {
            if let target = model.store.agent(model.menuComposeTarget) {
                composeField(target)
            } else {
                searchField
            }
            Spacer().frame(height: 4)
            if agents.isEmpty {
                Text(model.store.agents.isEmpty ? "No agents" : "No match").font(Typo.ui(size: 13))
                    .foregroundStyle(.secondary).padding(8)
            }
            // Cards are tall, so the list scrolls past a height that fits under the menu bar.
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        let needs = agents.filter { model.menuSection($0) == .needsYou }
                        ForEach(agents) { a in
                            if model.menuSection(a) == .quiet {
                                quietRow(a, hl: cursor == a.id)
                            } else {
                                let i = needs.firstIndex { $0.id == a.id }
                                card(a, shortcut: i.flatMap { $0 < 9 ? "\($0 + 1)" : nil }, hl: cursor == a.id)
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .frame(maxHeight: 500)
                .onChange(of: model.menuCursor) { _, id in
                    if let id { withAnimation(.none) { proxy.scrollTo(id) } }
                }
            }
            // The list stops at `menuLimit`: say so, and how to reach the rest. Under the scroll, so it's always seen.
            let hidden = model.menuHiddenCount
            if hidden > 0 {
                Text("+\(hidden) more — \(model.menuQuery.isEmpty ? "type to find" : "type more to narrow")")
                    .font(Typo.ui(size: 11.5)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 12).padding(.top, 4)
            }
            if !agents.isEmpty { Divider().padding(.vertical, 4) }
            menuButton("New agent…", shortcut: "⌘N") { model.closeMenu?(false); activate(); model.showNewAgent = true }
            menuButton("Open Dashy", shortcut: "") { model.closeMenu?(false); activate() }
            menuButton("Settings…", shortcut: hotKeyLabel) {
                model.closeMenu?(false)
                model.bringToFront()
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
            Divider().padding(.vertical, 4)
            menuButton("Quit Dashy", shortcut: "⌘Q") { NSApp.terminate(nil) }
        }
        .padding(6)
        .frame(width: 360)
        .task(id: model.menuFocusToken) { fieldFocused = true }
        .onChange(of: model.menuComposeTarget) { DispatchQueue.main.async { fieldFocused = true } }
    }

    // MARK: Fields

    private var searchField: some View {
        fieldChrome {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find an agent…", text: Bindable(model).menuQuery)
                .textFieldStyle(.plain).font(Typo.ui(size: 13))
                .focused($fieldFocused)
                .onKeyPress(.downArrow) { model.moveMenuCursor(1); return .handled }
                .onKeyPress(.upArrow) { model.moveMenuCursor(-1); return .handled }
                .onKeyPress(.return, phases: .down) { press in
                    guard let a = model.store.agent(cursorId) else { return .handled }
                    if press.modifiers.contains(.command) { compose(a) } else { open(a) }
                    return .handled
                }
                .onKeyPress(.escape) {
                    if model.menuQuery.isEmpty { model.closeMenu?(true) } else { model.menuQuery = "" }
                    return .handled
                }
                .onChange(of: model.menuQuery) { model.menuCursor = nil }
        }
    }

    private func composeField(_ a: AgentSession) -> some View {
        let text = Binding(get: { model.drafts[a.id] ?? "" },
                           set: { model.drafts[a.id] = $0.isEmpty ? nil : $0 })
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                StateDot(state: a.state)
                Text("To \(a.title)").font(Typo.ui(size: 11.5, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text("↩ send · ⌘↩ interrupt · ⎋ back").font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 4)
            fieldChrome {
                TextField(a.messagePlaceholder, text: text)
                    .textFieldStyle(.plain).font(Typo.ui(size: 13))
                    .focused($fieldFocused)
                    .onSubmit { model.sendFromMenu(a, interrupt: false) }
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.command) else { return .ignored }
                        model.sendFromMenu(a, interrupt: true)
                        return .handled
                    }
                    .onKeyPress(.escape) { model.menuComposeTarget = nil; return .handled }
            }
        }
    }

    private func fieldChrome<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 6, content: content)
            .padding(.horizontal, 9).padding(.vertical, 7)
            .background(Palette.subtle.opacity(0.5), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor.opacity(fieldFocused ? 0.5 : 0)))
    }

    // MARK: Rows

    /// Idle agents untouched for a while collapse to one line so they don't take a card's height.
    private func quietRow(_ a: AgentSession, hl: Bool) -> some View {
        Button { open(a) } label: {
            HStack(spacing: 8) {
                StateDot(state: a.state)
                Text(a.title).font(Typo.ui(size: 12.5)).lineLimit(1)
                Spacer(minLength: 6)
                if hl {
                    pill(messageLabel(a), filled: false) { compose(a) }
                } else {
                    Text(Format.ago(a.record.lastActivityAt)).font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                }
            }
            .foregroundStyle(hl ? Color.white : Color.secondary)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(hl ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                if isPlanned(a) && !hl {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 2)
        .id(a.id)
        .onHover { if $0 { model.menuCursor = a.id } }
    }

    /// One agent as a card: title and state, the agent's last line, your last prompt, and (when
    /// something is pending or running) what it's doing. The highlighted card shows Message/Open.
    private func card(_ a: AgentSession, shortcut: String?, hl: Bool) -> some View {
        let needs = AgentStore.group(for: a.state) == .needsYou
        let tint = Palette.need
        let loading = a.isReplaying
        let status: String? = loading ? "Loading session…" : (needs || a.isWorking ? a.activityLine : nil)
        let agentLine = loading ? nil : a.lastAgentSnippet
        let lines = hl ? 2 : 1
        return Button { open(a) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    StateDot(state: a.state)
                    Text(a.title).font(Typo.ui(size: 13, weight: .semibold)).lineLimit(1)
                    if a.record.scheduleId != nil { ScheduleBadge(scheduleId: a.record.scheduleId) }
                    Spacer(minLength: 6)
                    if !hl {
                        if let shortcut {
                            Text("⌘\(shortcut)").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                        } else if a.isWorking, let u = a.usage {
                            Text("\(Int(u.fraction * 100))%").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                        }
                    }
                }
                if let agentLine, status != agentLine {
                    Text(agentLine).font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                        .lineLimit(lines).padding(.leading, 15)
                }
                if !loading, let u = a.lastUserSnippet {
                    Text("You: \(u)").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                        .lineLimit(lines).padding(.leading, 15)
                }
                if let status {
                    Text(status).font(Typo.ui(size: 11, weight: .semibold))
                        .foregroundStyle(needs ? tint : Color.secondary).lineLimit(1).padding(.leading, 15)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(needs ? tint.opacity(0.1) : Palette.card, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9)
                .strokeBorder(hl ? Color.accentColor : (needs ? tint.opacity(0.4) : Palette.line.opacity(isPlanned(a) ? 1 : 0.5)),
                              style: StrokeStyle(lineWidth: hl ? 1.5 : 1, dash: isPlanned(a) ? [3, 3] : [])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(OptionalShortcut(key: KeyEquivalent(shortcut?.first ?? " "), modifiers: .command, enabled: shortcut != nil))
        .overlay(alignment: .bottomTrailing) {
            // Bottom, not top: the title is the context you need most.
            if hl {
                HStack(spacing: 6) {
                    pill(messageLabel(a), filled: false) { compose(a) }
                    pill("Open ↩", filled: true) { open(a) }
                }
                .padding(.bottom, 6).padding(.trailing, 8)
            }
        }
        .padding(.horizontal, 2).padding(.vertical, 2)
        .id(a.id)
        .onHover { if $0 { model.menuCursor = a.id } }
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

    private func menuButton(_ title: String, shortcut: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).font(Typo.ui(size: 13))
                Spacer()
                Text(shortcut).font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowStyle())
    }

    // MARK: Actions

    /// An agent planned for later that hasn't started: it gets a dotted border and Start in place of Message.
    private func isPlanned(_ a: AgentSession) -> Bool { a.record.plannedPrompt != nil && a.status != .ready }

    private func messageLabel(_ a: AgentSession) -> String { isPlanned(a) ? "Start ⌘↩" : "Message ⌘↩" }

    private func compose(_ a: AgentSession) {
        if isPlanned(a) { model.store.startPlanned(a) } else { model.menuComposeTarget = a.id }
    }

    private func open(_ a: AgentSession) {
        model.closeMenu?(false)
        activate()
        model.focus(a)
    }

    private func activate() {
        model.bringToFront()
        // The main window is the one titled "Dashy"; a pop-out terminal doesn't count.
        if let main = NSApp.windows.first(where: { $0.title == "Dashy" && $0.canBecomeMain }) {
            main.makeKeyAndOrderFront(nil)
        } else {
            model.openMainWindow?()
        }
    }
}

struct MenuRowStyle: ButtonStyle {
    @ViewState private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(hover ? Color.white : .primary)
            .background(hover ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 6))
            .onHover { hover = $0 }
    }
}

/// Hands the main window's `openWindow` action to the model so the popover can reopen a closed window.
struct OpenWindowBridge: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Color.clear.frame(width: 0, height: 0).onAppear { model.openMainWindow = { openWindow(id: "main") } }
    }
}
