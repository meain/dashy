import DashyCore
import SwiftUI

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
                    if job.plan.startAt != nil {
                        // A time was read from the text (or picked): save it for then; Start now still starts at once.
                        Button("Save for later") { model.startQuickStartNow(job) }.buttonStyle(.dashyProminent).controlSize(.small)
                        Button("Start now") { model.startQuickStartNow(job, ignoringTime: true) }.buttonStyle(.dashy).controlSize(.small)
                    } else {
                        Button(job.paused ? "Start" : "Start now") { model.startQuickStartNow(job) }.buttonStyle(.dashyProminent).controlSize(.small)
                    }
                    Button("Cancel") { model.cancelQuickStart(job) }.buttonStyle(.dashy).controlSize(.small)
                    // Keys belong to the newest card, so two countdowns don't fight over them.
                    let keyed = model.quickStartJobs.first?.id == job.id
                    Button(job.starred ? "Starred" : "Star") { job.starred.toggle() }.buttonStyle(.dashy).controlSize(.small)
                        .modifier(OptionalShortcut(key: "s", modifiers: .command, enabled: keyed))
                        .help("Bookmark the agent (⌘S)")
                    // With a time, Save for later already is that; without one this stores the prompt with no time.
                    if job.plan.startAt == nil {
                        Button("Plan for later") { model.startQuickStartNow(job, planOnly: true) }.buttonStyle(.dashy).controlSize(.small)
                            .modifier(OptionalShortcut(key: .return, modifiers: [.command, .shift], enabled: keyed))
                            .help("Store the prompt without starting (⌘⇧↩)")
                    }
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
                ForEach(QuickStart.models(for: settings.defaultProviderID), id: \.self) { m in option(m, job.plan.model == m) { job.edit { $0.model = m } } }
            }
            menu("hand.raised", "Mode: \(modeLabel)", changed: job.plan.mode != nil) {
                option("Your default (\(defaultModeLabel))", job.plan.mode == nil) { job.edit { $0.mode = nil } }
                ForEach(modes.filter { $0.0 != "default" }, id: \.0) { m in
                    option(m.1, job.plan.mode == m.0) { job.edit { $0.mode = m.0 } }
                }
            }
            menu("gauge.with.dots.needle.50percent", "Effort: \(effortLabel)", changed: job.plan.effort != nil) {
                option("Your default (\(defaultEffortLabel))", job.plan.effort == nil) { job.edit { $0.effort = nil } }
                ForEach(QuickStart.efforts(for: settings.defaultProviderID), id: \.self) { e in option(e, job.plan.effort == e) { job.edit { $0.effort = e } } }
            }
            menu("clock", job.plan.startAt.map { "Starts \(StartAtText.when($0))" } ?? "Starts: now", changed: job.plan.startAt != nil) {
                option("Now", job.plan.startAt == nil) { job.edit { $0.startAt = nil } }
                option("In 1 hour", false) { job.edit { $0.startAt = Date().addingTimeInterval(3600) } }
                option("Tomorrow · \(SnoozeUntil.tomorrow().formatted(.dateTime.weekday(.abbreviated).hour().minute()))", false) { job.edit { $0.startAt = SnoozeUntil.tomorrow() } }
                option("Next Monday · \(SnoozeUntil.nextMonday().formatted(.dateTime.day().month(.abbreviated).hour().minute()))", false) { job.edit { $0.startAt = SnoozeUntil.nextMonday() } }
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
    /// The agent a new task starts on, and its own models and modes.
    private var pid: ProviderID { settings.defaultProviderID }
    private var models: [(String, String)] { AgentOptions.shared.list(.model, for: pid).map { ($0.value, $0.name) } }
    private var modes: [(String, String)] { AgentOptions.shared.list(.mode, for: pid).map { ($0.value, $0.name) } }
    private var defaultModelLabel: String { Self.label(settings.defaults(for: pid).model ?? "default", in: models) }
    private var defaultModeLabel: String { Self.label(settings.defaults(for: pid).mode ?? (pid == .claude ? "acceptEdits" : ""), in: modes) }
    private var defaultEffortLabel: String { settings.defaults(for: pid).effort ?? "default" }
    private var modelLabel: String { job.plan.model.map { Self.label($0, in: models) } ?? defaultModelLabel }
    private var modeLabel: String { job.plan.mode.map { Self.label($0, in: modes) } ?? defaultModeLabel }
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
