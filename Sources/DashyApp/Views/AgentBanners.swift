import DashyCore
import SwiftUI

/// A pill that opens a menu of a config option's values (model, mode, effort).
struct OptionMenu: View {
    let agent: AgentSession
    let option: SessionConfigOption
    var prefix = ""

    var body: some View {
        Menu {
            ForEach(option.options) { o in
                Button {
                    Task { await agent.setOption(option, value: o.value) }
                } label: {
                    if o.value == option.currentString { Label(o.name, systemImage: "checkmark") } else { Text(o.name) }
                }
            }
        } label: {
            Pill(text: prefix + (option.currentOptionName ?? option.name), style: option.category == "mode" && option.currentString == "plan" ? .accent : .plain)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(agent.status != .ready)
    }
}

/// A planned agent in the pane: the prompt, model, mode and effort are always editable and save as you type.
/// The adapter's own option menus don't exist yet, because the agent hasn't started.
struct PlannedBanner: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "clock").foregroundStyle(.secondary)
                Text("Planned — not started yet.").font(Typo.ui(size: 12.5))
                Spacer()
                Button("Plan") { model.store.startPlanned(agent, mode: "plan") }
                    .help("Start in plan mode, whatever the agent's mode")
                Button("Start") { model.startPlanned(agent) }
            }
            PlannedEditor(agent: agent, style: .pane)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.08))
    }
}

/// Prompt, model, mode and effort of a planned agent, saved shortly after each change. Esc puts back what
/// was there when editing began. In the pane it is always shown; on a card it replaces the card's body.
struct PlannedEditor: View {
    enum Style { case pane, card }
    let agent: AgentSession
    var style: Style
    @Environment(AppModel.self) private var model
    @ViewState private var prompt = ""
    @ViewState private var modelId = "default"
    @ViewState private var mode = "default"
    @ViewState private var effort = "default"
    @ViewState private var height: CGFloat = 22
    @ViewState private var loaded = false
    @ViewState private var saveTask: Task<Void, Never>?
    /// The values when editing began, for Esc.
    @ViewState private var original: (prompt: String, model: String, mode: String, effort: String)?

    private var card: Bool { style == .card }

    private func load() {
        prompt = agent.record.plannedPrompt ?? ""
        modelId = agent.record.model ?? "default"
        mode = agent.record.mode ?? "default"
        effort = agent.record.plannedEffort ?? "default"
        original = (prompt, modelId, mode, effort)
        loaded = true
    }

    /// Write the fields now. A blank prompt is skipped by the store, so the old one stays.
    private func commit() {
        saveTask?.cancel()
        guard loaded else { return }
        model.store.updatePlanned(agent, prompt: prompt, model: modelId, mode: mode, effort: effort)
    }

    private func changed() {
        guard loaded else { return }
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { commit() }
        }
    }

    /// Put back the values from when editing began.
    private func revert() {
        saveTask?.cancel()
        guard let o = original else { return }
        prompt = o.prompt; modelId = o.model; mode = o.mode; effort = o.effort
        model.store.updatePlanned(agent, prompt: o.prompt, model: o.model, mode: o.mode, effort: o.effort)
    }

    private func finish(cancel: Bool) {
        if cancel { revert() } else { commit() }
        if card { model.editingPlannedId = nil }
    }

    private func menu(_ label: String, current: String, items: [(String, String)], set: @escaping (String) -> Void) -> some View {
        Menu {
            ForEach(items, id: \.0) { item in
                Button { set(item.0) } label: {
                    if item.0 == current { Label(item.1, systemImage: "checkmark") } else { Text(item.1) }
                }
            }
        } label: {
            Pill(text: label + (items.first { $0.0 == current }?.1 ?? current), style: current == "plan" && label.isEmpty ? .accent : .plain, trailingImage: "chevron.down")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
    }

    var body: some View {
        let scale = FontSettings.shared.scale
        VStack(alignment: .leading, spacing: 8) {
            ComposerTextView(text: $prompt, height: $height, placeholder: "Prompt", focusToken: model.composerFocusToken,
                             onSubmit: { _ in finish(cancel: false) },
                             onEscape: { finish(cancel: true); return true },
                             onFocusChange: { if $0 { original = (prompt, modelId, mode, effort) } },
                             autofocus: card, fontSize: card ? 12.5 : 13, returnInsertsNewline: true)
                .frame(height: card ? min(70 * scale, max(36 * scale, height)) : min(200 * scale, max(44 * scale, height)))
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line))
            HStack(spacing: 6) {
                menu("", current: modelId, items: NewAgentSheet.models) { modelId = $0 }
                menu("", current: mode, items: NewAgentSheet.modes) { mode = $0 }
                menu("Effort: ", current: effort, items: NewAgentSheet.efforts.map { ($0, $0.capitalized) }) { effort = $0 }
                Spacer(minLength: 4)
                if card {
                    Button("Cancel") { finish(cancel: true) }.buttonStyle(.dashy)
                    Button("Start") { commit(); model.startPlanned(agent) }.buttonStyle(.dashyProminent)
                }
            }
            .controlSize(.small)
            if card {
                Text("⌘↩ done · ⎋ cancel").font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary)
            }
        }
        .onAppear { if !loaded { load() } }
        .onChange(of: prompt) { changed() }
        .onChange(of: modelId) { changed() }
        .onChange(of: mode) { changed() }
        .onChange(of: effort) { changed() }
        .onDisappear { commit() }
    }
}

