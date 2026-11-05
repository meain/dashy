import DashyCore
import SwiftUI

/// ⌘⇧N: type a task or a question. ↩ lets the helper decide: a question is answered here, a task becomes a card in
/// Overview (`AppModel.QuickStartJob`, `QuickStartCard`). ⌘↩ always makes a card, ⇧↩ adds a line.
struct QuickStartView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.14)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { model.closeQuickStart(restoreFocus: true) }
            VStack(alignment: .leading, spacing: 0) {
            if model.quickStartFromLink, model.quickStartAnswer == nil, !model.quickStartThinking {
                // A strip across the top of the panel, so it reads before the text does.
                LinkStrip(message: "Opened from a link · nothing has run yet")
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "sparkles").foregroundStyle(.tertiary).padding(.top, 3)
                    TextField("", text: Bindable(model).quickStartText, axis: .vertical)
                        .lineLimit(1...6)
                        .overlay(alignment: .topLeading) {
                            // Drawn here, not as the field's prompt, so it is always the faded colour.
                            if model.quickStartText.isEmpty {
                                Text(verbatim: model.quickStartAnswer == nil ? "Ask or start a task, e.g. review https://github.com/…/pull/42"
                                     : "Ask something else, or ⌘↩ to make it an agent")
                                    .font(Typo.ui(size: 14)).foregroundStyle(.tertiary).lineLimit(1)
                                    .allowsHitTesting(false)
                            }
                        }
                        .textFieldStyle(.plain).font(Typo.ui(size: 14))
                        .focused($focused)
                        .disabled(model.quickStartThinking)
                        .onKeyPress(.escape) { model.quickStartBack(); return .handled }
                        .onKeyPress(.return, phases: .down) { press in
                            let cmd = press.modifiers.contains(.command)
                            if press.modifiers.contains(.shift) {
                                if cmd { model.commitQuickStart(forceAnswer: true) } else { model.quickStartText += "\n" }
                                return .handled
                            }
                            model.commitQuickStart(forceAgent: cmd)
                            return .handled
                        }
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                if let a = model.quickStartAnswer { answer(a) }
                status
            }
            .padding(8)
            }
            .frame(width: 560)
            .background(Palette.card)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line))
            .shadow(color: .black.opacity(0.22), radius: 22, y: 8)
            .padding(.top, 84)
        }
        // The field may not be in the window yet (or the Overview list still holds focus) on the first try, so ask
        // again after the layout pass and once more shortly after.
        .task(id: model.quickStartFocusToken) {
            focused = true
            for delay in [30, 120] {
                try? await Task.sleep(for: .milliseconds(delay))
                if Task.isCancelled { return }
                focused = true
            }
        }
    }

    private func answer(_ a: AppModel.QuickAnswer) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(a.question).font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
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

    @ViewBuilder private var status: some View {
        if model.quickStartThinking {
            live
        } else if let e = model.quickStartError {
            Text(e).font(Typo.ui(size: 11.5)).foregroundStyle(Palette.need).lineLimit(3)
                .padding(.horizontal, 10).padding(.bottom, 2)
        } else {
            Text(model.quickStartAnswer == nil ? "↩ answer or start · ⌘↩ start an agent · ⇧↩ new line · esc close"
                 : "↩ ask · ⌘↩ make it an agent · esc close")
                .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                .padding(.horizontal, 10).padding(.bottom, 2)
        }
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
}

/// The placeholder in the grid while a quick start picks (spinner), counts down (chips you can change, Start now,
/// Cancel) or has failed (Retry). It is the same size as an agent card and turns into one when the agent starts.
struct QuickStartCard: View {
    let job: AppModel.QuickStartJob
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                lead
                Text(job.text).font(Typo.ui(size: 13, weight: .semibold)).lineLimit(2)
                Spacer(minLength: 4)
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(height: 210 * max(1, FontSettings.shared.scale))
        .background(Palette.card.opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
    }

    @ViewBuilder private var lead: some View {
        switch job.phase {
        case .picking, .starting: ProgressView().controlSize(.small)        case .countdown:
            Text(job.paused ? "⏸" : "\(job.secondsLeft)")
                .font(Typo.ui(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(Color.accentColor)
                .frame(width: 20, height: 20).background(Palette.accentSoft, in: Circle())
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.need)
        }
    }

    @ViewBuilder private var content: some View {
        switch job.phase {
        case .picking:
            VStack(alignment: .leading, spacing: 3) {
                Text("Picking a project and settings…").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                if !job.activity.isEmpty, job.activity != "Working…" {
                    Text(job.activity).font(Typo.mono(size: 11)).foregroundStyle(.tertiary).lineLimit(2)
                }
            }
        case .starting:
            Text("Starting…").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(message).font(Typo.ui(size: 12)).foregroundStyle(Palette.need).lineLimit(4)
                HStack(spacing: 8) {
                    Button("Retry") { model.retryQuickStart(job) }.buttonStyle(.dashyProminent).controlSize(.small)
                    Button("Dismiss") { model.cancelQuickStart(job) }.buttonStyle(.dashy).controlSize(.small)
                }
            }
        case .countdown:
            VStack(alignment: .leading, spacing: 8) {
                chips
                Text(pathLine).font(Typo.mono(size: 11)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                if let c = job.plan.context {
                    Text(c).font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(3)
                }
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    Button(job.paused ? "Start" : "Start now") { model.startQuickStartNow(job) }.buttonStyle(.dashyProminent).controlSize(.small)
                    Button("Cancel") { model.cancelQuickStart(job) }.buttonStyle(.dashy).controlSize(.small)
                    // Keys belong to the newest card, so two countdowns don't fight over them.
                    let keyed = model.quickStartJobs.first?.id == job.id
                    Button(job.starred ? "Starred" : "Star") { job.starred.toggle() }.buttonStyle(.dashy).controlSize(.small)
                        .modifier(OptionalShortcut(key: "s", modifiers: .command, enabled: keyed))
                        .help("Bookmark the agent (⌘S)")
                    Button("Plan for later") { model.startQuickStartNow(job, planOnly: true) }.buttonStyle(.dashy).controlSize(.small)
                        .modifier(OptionalShortcut(key: .return, modifiers: [.command, .shift], enabled: keyed))
                        .help("Store the prompt without starting (⌘⇧↩)")
                    Text(job.paused ? "paused" : "in \(job.secondsLeft)s")
                        .font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                }
            }
        }
    }

