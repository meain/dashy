import DashyCore
import SwiftUI

struct FocusView: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            ExpandedTopBar { EmptyView() }
            Divider()
            AgentHeader(agent: agent)
            Divider()
            StatusBanner(agent: agent)
            AgentTabBar(agent: agent)
            AgentTabContent(agent: agent)
            PendingStack(agent: agent)
            ComposerView(agent: agent)
            if model.terminalOpen.contains(agent.id) && !model.poppedOut.contains(agent.id) {
                TerminalDrawer(agent: agent)
                    .frame(height: 320)
                    .transition(.move(edge: .bottom))
            }
        }
        // Inside the inspector's content, or the main column keeps the title bar's safe area (a gap above our bar).
        .ignoresSafeArea(.container, edges: .top)
        .inspector(isPresented: $model.inspectorOpen) {
            InspectorView(agent: agent)
                .ignoresSafeArea(.container, edges: .top)
                .inspectorColumnWidth(min: 240, ideal: 300, max: 420)
        }
        .onAppear { agent.markRead() }
    }
}

struct AgentHeader: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            Text(agent.title).font(Typo.ui(size: 15, weight: .semibold)).lineLimit(1)
            Pill(text: agent.record.projectName)
            if agent.record.isolation != .sameDirectory {
                Pill(text: "\(agent.record.isolation == .jjWorkspace ? "jj ws" : "worktree"): \(agent.record.workspaceName ?? agent.record.directoryName)")
            }
            Spacer()
            if let model = agent.modelOption { OptionMenu(agent: agent, option: model) }
            if let effort = agent.effortOption { OptionMenu(agent: agent, option: effort, prefix: "effort: ") }
            if let mode = agent.modeOption { OptionMenu(agent: agent, option: mode) }
            Divider().frame(height: 16)
            Button { model.toggleReview() } label: { Image(systemName: "plusminus") }
                .buttonStyle(.dashyBorderless).help("Review changes (⌘D)")
            Button { model.toggleTerminal(agent) } label: { Image(systemName: "terminal") }
                .buttonStyle(.dashyBorderless).help("Terminal (⌃`)")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }
}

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

/// A planned agent's stored prompt, editable until it is started.
struct PlannedBanner: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model
    @ViewState private var editing = false
    @ViewState private var text = ""
    @ViewState private var height: CGFloat = 22

    private func save() {
        model.store.updatePlanned(agent, prompt: text)
        editing = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "clock").foregroundStyle(.secondary)
                Text("Planned — not started yet.").font(Typo.ui(size: 12.5))
                Spacer()
                if editing {
                    Button("Cancel") { editing = false }
                    Button("Save") { save() }
                } else {
                    Button("Edit") {
                        text = agent.record.plannedPrompt ?? ""
                        editing = true
                    }
                    Button("Plan") { model.store.startPlanned(agent, mode: "plan") }
                        .help("Start in plan mode, whatever the agent's mode")
                    Button("Start") { model.store.startPlanned(agent) }
                }
            }
            if editing {
                ComposerTextView(text: $text, height: $height, placeholder: "Prompt", focusToken: model.composerFocusToken,
                                 onSubmit: { _ in save() }, onEscape: { editing = false; return true })
                    .frame(height: min(200 * FontSettings.shared.scale, max(44 * FontSettings.shared.scale, height)))
            } else if let p = agent.record.plannedPrompt {
                Text(p).font(Typo.ui(size: 12.5)).foregroundStyle(.secondary).lineLimit(4)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.08))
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
                   text: agent.isPreview
                       ? "Preview from the session log — not running. Send a message or resume to continue."
                       : "Not running. Send a message or resume to continue.") {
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
