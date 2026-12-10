import AppKit
import DashyCore
import SwiftUI

/// A selectable chip, used by the schedule forms.
struct ChoiceChip: View {
    let text: String
    var on: Bool
    var disabled = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(Typo.ui(size: 12, weight: on ? .medium : .regular))
                .padding(.horizontal, 10).padding(.vertical, 4)
                .foregroundStyle(on ? Color.accentColor : (disabled ? Color.secondary.opacity(0.5) : .primary))
                .background(on ? Color.accentColor.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(on ? Color.accentColor : Palette.line))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

/// A one-line text field with the sheet's border.
struct FieldBox: View {
    let prompt: String
    @Binding var text: String
    var mono = false
    var width: CGFloat?

    var body: some View {
        TextField("", text: $text, prompt: Text(prompt))
            .textFieldStyle(.plain)
            .font(mono ? Typo.mono(size: 12) : Typo.ui(size: 12.5))
            .padding(.horizontal, 8).padding(.vertical, 5)
            .frame(width: width)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line))
    }
}

/// "If Dashy is closed at the scheduled time": skip the run, or run once when it opens.
struct MissedPicker: View {
    @Binding var catchUp: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("If Dashy is closed or the Mac is asleep at the scheduled time").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ChoiceChip(text: "Run when Dashy opens", on: catchUp) { catchUp = true }
                ChoiceChip(text: "Skip it", on: !catchUp) { catchUp = false }
            }
            Text(catchUp ? "Missed runs become one run when Dashy next opens, however late."
                         : "Wait for the next run. Dashy still starts it if it opens within 5 minutes.")
                .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
        }
    }
}

/// The Repeat controls shared by the New Agent sheet and the schedule editor.
struct ScheduleFields: View {
    @Binding var draft: ScheduleDraft
    var allowOnce = true

    private static let dayLetters = ["S", "M", "T", "W", "T", "F", "S"]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(ScheduleDraft.Repeat.allCases.filter { allowOnce || $0 != .once }) { r in
                    ChoiceChip(text: r.rawValue, on: draft.repeatKind == r) { draft.repeatKind = r }
                }
            }
            if draft.repeatKind == .daily || draft.repeatKind == .weekdays || draft.repeatKind == .custom {
                HStack(spacing: 8) {
                    Text("At").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                    FieldBox(prompt: "09:00", text: $draft.time, mono: true, width: 70)
                    if draft.repeatKind == .custom {
                        HStack(spacing: 3) {
                            ForEach(Array(Self.dayLetters.enumerated()), id: \.offset) { i, l in
                                let on = draft.days.contains(i)
                                Button { if on { draft.days.remove(i) } else { draft.days.insert(i) } } label: {
                                    Text(l).font(Typo.ui(size: 11, weight: on ? .semibold : .regular))
                                        .frame(width: 24, height: 24)
                                        .foregroundStyle(on ? Color.white : .primary)
                                        .background(on ? Color.accentColor : Color.clear, in: Circle())
                                        .overlay(Circle().strokeBorder(on ? Color.accentColor : Palette.line))
                                }
                                .buttonStyle(.plain)
                                .help(Calendar.current.weekdaySymbols[i])
                            }
                        }
                    }
                }
            }
            if draft.repeatKind == .custom {
                HStack(spacing: 8) {
                    Text("or").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                    FieldBox(prompt: "every 30m, or a cron expression like 0 9 * * 1-5", text: $draft.advanced, mono: true)
                }
            }
            if draft.repeatKind != .once {
                if let p = draft.problem {
                    Text(p).font(Typo.ui(size: 11.5)).foregroundStyle(Palette.error)
                } else if let n = draft.nextRun() {
                    Text("Next run \(n.formatted(date: .abbreviated, time: .shortened))").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                }
                MissedPicker(catchUp: $draft.catchUp).padding(.top, 2)
            }
        }
    }
}

extension ScheduleEvent.Outcome {
    var color: Color {
        switch self {
        case .done: return Palette.work
        case .error: return Palette.error
        case .needsYou: return Palette.need
        case .stopped: return Palette.idle
        case .budget: return Palette.need
        }
    }
}