    // MARK: Chips

    private var chips: some View {
        FlowRow(spacing: 6) {
            menu("folder", name(job.plan.projectPath), changed: false) {
                ForEach(projects, id: \.self) { p in
                    Button { job.edit { $0.projectPath = p; if !hasVCS(p, $0.isolation) { $0.isolation = .sameDirectory } } } label: {
                        Label(name(p), systemImage: p == job.plan.projectPath ? "checkmark" : "folder")
                    }
                }
            }
            menu("cpu", "Model: \(modelLabel)", changed: job.plan.model != nil) {
                option("Your default (\(defaultModelLabel))", job.plan.model == nil) { job.edit { $0.model = nil } }
                ForEach(QuickStart.models, id: \.self) { m in option(m, job.plan.model == m) { job.edit { $0.model = m } } }
            }
            menu("hand.raised", "Mode: \(modeLabel)", changed: job.plan.mode != nil) {
                option("Your default (\(defaultModeLabel))", job.plan.mode == nil) { job.edit { $0.mode = nil } }
                ForEach(NewAgentSheet.modes.filter { $0.0 != "default" }, id: \.0) { m in
                    option(m.1, job.plan.mode == m.0) { job.edit { $0.mode = m.0 } }
                }
            }
            menu("gauge.with.dots.needle.50percent", "Effort: \(effortLabel)", changed: job.plan.effort != nil) {
                option("Your default (\(defaultEffortLabel))", job.plan.effort == nil) { job.edit { $0.effort = nil } }
                ForEach(QuickStart.efforts, id: \.self) { e in option(e, job.plan.effort == e) { job.edit { $0.effort = e } } }
            }
            menu("square.on.square", "Where: \(job.plan.isolation.label.lowercased())", changed: job.plan.isolation != defaultIsolation) {
                ForEach(Isolation.allCases.filter { hasVCS(job.plan.projectPath, $0) }) { i in
                    option(i.label, job.plan.isolation == i) { job.edit { $0.isolation = i } }
                }
            }
        }
    }

    /// A chip that opens a menu. A blue one is where the helper (or you) moved off the default.
    private func menu<M: View>(_ icon: String, _ title: String, changed: Bool, @ViewBuilder _ items: () -> M) -> some View {
        Menu(content: items) {
            Pill(text: title, style: changed ? .accent : .plain, systemImage: icon, trailingImage: "chevron.down")
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    private func option(_ title: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: on ? "checkmark" : "circle") }
    }

    private var projects: [String] {
        var seen = Set<String>()
        return ([job.plan.projectPath] + model.store.recentProjects).filter { seen.insert($0).inserted }
    }

    private func name(_ p: String) -> String { (p as NSString).lastPathComponent }

    // What will really be used: the pick, or your Settings default where the helper left it alone.
    private var settings: AppSettings { model.store.settings }
    private var defaultModelLabel: String { Self.label(settings.defaultModel ?? "default", in: NewAgentSheet.models) }
    private var defaultModeLabel: String { Self.label(settings.defaultMode ?? "acceptEdits", in: NewAgentSheet.modes) }
    private var defaultEffortLabel: String { settings.defaultEffort ?? "default" }
    private var modelLabel: String { job.plan.model.map { Self.label($0, in: NewAgentSheet.models) } ?? defaultModelLabel }
    private var modeLabel: String { job.plan.mode.map { Self.label($0, in: NewAgentSheet.modes) } ?? defaultModeLabel }
    private var effortLabel: String { job.plan.effort ?? defaultEffortLabel }

    private static func label(_ id: String, in options: [(String, String)]) -> String {
        (options.first { $0.0 == id }?.1 ?? id).lowercased()
    }

    /// `~/dev/…` form of the folder the agent will run in.
    private var pathLine: String {
        let p = job.plan.projectPath
        let home = NSHomeDirectory()
        return p.hasPrefix(home) ? "~" + p.dropFirst(home.count) : p
    }

    private var defaultIsolation: Isolation {
        model.store.settings.defaultIsolation.flatMap(Isolation.init(rawValue:)) ?? .sameDirectory
    }

    private func hasVCS(_ path: String, _ iso: Isolation) -> Bool {
        let fm = FileManager.default
        switch iso {
        case .sameDirectory: return true
        case .jjWorkspace: return fm.fileExists(atPath: path + "/.jj")
        case .gitWorktree: return fm.fileExists(atPath: path + "/.git")
        }
    }
}
