import DashyCore
import SwiftUI

/// The right half of the wide ⌘K panel: what the highlighted row is, and what you can do to it without leaving.
/// An agent shows its last turn and the request it is waiting on; a note is editable; a setting shows what it does
/// with its control. The list keeps the keyboard until Tab moves it into a note.
struct SwitcherPreview: View {
    let row: AppModel.SwitcherRow

    var body: some View {
        Group {
            switch row {
            case .agent(let a): AgentPreview(agent: a)
            case .note(let id, _, _): NotePreview(noteId: id)
            case .setting(let id): SettingPreview(id: id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// A small button in the panel's own style (the same look as the row pills).
private struct PreviewButton: View {
    let title: String
    var filled = false
    var role: ButtonRole?
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            Text(title).font(Typo.ui(size: 11.5, weight: .semibold))
                .foregroundStyle(filled ? Color.white : Color.primary)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(filled ? Color.accentColor : Palette.card, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(filled ? Color.clear : Palette.line))
        }
        .buttonStyle(.plain)
    }
}

private struct Chip: View {
    let text: String
    var body: some View {
        Text(text).font(Typo.ui(size: 10.5)).foregroundStyle(.secondary)
            .padding(.horizontal, 7).padding(.vertical, 1)
            .background(Palette.subtle.opacity(0.6), in: Capsule())
            .lineLimit(1)
    }
}

// MARK: Agent

private struct AgentPreview: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        let a = agent
        let last = a.entries.last { $0.kind == .agent }?.text ?? ""
        let asked = a.entries.last { $0.kind == .user }?.text ?? ""
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                StateDot(state: a.state)
                Text(a.title).font(Typo.ui(size: 14, weight: .semibold)).lineLimit(1)
                Chip(text: URL(fileURLWithPath: a.record.projectPath).lastPathComponent)
            }
            if a.isReplaying {
                Text("Loading session…").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
            } else if a.isWorking || a.hasPending {
                Text(a.activityLine).font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            if !asked.isEmpty {
                Text(asked).font(Typo.ui(size: 12)).foregroundStyle(.secondary).lineLimit(3)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(Palette.subtle.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            ScrollView {
                if last.isEmpty {
                    Text("Nothing yet").font(Typo.ui(size: 12.5)).foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(SwitcherView.markdown(String(last.suffix(1500)))).font(Typo.ui(size: 12.5))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let (owner, req) = a.allPending.first {
                request(owner, req)
            }
            HStack(spacing: 6) {
                PreviewButton(title: "Go to agent ↩", filled: !a.hasPending) {
                    model.switcherCursor = "agent:\(a.id)"; model.commitSwitcher(.go)
                }
                PreviewButton(title: "Message ⌘↩") { model.switcherCursor = "agent:\(a.id)"; model.lockSwitcherTarget() }
            }
        }
        .padding(12)
    }

    @ViewBuilder private func request(_ owner: AgentSession, _ req: PendingRequest) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(req.summary).font(Typo.ui(size: 12, weight: .semibold)).lineLimit(3)
            if req.isPermission {
                HStack(spacing: 6) {
                    if let o = req.approveOption {
                        PreviewButton(title: req.isPlanApproval ? "Approve" : "Allow", filled: true) {
                            owner.answerPermission(req.id, optionId: o.optionId)
                        }
                    }
                    PreviewButton(title: req.isPlanApproval ? "Reject" : "Deny") { owner.rejectPermission(req.id) }
                }
            } else {
                Text("Answer it in the agent.").font(Typo.ui(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.need.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.need.opacity(0.6)))
    }
}

// MARK: Note

private struct NotePreview: View {
    let noteId: String
    @Environment(AppModel.self) private var model

    var body: some View {
        if let note = model.notes.note(noteId) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "note.text").foregroundStyle(.tertiary)
                    Text(note.title).font(Typo.ui(size: 14, weight: .semibold)).lineLimit(1)
                    Chip(text: NoteLanguage.forExt(note.ext).name)
                    Spacer(minLength: 0)
                }
                .padding(12)
                NoteEditor(
                    text: Binding(get: { model.notes.note(noteId)?.text ?? "" }, set: { model.notes.update(noteId, text: $0) }),
                    ext: note.ext,
                    focusToken: model.switcherPaneToken,
                    focusOnAppear: false,
                    vim: model.store.settings.vimNotes != false,
                    onEscape: { model.switcherFocusToken += 1 })
                    .id(noteId)
                    .background(Palette.subtle.opacity(0.35))
                Text("Tab to edit here · saves as you type · esc back to the list · ↩ open in the drawer")
                    .font(Typo.ui(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                    .padding(.horizontal, 12).padding(.vertical, 6)
            }
        }
    }
}

// MARK: Setting

private struct SettingPreview: View {
    let id: String
    @Environment(AppModel.self) private var model

    var body: some View {
        let meta = SettingsCatalog.meta(id)
        let quick = QuickSettings.make(id, store: model.store)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "gearshape").foregroundStyle(.tertiary)
                Text(meta.title).font(Typo.ui(size: 14, weight: .semibold)).lineLimit(2)
            }
            Chip(text: "Settings › \(meta.page.title) › \(meta.group)")
            Text(LocalizedStringKey(meta.help)).font(Typo.ui(size: 12.5)).foregroundStyle(.secondary)
            if let more = meta.more {
                Text(LocalizedStringKey(more)).font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.subtle.opacity(0.5), in: RoundedRectangle(cornerRadius: 7))
            }
            if let quick {
                control(quick)
            } else {
                Text("This one is changed on the Settings page.").font(Typo.ui(size: 11.5)).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                PreviewButton(title: "Open in Settings ↩", filled: quick == nil) {
                    model.switcherCursor = "setting:\(id)"; model.commitSwitcher(.go)
                }
                if let quick, quick.changed {
                    PreviewButton(title: "Reset to default") { quick.reset() }
                }
            }
        }
        .padding(12)
    }

    @ViewBuilder private func control(_ q: QuickSetting) -> some View {
        HStack(spacing: 10) {
            switch q.control {
            case .toggle(let on, let set, _):
                Toggle("", isOn: Binding(get: { on }, set: set)).labelsHidden().toggleStyle(DashySwitchStyle())
                Text(on ? "On" : "Off").font(Typo.ui(size: 12.5, weight: .medium))
            case .choice(let cur, let options, let set, _):
                Picker("", selection: Binding(get: { cur }, set: set)) {
                    ForEach(options, id: \.tag) { Text($0.label).tag($0.tag) }
                }
                .labelsHidden().frame(width: 190)
            }
            Spacer(minLength: 0)
            Text(q.enabled ? "⌘↩ \({ if case .toggle = q.control { "flip" } else { "next value" } }())" : "Turn the setting above it on first")
                .font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
        }
        .padding(9)
        .background(Palette.subtle.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
        .disabled(!q.enabled)
        .opacity(q.enabled ? 1 : 0.55)
    }
}