extension ScheduleEvent {
    /// "Done · 4m 12s · $0.32 · asked you once", for a run's bar and row.
    var outcomeSummary: String? {
        guard let o = outcome else { return nil }
        var parts = [o.label]
        if let d = duration { parts.append(Format.runDuration(d)) }
        if let c = cost { parts.append(Format.cost(c)) }
        if askedYou == true, o != .needsYou { parts.append("asked you") }
        return parts.joined(separator: " · ")
    }
}

extension Format {
    /// "42s", "4m 12s", "1h 5m".
    static func runDuration(_ t: TimeInterval) -> String {
        let s = Int(t.rounded())
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \((s % 3600) / 60)m"
    }
}

/// Bars for a schedule's recent runs, coloured by how each ended: green done, red error, orange needed you,
/// grey stopped or skipped, red failed to start, blue still running. Height is the run's cost against the
/// dearest shown. A finished run is drawn from the outcome written onto its event, so it still says how it
/// went once archived; old events from before outcomes were recorded keep the flat green half bar.
struct ScheduleHealth: View {
    let schedule: Schedule
    @Environment(AppModel.self) private var model

    private struct Bar: Identifiable {
        var id: String
        var color: Color
        var height: CGFloat
        var help: String
    }

    private var bars: [Bar] {
        let store = model.store
        let recent = schedule.events.suffix(14)
        let costs = recent.compactMap { store.agent($0.agentId)?.cost ?? $0.cost }
        let top = max(costs.max() ?? 0, 0.01)
        func height(_ cost: Double) -> CGFloat { 0.35 + 0.65 * CGFloat(min(cost / top, 1)) }
        return recent.map { e in
            let when = e.date.formatted(date: .abbreviated, time: .shortened)
            switch e.kind {
            case .skipped: return Bar(id: e.id, color: Palette.idle.opacity(0.6), height: 0.3, help: "\(when) · skipped: \(e.note ?? "")")
            case .failed: return Bar(id: e.id, color: Palette.error, height: 0.9, help: "\(when) · failed to start: \(e.note ?? "")")
            case .started:
                if let a = store.agent(e.agentId) {
                    let h = height(a.cost)
                    let help = "\(when) · " + (e.outcomeSummary.map { a.isWorking ? "\(a.state.label) · last turn \($0)" : $0 }
                        ?? "\(a.state.label) · \(Format.cost(a.cost))")
                    switch a.state {
                    case .error: return Bar(id: e.id, color: Palette.error, height: h, help: help)
                    case .working, .connecting, .needsYou: return Bar(id: e.id, color: Color.accentColor, height: h, help: help)
                    default: return Bar(id: e.id, color: e.outcome?.color ?? Palette.work, height: h, help: help)
                    }
                }
                guard let o = e.outcome else { return Bar(id: e.id, color: Palette.work, height: 0.5, help: "\(when) · started") }
                return Bar(id: e.id, color: o.color, height: e.cost.map(height) ?? 0.35, help: "\(when) · \(e.outcomeSummary ?? o.label)")
            }
        }
    }

    var body: some View {
        let list = bars
        HStack(alignment: .bottom, spacing: 2.5) {
            if list.isEmpty {
                Text("No runs yet").font(Typo.ui(size: 11.5)).foregroundStyle(.tertiary)
            }
            ForEach(list) { b in
                RoundedRectangle(cornerRadius: 1.5).fill(b.color).frame(width: 9, height: max(4, 26 * b.height))
                    .help(b.help)
            }
        }
        .frame(height: 26 * max(1, FontSettings.shared.scale), alignment: .bottomLeading)
    }
}

extension AgentStore {
    func scheduleSummary(_ s: Schedule) -> String {
        let runs = self.runs(of: s.id)
        let failed = s.events.filter { $0.kind == .failed }.count
        let skipped = s.events.filter { $0.kind == .skipped }.count
        var parts = ["\(runs.count) run\(runs.count == 1 ? "" : "s")"]
        if failed > 0 { parts.append("\(failed) failed") }
        if skipped > 0 { parts.append("\(skipped) skipped") }
        parts.append(Format.cost(runs.reduce(0) { $0 + $1.cost }))
        return parts.joined(separator: " · ")
    }
}

