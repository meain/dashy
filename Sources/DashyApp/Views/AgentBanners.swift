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

/// A planned agent in the pane: the prompt is plain text that you click to edit, with the model, mode and
/// effort pills next to it. The card has its own in-place edit (Edit or E).
struct PlannedBanner: View {
    let agent: AgentSession
    var compact = false
    @Environment(AppModel.self) private var model
    @ViewState private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "clock").foregroundStyle(.secondary)
                Text("Planned — not started yet.").font(Typo.ui(size: 12.5))
                Spacer()
                PlannedOptions(agent: agent)
            }
            PlannedTitleField(agent: agent)
            if editing {
                PlannedPromptEditor(agent: agent, fontSize: 12.5, maxHeight: 220) { editing = false }
            } else if let p = agent.record.plannedPrompt {
                Text(p).font(Typo.ui(size: 12.5)).foregroundStyle(.secondary).lineLimit(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { editing = true }
                    .help("Click to edit the prompt")
            }
            StartAtBanner(agent: agent)
            QueuedBanner(agent: agent)
            HStack(spacing: 8) {
                Spacer()
                Menu {
                    StartAtItems(agent: agent)
                } label: {
                    Text(agent.record.plannedStartAt == nil ? "Start at…" : "Change time…")
                }
                .menuStyle(.button).fixedSize()
                .help("Start at a time: it comes out of hiding 5 minutes before")
                if agent.record.afterFree == nil {
                    Button("When free") { model.store.startWhenFree(agent) }
                        .help("Start once no other agent in this repo is busy (one at a time, first in first out)")
                }
                Button("Plan") { model.store.startPlanned(agent, mode: "plan") }
                    .help("Start in plan mode, whatever the agent's mode")
                Button("Start") { model.startPlanned(agent) }
            }
        }
        .padding(.horizontal, compact ? 14 : 20)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.08))
    }
}

/// The planned prompt as plain text with a thin accent bar and a caret, saved shortly after each change.
/// ⌘↩, clicking away or Esc end it; Esc puts back the text from when editing began. `onDone` closes the editor.
struct PlannedPromptEditor: View {
    let agent: AgentSession
    var fontSize: CGFloat = 12.5
    var maxHeight: CGFloat = 120
    /// Clicking elsewhere ends the edit. Off on the card, where Done is a button and a blur would race its click.
    var endsOnBlur = true
    var onDone: () -> Void
    @Environment(AppModel.self) private var model
    @ViewState private var text = ""
    @ViewState private var original = ""
    /// Two lines until the text view reports its real height, so the first frame isn't clipped.
    @ViewState private var height: CGFloat = 36
    @ViewState private var hadFocus = false
    @ViewState private var finished = false
    @ViewState private var saveTask: Task<Void, Never>?

    private func commit() {
        saveTask?.cancel()
        model.store.updatePlanned(agent, prompt: text)
    }

    private func finish(cancel: Bool) {
        guard !finished else { return }
        finished = true
        saveTask?.cancel()
        if cancel { text = original; model.store.updatePlanned(agent, prompt: original) } else { commit() }
        onDone()
    }

    var body: some View {
        let scale = FontSettings.shared.scale
        ComposerTextView(text: $text, height: $height, placeholder: "Prompt", focusToken: model.composerFocusToken,
                         onSubmit: { _ in finish(cancel: false) },
                         onEscape: { finish(cancel: true); return true },
                         onFocusChange: { focused in
                             if focused { hadFocus = true } else if hadFocus && endsOnBlur { finish(cancel: false) }
                         },
                         autofocus: true, fontSize: fontSize, returnInsertsNewline: true)
            .frame(height: min(maxHeight * scale, max(36 * scale, height)))
            .padding(.leading, 9)
            .overlay(alignment: .leading) { Rectangle().fill(Color.accentColor).frame(width: 2) }
            .onAppear {
                text = agent.record.plannedPrompt ?? ""
                original = text
                // Start reads the stored prompt, so it flushes a pending edit first.
                model.plannedCommits[agent.id] = { commit() }
            }
            .onChange(of: text) {
                guard hadFocus || !finished else { return }
                saveTask?.cancel()
                saveTask = Task {
                    try? await Task.sleep(for: .milliseconds(500))
                    if !Task.isCancelled { commit() }
                }
            }
            .onDisappear {
                if !finished { commit() }
                model.plannedCommits[agent.id] = nil
            }
    }
}