struct StatusBanner: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        switch agent.status {
        case .failed(let msg):
            banner(icon: "exclamationmark.triangle.fill", color: Palette.error, text: msg) {
                Button("Restart") { model.store.restart(agent) }
                Button("Open Log") { model.openLog(agent) }
            }
        case .connecting:
            if agent.envState == .loading {
                banner(icon: "shippingbox", color: .secondary, text: "Loading the project's direnv environment… (a cold nix shell can take minutes)") {
                    ProgressView().controlSize(.small)
                    Button("Skip") { model.store.skipEnvLoad(agent) }
                }
            } else {
                banner(icon: "hourglass", color: .secondary, text: agent.record.sessionId == nil ? "Starting agent…" : "Loading session…") {
                    ProgressView().controlSize(.small)
                }
            }
        case .notStarted where agent.record.plannedPrompt != nil, .stopped where agent.record.plannedPrompt != nil:
            PlannedBanner(agent: agent)
        case .notStarted, .stopped:
            banner(icon: agent.isPreview ? "doc.text" : "pause.circle", color: .secondary,
                   text: "Session is currently paused") {
                Button("Resume") { model.store.restart(agent) }
            }
        case .ready:
            switch agent.envState {
            case .blocked:
                banner(icon: "lock.shield", color: Palette.need, text: "This project's .envrc is blocked, so the agent runs without its environment.") {
                    Button("Allow") {
                        Task {
                            do { try await model.store.allowDirenv(agent) } catch { model.store.lastError = "direnv allow failed: \(error)" }
                        }
                    }
                    Button("Skip for project") { model.store.disableDirenv(agent) }
                }
            case .failed(_, let message):
                banner(icon: "exclamationmark.triangle.fill", color: Palette.need, text: "direnv failed, so the agent runs without it: \(message)") {
                    Button("Retry") { model.store.reloadEnv(agent) }
                    Button("Skip for project") { model.store.disableDirenv(agent) }
                }
            case .stale:
                banner(icon: "arrow.triangle.2.circlepath", color: .secondary, text: "The project's direnv environment changed since this agent started.") {
                    Button("Reload") { model.store.reloadEnv(agent) }
                }
            default: EmptyView()
            }
            if let e = agent.lastError {
                banner(icon: "exclamationmark.triangle.fill", color: Palette.error, text: e) { EmptyView() }
            }
        }
    }

    private func banner<A: View>(icon: String, color: Color, text: String, @ViewBuilder actions: () -> A) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).font(Typo.ui(size: 12.5)).lineLimit(2)
            Spacer()
            actions()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(color.opacity(0.08))
    }
}

/// Requests the agent is blocked on, pinned above the composer.
struct PendingStack: View {
    let agent: AgentSession

    var body: some View {
        let items = agent.allPending
        if !items.isEmpty {
            // The oldest request is shown in full and owns the keyboard shortcuts; the rest stay compact.
            VStack(spacing: 10) {
                ForEach(Array(items.enumerated()), id: \.element.1.id) { i, item in
                    RequestCard(agent: item.0, request: item.1, compact: i > 0, primary: i == 0)
                }
                if items.count > 1 {
                    Text("\(items.count - 1) more waiting — answer the first to bring the next one up")
                        .font(Typo.ui(size: 11)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 10)
            // Requests get their full height first; the transcript above shrinks and scrolls instead.
            .layoutPriority(1)
        }
    }
}