/// A schedule in the Schedules view.
struct ScheduleCard: View {
    let schedule: Schedule
    var selected: Bool
    @Environment(AppModel.self) private var model
    @ViewState private var hovering = false
    @ViewState private var confirmDelete = false

    /// Name, prompt and repeat are being edited on the card (✎, double-click or E). A click on the card then
    /// belongs to the editor, not the grid.
    private var editing: Bool { model.editingScheduleId == schedule.id }

    var body: some View {
        let store = model.store
        Group {
            if editing {
                ScheduleCardEditor(schedule: schedule)
            } else {
                summary(store)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(height: 190 * max(1, FontSettings.shared.scale))
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected || editing ? Color.accentColor : Palette.line, lineWidth: selected || editing ? 1.5 : 1))
        .opacity(schedule.enabled || editing ? 1 : 0.65)
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Run Now") { Task { await store.runSchedule(schedule.id, force: true) } }
            Button("Edit on card") { model.selectedScheduleId = schedule.id; model.editingScheduleId = schedule.id }
            Button(schedule.enabled ? "Pause" : "Resume") { model.setScheduleEnabled(schedule.id, !schedule.enabled) }
            Divider()
            Button("Delete…") { confirmDelete = true }
        }
        // A menu item can't be pressed twice like the pane's Delete, so it asks the way the notes' delete does.
        .confirmationDialog("Delete the schedule “\(schedule.name)”?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                store.schedules.removeAll { $0.id == schedule.id }
                if model.selectedScheduleId == schedule.id { model.selectedScheduleId = nil }
            }
        } message: { Text("Its past runs stay as agents.") }
    }

    private func summary(_ store: AgentStore) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "clock").foregroundStyle(Color.accentColor)
                Text(schedule.name).font(Typo.ui(size: 13, weight: .semibold)).lineLimit(1)
                Pill(text: schedule.spec, style: .mono)
                Spacer()
                if !schedule.enabled { Pill(text: "Paused", style: .need, systemImage: "pause.fill") }
                if hovering {
                    Button { model.selectedScheduleId = schedule.id; model.editingScheduleId = schedule.id } label: {
                        Image(systemName: "pencil").font(Typo.ui(size: 11, weight: .medium)).foregroundStyle(Color.accentColor) // icon-ok: carded hover action
                            .frame(width: 22, height: 22)
                            .background(Palette.card, in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line))
                    }
                    .buttonStyle(.plain)
                    .help("Edit the name, prompt and repeat here (E). The pane has every setting.")
                }
            }
            Text("\(URL(fileURLWithPath: schedule.projectPath).lastPathComponent) · \(providerPart(schedule, model.store.settings))\(schedule.model ?? "default model")"
                + (schedule.nextRun().map { " · next \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""))
                .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(1).padding(.top, -4)
            Text(schedule.prompt).font(Typo.ui(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            Spacer(minLength: 0)
            ScheduleHealth(schedule: schedule)
            HStack(spacing: 8) {
                Text(store.scheduleSummary(schedule)).font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("Run now") { Task { await store.runSchedule(schedule.id, force: true) } }.buttonStyle(.dashy).controlSize(.small)
            }
        }
    }
}

/// The dashed "new schedule" card at the end of the Schedules grid.
struct NewScheduleCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            model.newAgentRepeats = true
            model.showNewAgent = true
        } label: {
            VStack(spacing: 6) {
                Image(systemName: "plus").font(Typo.ui(size: 18))
                Text("New schedule").font(Typo.ui(size: 12.5))
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .frame(height: 190 * max(1, FontSettings.shared.scale))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }
}

/// The right pane for a selected schedule: health, actions, settings and every run.
struct ScheduleDetailPane: View {
    let scheduleId: UUID
    var openRun: (UUID) -> Void
    @Environment(AppModel.self) private var model
    @ViewState private var confirmDelete = false
    /// An archived run whose transcript is open in place of the schedule.
    @ViewState private var viewedRun: AgentRecord?

    private struct Row: Identifiable {
        var id: String
        var date: Date
        var kind: String
        var title: String
        var detail: String
        var cost: Double?
        var agent: UUID?
        /// An archived run: opens its transcript here, the way the Archived tab shows it.
        var archived: AgentRecord?
        var color: Color
    }

    var body: some View {
        let store = model.store
        if let s = store.schedules.first(where: { $0.id == scheduleId }),
           let r = viewedRun, store.archived.contains(where: { $0.id == r.id })
        {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Button { viewedRun = nil } label: {
                        HStack(spacing: 4) { Image(systemName: "chevron.left"); Text(s.name).lineLimit(1) }
                            .font(Typo.ui(size: 12))
                    }
                    .buttonStyle(.dashyBorderless).controlSize(.small).help("Back to the schedule")
                    Spacer()
                }
                .padding(.horizontal, 14).padding(.vertical, 6)
                Divider()
                ArchivedTranscriptPane(record: r).id(r.id)
            }
        } else if let s = store.schedules.first(where: { $0.id == scheduleId }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "clock").foregroundStyle(Color.accentColor)
                        Text(s.name).font(Typo.ui(size: 14, weight: .semibold)).lineLimit(1)
                        Pill(text: s.spec, style: .mono)
                        Spacer()
                        Text("Enabled").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                        SwitchControl(isOn: Binding(get: { s.enabled }, set: { model.setScheduleEnabled(s.id, $0) }))
                            .help(s.enabled ? "Pause this schedule" : "Resume this schedule")
                    }
                    Text(headline(s)).font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                    if !s.enabled {
                        let auto = s.lastResult?.hasSuffix("in a row)") == true
                        ScheduleNote(text: auto ? "Paused itself after \(AgentStore.schedulePauseAfter) failed runs in a row (\(s.lastResult ?? "")). Fix it, then resume."
                                                : "Paused. No runs until it is resumed. You can still edit it.", tint: Palette.need) {
                            Button("Resume") { model.setScheduleEnabled(s.id, true) }.buttonStyle(.dashy).controlSize(.small)
                        }
                    }
                    if let run = runningRun(s) {
                        ScheduleNote(text: "Running now. Edits apply from the next run; this one keeps its prompt and project.", tint: Color.accentColor) {
                            Button("Open run") { openRun(run) }.buttonStyle(.dashy).controlSize(.small)
                        }
                    }
                    ScheduleSettings(scheduleId: s.id)
                    HStack(spacing: 6) {
                        Button(runningRun(s) == nil ? "Run now" : "Run another") { Task { await store.runSchedule(s.id, force: true) } }
                            .buttonStyle(.dashyProminent).controlSize(.small)
                        Button(confirmDelete ? "Delete schedule?" : "Delete") {
                            if confirmDelete {
                                store.schedules.removeAll { $0.id == s.id }
                                model.selectedScheduleId = nil
                            } else {
                                confirmDelete = true
                                Task { try? await Task.sleep(for: .seconds(3)); confirmDelete = false }
                            }
                        }
                        .buttonStyle(.dashy).controlSize(.small)
                        .foregroundStyle(confirmDelete ? Palette.error : Color.secondary)
                        .help("Removes the schedule. Its past runs stay as agents.")
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        ScheduleHealth(schedule: s)
                        Text(store.scheduleSummary(s)).font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                    }
                    SectionHeader("Runs")
                    let rows = runRows(s)
                    if rows.isEmpty { Text("No runs yet").font(Typo.ui(size: 12)).foregroundStyle(.tertiary) }
                    VStack(spacing: 0) {
                        ForEach(rows) { r in
                            Button {
                                if let a = r.agent { openRun(a) } else if let rec = r.archived { viewedRun = rec }
                            } label: {
                                HStack(spacing: 8) {
                                    Circle().fill(r.color).frame(width: 7, height: 7)
                                    Text(r.title).font(Typo.ui(size: 12)).lineLimit(1)
                                    Text(r.detail).font(Typo.ui(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                                    Spacer(minLength: 4)
                                    if let c = r.cost { Text(Format.cost(c)).font(Typo.ui(size: 11)).foregroundStyle(.tertiary) }
                                }
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .allowsHitTesting(r.agent != nil || r.archived != nil)
                            .help(r.archived != nil ? "Read this archived run's transcript" : "")
                            Divider()
                        }
                    }
                }
                .padding(14)
            }
        } else {
            Text("This schedule was removed").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The agent of a run that is going right now, if any.
    private func runningRun(_ s: Schedule) -> UUID? {
        model.store.runs(of: s.id).first { r in
            guard let a = model.store.agent(r.id) else { return false }
            return a.state == .working || a.state == .connecting || a.state == .needsYou
        }?.id
    }

    private func headline(_ s: Schedule) -> String {
        var parts = [Format.tildify(s.projectPath), providerPart(s, model.store.settings) + (s.model ?? "default model")]
        if let n = s.nextRun() { parts.append("next \(n.formatted(date: .abbreviated, time: .shortened))") } else if !s.enabled { parts.append("paused") }
        return parts.joined(separator: " · ")
    }

    /// Active and archived runs, plus skipped and failed attempts, newest first.
    private func runRows(_ s: Schedule) -> [Row] {
        let store = model.store
        let started = Dictionary(s.events.filter { $0.kind == .started }.compactMap { e in e.agentId.map { ($0, e) } },
                                 uniquingKeysWith: { _, b in b })
        var rows = store.runs(of: s.id).map { r -> Row in
            let live = store.agent(r.id)
            let event = started[r.id]
            // An archived run says how it ended when that was recorded.
            let color = live.map { $0.state.color } ?? event?.outcome?.color ?? Palette.idle
            var detail = r.state
            if live == nil, let e = event, let o = e.outcome {
                detail = ["archived", o.label.lowercased(), e.duration.map(Format.runDuration)].compactMap { $0 }.joined(separator: " · ")
            }
            return Row(id: r.id.uuidString, date: r.startedAt, kind: "run", title: r.startedAt.formatted(date: .abbreviated, time: .shortened),
                       detail: detail, cost: r.cost, agent: live == nil ? nil : r.id,
                       archived: live == nil ? store.archived.first { $0.id == r.id } : nil, color: color)
        }
        for e in s.events where e.kind != .started {
            rows.append(Row(id: e.id, date: e.date, kind: e.kind.rawValue, title: e.date.formatted(date: .abbreviated, time: .shortened),
                            detail: "\(e.kind.rawValue): \(e.note ?? "")", cost: nil, agent: nil, archived: nil,
                            color: e.kind == .failed ? Palette.error : Palette.idle.opacity(0.6)))
        }
        return rows.sorted { $0.date > $1.date }
    }
}