/// Model, mode and effort of a planned agent as the same plain pills a started agent shows. They apply at once.
struct PlannedOptions: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    private func menu(_ label: String, current: String, items: [(String, String)], set: @escaping (String) -> Void) -> some View {
        Menu {
            ForEach(items, id: \.0) { item in
                Button { set(item.0) } label: {
                    if item.0 == current { Label(item.1, systemImage: "checkmark") } else { Text(item.1) }
                }
            }
        } label: {
            Pill(text: label + (items.first { $0.0 == current }?.1 ?? current), style: label.isEmpty && current == "plan" ? .accent : .plain)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
    }

    var body: some View {
        HStack(spacing: 6) {
            menu("", current: agent.record.model ?? "default", items: NewAgentSheet.models) { model.store.updatePlanned(agent, model: $0) }
            menu("", current: agent.record.mode ?? "default", items: NewAgentSheet.modes) { model.store.updatePlanned(agent, mode: $0) }
            menu("Effort: ", current: agent.record.plannedEffort ?? "default", items: NewAgentSheet.efforts.map { ($0, $0.capitalized) }) {
                model.store.updatePlanned(agent, effort: $0)
            }
        }
    }
}

struct StatusBanner: View {
    let agent: AgentSession
    /// Overview's pane: the same 14pt inset as its header and thread.
    var compact = false
    @Environment(AppModel.self) private var model

    var body: some View {
        switch agent.status {
        case .failed(let msg):
            banner(icon: "exclamationmark.triangle.fill", color: Palette.error, text: msg, selectable: true) {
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
            PlannedBanner(agent: agent, compact: compact)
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
                banner(icon: "exclamationmark.triangle.fill", color: Palette.need, text: "direnv failed, so the agent runs without it: \(message)", selectable: true) {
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
                banner(icon: "exclamationmark.triangle.fill", color: Palette.error, text: e, selectable: true) {
                    // Only for transient errors (overloaded, rate limit, network, timeout), and gone once you
                    // send anything else: Retry sends the failed message once.
                    if agent.canRetry {
                        Button("Retry") { model.store.retryFailedPrompt(agent) }
                            .buttonStyle(.dashy).controlSize(.small)
                            .help(agent.retryable.count > 1 ? "Send the \(agent.retryable.count) failed messages again, as one"
                                                           : "Send the failed message again")
                    }
                    IconButton("xmark", help: "Dismiss", size: .small) { agent.dismissError() }
                }
            }
        }
    }

    /// `selectable` for error text: it can be long, so it's selectable and in full in the tooltip.
    @ViewBuilder
    private func banner<A: View>(icon: String, color: Color, text: String, selectable: Bool = false,
                                 @ViewBuilder actions: () -> A) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(color)
            if selectable {
                Text(text).font(Typo.ui(size: 12.5)).lineLimit(2)
                    .textSelection(.enabled)
                    .help(text)
            } else {
                Text(text).font(Typo.ui(size: 12.5)).lineLimit(2)
            }
            Spacer()
            actions()
        }
        .padding(.horizontal, compact ? 14 : 20)
        .padding(.vertical, 8)
        .background(color.opacity(0.08))
    }
}

/// Requests the agent is blocked on, pinned above the composer.
struct PendingStack: View {
    let agent: AgentSession
    var compact = false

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
            .padding(.horizontal, compact ? 14 : 20)
            .padding(.bottom, 10)
            // Requests get their full height first; the transcript above shrinks and scrolls instead.
            .layoutPriority(1)
        }
    }
}

/// The planned agent's title as a plain text field. It saves on ↩, when focus leaves and when the field goes away.
struct PlannedTitleField: View {
    let agent: AgentSession
    var fontSize: CGFloat = 13
    @Environment(AppModel.self) private var model
    @ViewState private var text = ""
    @FocusState private var focused: Bool

    private func commit() {
        guard text != agent.record.title else { return }
        model.store.updatePlanned(agent, title: text)
        text = agent.record.title
    }

    var body: some View {
        TextField("Title", text: $text)
            .textFieldStyle(.plain)
            .font(Typo.ui(size: fontSize, weight: .semibold))
            .focused($focused)
            .onSubmit { commit(); focused = false }
            .onChange(of: focused) { if !focused { commit() } }
            .onAppear { text = agent.record.title }
            .onDisappear { commit() }
            .padding(.leading, 6)
            .overlay(alignment: .leading) { Rectangle().fill(Color.accentColor).frame(width: 2) }
    }
}

