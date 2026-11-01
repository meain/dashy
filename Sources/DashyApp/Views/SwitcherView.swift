import DashyCore
import SwiftUI

/// ⌘K: find an agent by name and either go to it or send it a line without leaving where you are.
/// Type to narrow, ⌘↩ on the highlighted row turns the field into a message for it (as in the menu bar popover).
struct SwitcherView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.14)
                .contentShape(Rectangle())
                .onTapGesture { model.closeSwitcher(restoreFocus: true) }
            VStack(alignment: .leading, spacing: 6) {
                field
                if let locked = model.store.agent(model.switcherTarget) {
                    lockedHint(locked)
                } else {
                    rows
                }
            }
            .padding(8)
            .frame(width: 520)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line))
            .shadow(color: .black.opacity(0.22), radius: 22, y: 8)
            .padding(.top, 84)
        }
        .task(id: model.switcherFocusToken) { focused = true }
    }

    // MARK: Field

    @ViewBuilder private var field: some View {
        HStack(spacing: 8) {
            if let a = model.store.agent(model.switcherTarget) {
                HStack(spacing: 5) {
                    StateDot(state: a.state)
                    Text(a.title).font(Typo.ui(size: 12.5, weight: .semibold)).lineLimit(1)
                }
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Palette.subtle, in: Capsule())
                .frame(maxWidth: 220)
                messageField(a)
            } else {
                Image(systemName: "magnifyingglass").foregroundStyle(.tertiary)
                TextField("Find an agent…", text: Bindable(model).switcherQuery)
                    .textFieldStyle(.plain).font(Typo.ui(size: 14))
                    .focused($focused)
                    .onChange(of: model.switcherQuery) { model.switcherCursor = nil }
                    .modifier(SwitcherKeys())
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
    }

    private func messageField(_ a: AgentSession) -> some View {
        let text = Binding(get: { model.drafts[a.id] ?? "" },
                           set: { model.drafts[a.id] = $0.isEmpty ? nil : $0 })
        return TextField(a.messagePlaceholder, text: text)
            .textFieldStyle(.plain).font(Typo.ui(size: 14))
            .focused($focused)
            .modifier(SwitcherKeys())
    }

    // MARK: Rows

    @ViewBuilder private var rows: some View {
        let list = model.switcherRows
        let pick = model.switcherPick
        if list.isEmpty {
            Text("No agent matches").font(Typo.ui(size: 12)).foregroundStyle(.tertiary)
                .padding(.horizontal, 10).padding(.vertical, 8)
        } else {
            VStack(spacing: 1) {
                ForEach(list, id: \.id) { a in
                    row(a, highlighted: a.id == pick?.id, previous: model.switcherQuery.isEmpty && a.id == model.previousAgent?.id)
                }
            }
            hints("↩ go", "⌘↩ message", "esc close")
        }
    }

    private func row(_ a: AgentSession, highlighted: Bool, previous: Bool) -> some View {
        let needs = AgentStore.group(for: a.state) == .needsYou
        let detail: String = a.isReplaying ? "Loading session…" : needs || a.isWorking ? a.activityLine : (a.lastAgentSnippet ?? "")
        return HStack(spacing: 8) {
            StateDot(state: a.state)
            Text(a.title).font(Typo.ui(size: 13, weight: .medium)).lineLimit(1)
            Text(URL(fileURLWithPath: a.record.projectPath).lastPathComponent)
                .font(Typo.ui(size: 11.5)).foregroundStyle(.tertiary).lineLimit(1)
            Spacer(minLength: 8)
            if highlighted {
                HStack(spacing: 6) {
                    pill("Message ⌘↩", filled: false) { model.switcherCursor = a.id; model.lockSwitcherTarget() }
                    pill("Go ↩", filled: true) { model.switcherCursor = a.id; model.commitSwitcher(.go) }
                }
            } else if previous {
                Text("previous").font(Typo.ui(size: 11, weight: .semibold)).foregroundStyle(Color.accentColor)
            } else if !detail.isEmpty {
                Text(detail).font(Typo.ui(size: 11.5, weight: needs ? .semibold : .regular))
                    .foregroundStyle(needs ? Palette.need : Color.secondary).lineLimit(1)
                    .frame(maxWidth: 190, alignment: .trailing)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(highlighted ? Color.accentColor.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .onTapGesture { model.switcherCursor = a.id; model.commitSwitcher(.go) }
        .onHover { if $0 { model.switcherCursor = a.id } }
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

    private func lockedHint(_ a: AgentSession) -> some View {
        let needs = AgentStore.group(for: a.state) == .needsYou
        return VStack(alignment: .leading, spacing: 4) {
            if needs || a.isWorking {
                Text(a.activityLine).font(Typo.ui(size: 11.5, weight: .semibold))
                    .foregroundStyle(needs ? Palette.need : Color.secondary).lineLimit(1)
                    .padding(.horizontal, 10)
            }
            hints(a.isWorking ? "↩ queue, go" : "↩ send, go", "⌘↩ send, stay", "⌥↩ open in composer", "esc back")
        }
    }

    private func hints(_ items: String...) -> some View {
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
            .onKeyPress(.downArrow) { model.moveSwitcherCursor(1); return .handled }
            .onKeyPress(.upArrow) { model.moveSwitcherCursor(-1); return .handled }
            // ⌃N and ⌃P are cursor moves in a text field, so they have to be taken here.
            .onKeyPress(characters: CharacterSet(charactersIn: "np"), phases: .down) { press in
                guard press.modifiers == .control else { return .ignored }
                model.moveSwitcherCursor(press.characters == "n" ? 1 : -1)
                return .handled
            }
            .onKeyPress(.escape) { model.switcherBack(); return .handled }
            .onKeyPress(.return, phases: .down) { press in
                // As in the menu bar popover: ⌘↩ on a row turns the field into a message for it.
                if press.modifiers.contains(.command) {
                    if model.switcherTarget == nil { model.lockSwitcherTarget() } else { model.commitSwitcher(.stay) }
                }
                else if press.modifiers.contains(.option) { model.commitSwitcher(.composer) }
                else { model.commitSwitcher(.go) }
                return .handled
            }
    }
}