/// A chip on a run's card that names its schedule and opens it.
struct ScheduleChip: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        if let id = agent.record.scheduleId, let name = model.store.scheduleName(id),
           !agent.title.lowercased().contains(name.lowercased())
        {
            Button { model.showSchedule(id) } label: {
                HStack(spacing: 3) {
                    Image(systemName: "clock")
                    Text(name).lineLimit(1)
                }
                .font(Typo.ui(size: 10.5))
                .padding(.horizontal, 7).padding(.vertical, 1)
                .foregroundStyle(Color.accentColor)
                .background(Palette.accentSoft, in: Capsule())
            }
            .buttonStyle(.plain)
            .help("Open the schedule “\(name)”")
        }
    }
}

extension AppModel {
    func setScheduleEnabled(_ id: UUID, _ on: Bool) {
        store.updateSchedule(id, ScheduleEdit(enabled: on))
    }
}

/// A small on/off switch drawn in SwiftUI, so it follows the app's look rather than the native toggle.
struct SwitchControl: View {
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? Color.accentColor : Palette.line).frame(width: 28, height: 16)
                Circle().fill(.white).frame(width: 12, height: 12).padding(.horizontal, 2).shadow(color: .black.opacity(0.2), radius: 1)
            }
            .animation(.easeOut(duration: 0.12), value: isOn)
        }
        .buttonStyle(.plain)
    }
}

/// "OpenCode · " before the model of a schedule that isn't on Claude, or once there is more than one agent to tell apart.
private func providerPart(_ s: Schedule, _ settings: AppSettings) -> String {
    guard settings.hasMultipleProviders || s.providerID != .claude else { return "" }
    return (settings.provider(s.providerID)?.name ?? s.providerID.rawValue) + " · "
}
