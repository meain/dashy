import AppKit
import DashyCore
import SwiftUI

/// The popover under the menu bar icon: find an agent, jump to it, or message it without opening Dashy.
struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @FocusState private var fieldFocused: Bool

    private var cursorId: UUID? {
        let list = model.menuAgents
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
            section("Needs you", agents.filter { AgentStore.group(for: $0.state) == .needsYou }, shortcuts: true)
            section("Working", agents.filter { AgentStore.group(for: $0.state) == .working })
            section("Idle", agents.filter { AgentStore.group(for: $0.state) == .idle })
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

    @ViewBuilder
    private func section(_ title: String, _ agents: [AgentSession], shortcuts: Bool = false) -> some View {
        if !agents.isEmpty {
            Text(title.uppercased()).font(Typo.ui(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 2)
            ForEach(Array(agents.enumerated()), id: \.element.id) { i, a in
                let key = shortcuts && i < 9 ? "\(i + 1)" : nil
                row(a, shortcut: key, subtitle: shortcuts || a.isWorking ? a.activityLine : nil)
            }
            Divider().padding(.vertical, 4)
        }
    }

    private func row(_ a: AgentSession, shortcut: String?, subtitle: String?) -> some View {
        let hl = cursorId == a.id
        let main = Color.primary
        let dim: Color = hl ? Color.white.opacity(0.8) : .secondary
        return HStack(spacing: 6) {
            Button { open(a) } label: {
                HStack(alignment: .top, spacing: 8) {
                    StateDot(state: a.state).padding(.top, 4)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(a.title).font(Typo.ui(size: 13)).lineLimit(1)
                        if let subtitle {
                            Text(subtitle).font(Typo.ui(size: 11.5)).foregroundStyle(dim).lineLimit(1)
                        }
                        if let u = a.lastUserSnippet {
                            Text("You: \(u)").font(Typo.ui(size: 11)).foregroundStyle(dim.opacity(0.85)).lineLimit(hl ? 2 : 1)
                        }
                        // While idle the subtitle already is the agent's last line.
                        if subtitle == nil || a.isWorking, let m = a.lastAgentSnippet {
                            Text(m).font(Typo.ui(size: 11)).foregroundStyle(dim.opacity(0.85)).lineLimit(hl ? 2 : 1)
                        }
                    }
                    Spacer()
                    if let shortcut {
                        Text("⌘\(shortcut)").font(Typo.ui(size: 11)).foregroundStyle(hl ? Color.white.opacity(0.8) : Color.secondary.opacity(0.6))
                    } else if a.isWorking, let u = a.usage {
                        Text("\(Int(u.fraction * 100))%").font(Typo.ui(size: 11)).foregroundStyle(hl ? Color.white.opacity(0.8) : Color.secondary.opacity(0.6))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(OptionalShortcut(key: KeyEquivalent(shortcut?.first ?? " "), modifiers: .command, enabled: shortcut != nil))
            Button { compose(a) } label: {
                Image(systemName: "paperplane").font(Typo.ui(size: 12))
            }
            .buttonStyle(.plain).help("Message this agent (⌘↩)")
            .opacity(hl ? 1 : 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .foregroundStyle(hl ? Color.white : main)
        .background(hl ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 6))
        .onHover { if $0 { model.menuCursor = a.id } }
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

    private func compose(_ a: AgentSession) {
        model.menuComposeTarget = a.id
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