/// "quiet 6m": a working agent that has had no update for a few minutes (`AgentSession.quietMinutes`). Neutral
/// on purpose: a long build is quiet too. It redraws when the minute changes, with no clock of its own.
struct QuietPill: View {
    let agent: AgentSession

    var body: some View {
        if let m = agent.quietMinutes {
            HStack(spacing: 3) {
                Image(systemName: "moon.zzz").font(Typo.ui(size: 9.5))
                Text(AgentSession.quietLabel(m))
            }
            .font(Typo.ui(size: 10.5)).lineLimit(1).fixedSize()
            .padding(.horizontal, 7).padding(.vertical, 1)
            .foregroundStyle(.secondary)
            .background(Palette.subtle, in: Capsule())
            .help(agent.runningTool != nil
                  ? "Still working, but nothing new for \(m) minutes. The running tool may just be slow (a build, a test run)."
                  : "Still working, but nothing new from the agent for \(m) minutes.")
        }
    }
}

/// Words for a queued agent (ProjectQueue.swift): "queued · 2nd" and what it waits on.
@MainActor
enum QueuedText {
    static func pill(_ agent: AgentSession, _ store: AgentStore) -> String? {
        guard let q = agent.record.afterFree else { return nil }
        if q.isHeld { return "queued · held" }
        return store.queuePlace(agent).map { "queued · \(AgentStore.ordinal($0.place))" } ?? "queued"
    }

    static func detail(_ agent: AgentSession, _ store: AgentStore) -> String {
        guard let q = agent.record.afterFree else { return "" }
        let repo = URL(fileURLWithPath: store.checkoutRoot(agent)).lastPathComponent
        let what = q.text == nil ? "Starts" : "Sends"
        if q.isHeld { return "Held after Dashy restarted: the turns it waited on were cut short. Send now or cancel." }
        guard let place = store.queuePlace(agent) else { return "\(what) once \(repo) is free" }
        let waits = place.waitingOn.map(\.title)
        if waits.isEmpty { return place.place == 1 ? "\(what) now" : "\(what) after the \(place.place - 1) ahead of it in \(repo)" }
        let ahead = place.place > 1 ? ", then the \(place.place - 1) ahead of it" : ""
        return "\(what) once \(repo) is free: after \(waits.joined(separator: ", "))\(ahead)"
    }
}

extension AppModel {
    /// Take an agent out of its project queue; a held message goes back into the draft.
    func cancelQueued(_ agent: AgentSession) {
        guard let t = store.cancelQueued(agent) else { return }
        let d = drafts[agent.id] ?? ""
        drafts[agent.id] = d.isEmpty ? t : d + "\n\n" + t
    }
}

/// "queued · 1st" on a card: a menu with Send now and Cancel.
struct QueuedPill: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        if let label = QueuedText.pill(agent, model.store) {
            Menu {
                Button(agent.record.afterFree?.text == nil ? "Start now" : "Send now") { model.store.releaseQueued(agent) }
                Button("Cancel") { model.cancelQueued(agent) }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "hourglass").font(Typo.ui(size: 9.5))
                    Text(label)
                }
                .font(Typo.ui(size: 10.5, weight: .semibold)).lineLimit(1).fixedSize()
                .padding(.horizontal, 7).padding(.vertical, 1)
                .foregroundStyle(Color.accentColor)
                .background(Palette.accentSoft, in: Capsule())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
            .help(QueuedText.detail(agent, model.store))
        }
    }
}

/// Above the composer (and in a planned agent's banner): the held message and what it waits on.
struct QueuedBanner: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        if let q = agent.record.afterFree {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "hourglass").foregroundStyle(Color.accentColor)
                    Text(QueuedText.detail(agent, model.store)).font(Typo.ui(size: 11.5, weight: .medium)).lineLimit(2)
                    Spacer()
                    Button(q.text == nil ? "Start now" : "Send now") { model.store.releaseQueued(agent) }
                        .buttonStyle(.dashyBorderless).font(Typo.ui(size: 11.5))
                    Button("Cancel") { model.cancelQueued(agent) }
                        .buttonStyle(.dashyBorderless).font(Typo.ui(size: 11.5))
                }
                if let t = q.text {
                    Text(t).font(Typo.ui(size: 12)).foregroundStyle(.secondary).lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Palette.accentSoft, in: RoundedRectangle(cornerRadius: 8))
        }
    }
}
