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

/// Bars for a schedule's recent runs: green done, red failed, grey skipped, blue still running.
struct ScheduleHealth: View {
    let schedule: Schedule
    @Environment(AppModel.self) private var model

    private struct Bar: Identifiable {
        var id: String
        var color: Color
        var height: CGFloat
    }

    private var bars: [Bar] {
        let store = model.store
        let recent = schedule.events.suffix(14)
        let costs = recent.compactMap { store.agent($0.agentId)?.cost }
        let top = max(costs.max() ?? 0, 0.01)
        return recent.map { e in
            switch e.kind {
            case .skipped: return Bar(id: e.id, color: Palette.idle.opacity(0.6), height: 0.3)
            case .failed: return Bar(id: e.id, color: Palette.error, height: 0.9)
            case .started:
                guard let a = store.agent(e.agentId) else { return Bar(id: e.id, color: Palette.work, height: 0.5) }
                let h = 0.35 + 0.65 * CGFloat(min(a.cost / top, 1))
                switch a.state {
                case .error: return Bar(id: e.id, color: Palette.error, height: h)
                case .working, .connecting, .needsYou: return Bar(id: e.id, color: Color.accentColor, height: h)
                default: return Bar(id: e.id, color: Palette.work, height: h)
                }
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

    var body: some View {
        let store = model.store
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "clock").foregroundStyle(Color.accentColor)
                Text(schedule.name).font(Typo.ui(size: 13, weight: .semibold)).lineLimit(1)
                Pill(text: schedule.spec, style: .mono)
                Spacer()
                if !schedule.enabled { Pill(text: "Paused", style: .need, systemImage: "pause.fill") }
            }
            Text("\(URL(fileURLWithPath: schedule.projectPath).lastPathComponent) · \(schedule.model ?? "default model")"
                + (schedule.nextRun().map { " · next \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""))
                .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(1).padding(.top, -4)
            Text(schedule.prompt).font(Typo.ui(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            Spacer(minLength: 0)
            ScheduleHealth(schedule: schedule)
            HStack(spacing: 8) {
                Text(store.scheduleSummary(schedule)).font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("Plan") { Task { await store.runSchedule(schedule.id, force: true, modeOverride: "plan") } }.buttonStyle(.dashy).controlSize(.small)
                    .help("Run once in plan mode, whatever the schedule's mode")
                Button("Run now") { Task { await store.runSchedule(schedule.id, force: true) } }.buttonStyle(.dashy).controlSize(.small)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(height: 190 * max(1, FontSettings.shared.scale))
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? Color.accentColor : Palette.line, lineWidth: selected ? 1.5 : 1))
        .opacity(schedule.enabled ? 1 : 0.65)
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .contextMenu {
            Button("Run Now") { Task { await store.runSchedule(schedule.id, force: true) } }
            Button("Plan First") { Task { await store.runSchedule(schedule.id, force: true, modeOverride: "plan") } }
            Button("Edit…") { model.editingScheduleId = schedule.id }
            Button(schedule.enabled ? "Pause" : "Resume") { model.setScheduleEnabled(schedule.id, !schedule.enabled) }
            Divider()
            Button("Delete") { store.schedules.removeAll { $0.id == schedule.id } }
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

    private struct Row: Identifiable {
        var id: String
        var date: Date
        var kind: String
        var title: String
        var detail: String
        var cost: Double?
        var agent: UUID?
        var color: Color
    }

    var body: some View {
        let store = model.store
        if let s = store.schedules.first(where: { $0.id == scheduleId }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "clock").foregroundStyle(Color.accentColor)
                        Text(s.name).font(Typo.ui(size: 14, weight: .semibold)).lineLimit(1)
                        Pill(text: s.spec, style: .mono)
                        if !s.enabled { Pill(text: "Paused", style: .need, systemImage: "pause.fill") }
                        Spacer()
                    }
                    Text(headline(s)).font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Button("Run now") { Task { await store.runSchedule(s.id, force: true) } }.buttonStyle(.dashyProminent).controlSize(.small)
                        Button("Plan") { Task { await store.runSchedule(s.id, force: true, modeOverride: "plan") } }.buttonStyle(.dashy).controlSize(.small)
                            .help("Run once in plan mode, whatever the schedule's mode")
                        Button("Edit") { model.editingScheduleId = s.id }.buttonStyle(.dashy).controlSize(.small)
                        Button(s.enabled ? "Pause" : "Resume") { model.setScheduleEnabled(s.id, !s.enabled) }.buttonStyle(.dashy).controlSize(.small)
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
                    MissedPicker(catchUp: Binding(get: { s.catchUp }, set: { model.setScheduleCatchUp(s.id, $0) }))
                    Text(s.prompt).font(Typo.ui(size: 12)).foregroundStyle(.secondary).padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.subtle.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                    SectionHeader("Runs")
                    let rows = runRows(s)
                    if rows.isEmpty { Text("No runs yet").font(Typo.ui(size: 12)).foregroundStyle(.tertiary) }
                    VStack(spacing: 0) {
                        ForEach(rows) { r in
                            Button { if let a = r.agent { openRun(a) } } label: {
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
                            .allowsHitTesting(r.agent != nil)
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

    private func headline(_ s: Schedule) -> String {
        var parts = [Format.tildify(s.projectPath), s.model ?? "default model"]
        if let n = s.nextRun() { parts.append("next \(n.formatted(date: .abbreviated, time: .shortened))") } else if !s.enabled { parts.append("paused") }
        return parts.joined(separator: " · ")
    }

    /// Active and archived runs, plus skipped and failed attempts, newest first.
    private func runRows(_ s: Schedule) -> [Row] {
        let store = model.store
        var rows = store.runs(of: s.id).map { r -> Row in
            let live = store.agent(r.id)
            let color = live.map { $0.state.color } ?? Palette.idle
            return Row(id: r.id.uuidString, date: r.startedAt, kind: "run", title: r.startedAt.formatted(date: .abbreviated, time: .shortened),
                       detail: r.state, cost: r.cost, agent: live == nil ? nil : r.id, color: color)
        }
        for e in s.events where e.kind != .started {
            rows.append(Row(id: e.id, date: e.date, kind: e.kind.rawValue, title: e.date.formatted(date: .abbreviated, time: .shortened),
                            detail: "\(e.kind.rawValue): \(e.note ?? "")", cost: nil, agent: nil,
                            color: e.kind == .failed ? Palette.error : Palette.idle.opacity(0.6)))
        }
        return rows.sorted { $0.date > $1.date }
    }
}

/// Edit a schedule's name, prompt, timing and agent settings. The project stays as created.
struct ScheduleEditorSheet: View {
    let scheduleId: UUID
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @ViewState private var name = ""
    @ViewState private var prompt = ""
    @ViewState private var draft = ScheduleDraft()
    @ViewState private var loaded = false
    @ViewState private var isolation: Isolation = .sameDirectory
    @ViewState private var mode = "default"
    @ViewState private var modelId = "default"
    @ViewState private var effort = "default"

    /// "default" here means no override, so the schedule follows the project's default mode.
    static let modes: [(String, String)] = [("default", "Default")] + NewAgentSheet.modes.filter { $0.0 != "default" }

    private func chip(_ text: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(Typo.ui(size: 12, weight: on ? .medium : .regular))
                .padding(.horizontal, 10).padding(.vertical, 4)
                .foregroundStyle(on ? Color.accentColor : .primary)
                .background(on ? Color.accentColor.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(on ? Color.accentColor : Palette.line))
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Edit schedule").font(Typo.ui(size: 15, weight: .semibold)).padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 10)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 12) {
                GridRow {
                    label("Name")
                    FieldBox(prompt: "name", text: $name)
                }
                GridRow {
                    label("Prompt")
                    TextEditor(text: $prompt)
                        .scrollContentBackground(.hidden)
                        .font(Typo.ui(size: 12.5))
                        .frame(height: 90)
                        .padding(4)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line))
                }
                GridRow {
                    label("Repeat")
                    ScheduleFields(draft: $draft, allowOnce: false)
                }
                GridRow {
                    label("Isolation")
                    HStack(spacing: 6) {
                        ForEach(Isolation.allCases) { iso in chip(iso.label, on: isolation == iso) { isolation = iso } }
                    }
                }
                GridRow {
                    label("Mode")
                    HStack(spacing: 6) {
                        ForEach(Self.modes, id: \.0) { m in chip(m.1, on: mode == m.0) { mode = m.0 } }
                    }
                }
                GridRow {
                    label("Model")
                    HStack(spacing: 6) {
                        ForEach(NewAgentSheet.models, id: \.0) { m in chip(m.1, on: modelId == m.0) { modelId = m.0 } }
                        Menu {
                            ForEach(NewAgentSheet.efforts, id: \.self) { e in Button(e) { effort = e } }
                        } label: {
                            Text("effort: \(effort) ▾").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                        }
                        .menuStyle(.button).buttonStyle(.plain).fixedSize()
                    }
                }
            }
            .padding(.horizontal, 18).padding(.bottom, 12)
            Divider()
            HStack {
                if let s = model.store.schedules.first(where: { $0.id == scheduleId }) {
                    Text(Format.tildify(s.projectPath))
                        .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.buttonStyle(.dashyProminent).keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSave)
            }
            .padding(.horizontal, 18).padding(.vertical, 10)
        }
        .frame(width: 620)
        .onAppear(perform: load)
    }

    private func label(_ s: String) -> some View {
        Text(s).font(Typo.ui(size: 12)).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && draft.spec != nil && draft.problem == nil
    }

    private func load() {
        guard !loaded, let s = model.store.schedules.first(where: { $0.id == scheduleId }) else { return }
        loaded = true
        name = s.name
        prompt = s.prompt
        draft = ScheduleDraft(spec: s.spec, catchUp: s.catchUp)
        isolation = s.isolation
        mode = s.mode ?? "default"
        modelId = s.model ?? "default"
        effort = s.effort ?? "default"
    }

    private func save() {
        guard let i = model.store.schedules.firstIndex(where: { $0.id == scheduleId }), let spec = draft.spec else { return }
        let taken = Set(model.store.schedules.filter { $0.id != scheduleId }.map { $0.name.lowercased() })
        var n = name.trimmingCharacters(in: .whitespaces)
        let base = n
        var k = 2
        while taken.contains(n.lowercased()) { n = "\(base)-\(k)"; k += 1 }
        model.store.schedules[i].name = n
        model.store.schedules[i].prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        model.store.schedules[i].spec = spec
        model.store.schedules[i].catchUp = draft.catchUp
        model.store.schedules[i].isolation = isolation
        model.store.schedules[i].mode = mode == "default" ? nil : mode
        model.store.schedules[i].model = modelId == "default" ? nil : modelId
        model.store.schedules[i].effort = effort == "default" ? nil : effort
        // A new time counts from now, so editing doesn't replay what was due before.
        model.store.schedules[i].cursor = Date()
        dismiss()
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
        guard let i = store.schedules.firstIndex(where: { $0.id == id }) else { return }
        store.schedules[i].enabled = on
        // Resuming doesn't replay what was due while it was paused.
        if on { store.schedules[i].cursor = Date() }
    }

    func setScheduleCatchUp(_ id: UUID, _ on: Bool) {
        guard let i = store.schedules.firstIndex(where: { $0.id == id }) else { return }
        store.schedules[i].catchUp = on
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
