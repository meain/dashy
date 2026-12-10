import AppKit
import DashyCore
import SwiftUI

/// A one-line note in the schedule pane (paused, running now), with an optional action on the right.
struct ScheduleNote<Action: View>: View {
    let text: String
    var tint: Color
    @ViewBuilder var action: () -> Action

    var body: some View {
        HStack(spacing: 8) {
            Text(text).font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            action()
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(tint.opacity(0.35)))
    }
}

/// Every setting of a schedule, always editable in the pane. Chips and menus save at once; text (name,
/// prompt, repeat) saves half a second after you stop typing and when the prompt loses focus. A value that
/// doesn't parse or doesn't exist is never saved, so the schedule keeps its last good one. After a save,
/// "Undo" puts the previous values back for a few seconds. Esc in the prompt restores what it had on focus.
struct ScheduleSettings: View {
    let scheduleId: UUID
    @Environment(AppModel.self) private var model
    @ViewState private var name = ""
    @ViewState private var prompt = ""
    @ViewState private var draft = ScheduleDraft()
    @ViewState private var projectPath = ""
    @ViewState private var isolation: Isolation = .sameDirectory
    @ViewState private var mode = "default"
    @ViewState private var modelId = "default"
    @ViewState private var effort = "default"
    @ViewState private var runUSD = ""
    @ViewState private var runMinutes = ""
    @ViewState private var vcs: VCSKind?
    @ViewState private var height: CGFloat = 22
    @ViewState private var loaded = false
    @ViewState private var saveTask: Task<Void, Never>?
    @ViewState private var undo: Schedule?
    @ViewState private var undoTask: Task<Void, Never>?
    /// The prompt when it got focus, for Esc.
    @ViewState private var promptOriginal = ""

    /// "default" means no override, so the schedule follows the project's default mode.
    static let modes: [(String, String)] = [("default", "Default")] + NewAgentSheet.modes.filter { $0.0 != "default" }

    /// A schedule is pinned to the provider it was made with, so its choices are that provider's lists.
    private var pid: ProviderID { schedule?.providerID ?? .claude }
    private var modelChoices: [(String, String)] { pid == .claude ? NewAgentSheet.models : AgentOptions.shared.list(.model, for: pid).map { ($0.value, $0.name) } }
    private var modeChoices: [(String, String)] {
        pid == .claude ? Self.modes : [("default", "Default")] + AgentOptions.shared.list(.mode, for: pid).map { ($0.value, $0.name) }.filter { $0.0 != "default" }
    }
    private var effortChoices: [String] { AgentOptions.shared.values(.effort, for: pid) }

    private var schedule: Schedule? { model.store.schedules.first { $0.id == scheduleId } }

    private func available(_ iso: Isolation) -> Bool {
        switch iso {
        case .sameDirectory: return true
        case .jjWorkspace: return vcs == .jj
        case .gitWorktree: return vcs == .git
        }
    }

    private var projects: [String] {
        var seen = Set<String>()
        return ([projectPath] + model.store.recentProjects).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private func label(_ s: String) -> some View {
        Text(s.uppercased()).font(Typo.ui(size: 10.5, weight: .semibold)).foregroundStyle(.tertiary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            label("Name")
            FieldBox(prompt: "name", text: $name)
            HStack {
                label("Prompt")
                Spacer()
                if prompt != (schedule?.prompt ?? prompt) {
                    Text("not saved yet").font(Typo.ui(size: 10.5)).foregroundStyle(Palette.need)
                }
            }
            ComposerTextView(text: $prompt, height: $height, placeholder: "Prompt", focusToken: 0,
                             onSubmit: { _ in commit() },
                             onEscape: { revertPrompt(); return true },
                             onFocusChange: { focused in
                                 if focused { promptOriginal = prompt } else { commit() }
                             },
                             fontSize: 12.5, returnInsertsNewline: true)
                .frame(height: min(220 * FontSettings.shared.scale, max(64 * FontSettings.shared.scale, height)))
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line))
            label("Repeat")
            ScheduleFields(draft: $draft, allowOnce: false)
            if let problem = draft.problem, let s = schedule {
                HStack(spacing: 8) {
                    Text("Not saved (\(problem)). Still running on \(s.spec).")
                        .font(Typo.ui(size: 11.5)).foregroundStyle(Palette.error)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Back to \(s.spec)") { draft = ScheduleDraft(spec: s.spec, catchUp: draft.catchUp) }
                        .buttonStyle(.dashy).controlSize(.small)
                }
            }
            label("Project")
            HStack(spacing: 8) {
                Menu {
                    ForEach(projects, id: \.self) { p in
                        Button { projectPath = p } label: {
                            if p == projectPath { Label(Format.tildify(p), systemImage: "checkmark") } else { Text(Format.tildify(p)) }
                        }
                    }
                    Divider()
                    Button("Choose folder…") { chooseFolder() }
                } label: {
                    Pill(text: Format.tildify(projectPath), style: .plain, trailingImage: "chevron.down")
                }
                .menuStyle(.button).buttonStyle(.plain).fixedSize()
                Text("Next run onwards. Runs already going keep the old one.").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
            }
            label("Isolation")
            FlowRow(spacing: 6) {
                ForEach(Isolation.allCases) { iso in
                    ChoiceChip(text: iso.label, on: isolation == iso, disabled: !available(iso)) { isolation = iso }
                        .help(available(iso) ? "" : "This folder isn't a \(iso == .jjWorkspace ? "jj" : "git") repository")
                }
            }
            label("Agent")
            FlowRow(spacing: 6) {
                ForEach(modelChoices, id: \.0) { m in ChoiceChip(text: m.1, on: modelId == m.0) { modelId = m.0 } }
            }
            FlowRow(spacing: 6) {
                if modeChoices.count > 1 { ForEach(modeChoices, id: \.0) { m in ChoiceChip(text: m.1, on: mode == m.0) { mode = m.0 } } }
                if effortChoices.count > 1 {
                    Menu {
                        ForEach(effortChoices, id: \.self) { e in Button(e.capitalized) { effort = e } }
                    } label: {
                        Pill(text: "Effort: " + effort.capitalized, style: .plain, trailingImage: "chevron.down")
                    }
                    .menuStyle(.button).buttonStyle(.plain).fixedSize()
                }
            }
            label("Budget per run")
            HStack(spacing: 8) {
                Text("Stop at $").font(Typo.ui(size: 12))
                FieldBox(prompt: "none", text: $runUSD, mono: true, width: 70)
                Text("or after").font(Typo.ui(size: 12))
                FieldBox(prompt: "none", text: $runMinutes, mono: true, width: 60)
                Text("min of work").font(Typo.ui(size: 12))
            }
            Text("Each run starts with these caps and stops when it reaches either. A stopped run is not a failure.")
                .font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
            if undo != nil {
                HStack(spacing: 8) {
                    Text("Saved").font(Typo.ui(size: 11.5)).foregroundStyle(Palette.work)
                    Button("Undo") { undoLast() }.buttonStyle(.dashy).controlSize(.small)
                }
            }
        }
        .onAppear { if !loaded { load() } }
        .onChange(of: model.editingScheduleId) { _, _ in load() }
        .onChange(of: name) { typed() }
        .onChange(of: prompt) { typed() }
        .onChange(of: draft) { typed() }
        .onChange(of: runUSD) { typed() }
        .onChange(of: runMinutes) { typed() }
        .onChange(of: projectPath) {
            vcs = VCSDetector.kind(projectPath)
            if !available(isolation) { isolation = .sameDirectory }
            commit()
        }
        .onChange(of: isolation) { commit() }
        .onChange(of: mode) { commit() }
        .onChange(of: modelId) { commit() }
        .onChange(of: effort) { commit() }
        .onDisappear { commit() }
    }

    private func load() {
        saveTask?.cancel()
        guard let s = schedule else { return }
        name = s.name
        prompt = s.prompt
        draft = ScheduleDraft(spec: s.spec, catchUp: s.catchUp)
        projectPath = s.projectPath
        isolation = s.isolation
        mode = s.mode ?? "default"
        modelId = s.model ?? "default"
        effort = s.effort ?? "default"
        runUSD = s.runBudgetUSD.map { $0 == $0.rounded() ? String(Int($0)) : String(format: "%.2f", $0) } ?? ""
        runMinutes = s.runBudgetMinutes.map(String.init) ?? ""
        vcs = VCSDetector.kind(s.projectPath)
        loaded = true
    }

    /// Text changed: save once typing has paused.
    private func typed() {
        guard loaded else { return }
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { commit() }
        }
    }

    private func commit() {
        saveTask?.cancel()
        guard loaded, let before = schedule else { return }
        var edit = ScheduleEdit(name: name, prompt: prompt, projectPath: projectPath, isolation: isolation,
                                model: modelId, mode: mode, effort: effort, catchUp: draft.catchUp)
        if draft.problem == nil { edit.spec = draft.spec }
        // Blank clears a cap (0); something that isn't a positive number keeps what is saved.
        edit.runBudgetUSD = runUSD.trimmingCharacters(in: .whitespaces).isEmpty ? 0 : Double(runUSD.trimmingCharacters(in: .whitespaces))
        edit.runBudgetMinutes = runMinutes.trimmingCharacters(in: .whitespaces).isEmpty ? 0 : Int(runMinutes.trimmingCharacters(in: .whitespaces))
        model.store.updateSchedule(scheduleId, edit)
        guard let after = schedule, after != before else { return }
        undo = before
        undoTask?.cancel()
        undoTask = Task {
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { undo = nil }
        }
    }

    private func undoLast() {
        guard let u = undo else { return }
        model.store.updateSchedule(scheduleId, ScheduleEdit(
            name: u.name, prompt: u.prompt, spec: u.spec, projectPath: u.projectPath, isolation: u.isolation,
            model: u.model ?? "default", mode: u.mode ?? "default", effort: u.effort ?? "default", catchUp: u.catchUp,
            runBudgetUSD: u.runBudgetUSD ?? 0, runBudgetMinutes: u.runBudgetMinutes ?? 0))
        undo = nil
        undoTask?.cancel()
        load()
    }

    private func revertPrompt() {
        prompt = promptOriginal
        commit()
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: projectPath)
        // Not runModal: this runs inside a SwiftUI update, and a modal loop there leaves the panel behind.
        let done: (NSApplication.ModalResponse) -> Void = { r in
            if r == .OK, let url = panel.url { projectPath = url.path }
        }
        DispatchQueue.main.async {
            if let w = NSApp.keyWindow { panel.beginSheetModal(for: w, completionHandler: done) } else { panel.begin(completionHandler: done) }
        }
    }
}

/// Name, prompt and repeat of a schedule, edited on its card. Same saving rules as the pane: shortly after
/// typing stops, nothing invalid is saved, and ⎋ puts back what the card had when editing began. ⌘↩ or Done
/// closes it; a plain Return inserts a newline in the prompt.
struct ScheduleCardEditor: View {
    let schedule: Schedule
    @Environment(AppModel.self) private var model
    @ViewState private var name = ""
    @ViewState private var prompt = ""
    @ViewState private var spec = ""
    @ViewState private var height: CGFloat = 22
    @ViewState private var loaded = false
    @ViewState private var saveTask: Task<Void, Never>?
    @ViewState private var original: Schedule?
    @ViewState private var cancelled = false

    private var specProblem: String? {
        let s = spec.trimmingCharacters(in: .whitespaces)
        do { _ = try ScheduleSpec.parse(s) } catch { return "\(error)" }
        return nil
    }

    private func load() {
        name = schedule.name; prompt = schedule.prompt; spec = schedule.spec
        original = schedule
        loaded = true
    }

    private func commit() {
        saveTask?.cancel()
        guard loaded, !cancelled else { return }
        model.store.updateSchedule(schedule.id, ScheduleEdit(name: name, prompt: prompt, spec: specProblem == nil ? spec : nil))
    }

    private func changed() {
        guard loaded else { return }
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { commit() }
        }
    }

    private func finish(cancel: Bool) {
        saveTask?.cancel()
        if cancel, let o = original {
            // Clearing the id removes this view, and its onDisappear would save the edits again.
            cancelled = true
            model.store.updateSchedule(schedule.id, ScheduleEdit(name: o.name, prompt: o.prompt, spec: o.spec))
        } else {
            commit()
        }
        model.editingScheduleId = nil
    }

    var body: some View {
        let scale = FontSettings.shared.scale
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "clock").foregroundStyle(Color.accentColor)
                FieldBox(prompt: "name", text: $name)
                SwitchControl(isOn: Binding(get: { schedule.enabled }, set: { model.setScheduleEnabled(schedule.id, $0) }))
                    .help(schedule.enabled ? "Pause this schedule" : "Resume this schedule")
            }
            ComposerTextView(text: $prompt, height: $height, placeholder: "Prompt", focusToken: model.composerFocusToken,
                             onSubmit: { _ in finish(cancel: false) },
                             onEscape: { finish(cancel: true); return true },
                             autofocus: true, fontSize: 12, returnInsertsNewline: true)
                .frame(height: min(46 * scale, max(30 * scale, height)))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line))
            HStack(spacing: 8) {
                FieldBox(prompt: "every 30m, daily 09:00 or a cron expression", text: $spec, mono: true)
            }
            HStack(spacing: 6) {
                if let p = specProblem {
                    Text(p).font(Typo.ui(size: 10.5)).foregroundStyle(Palette.error).lineLimit(1)
                } else {
                    Text("⌘↩ done · ⎋ cancel").font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary)
                }
                Spacer(minLength: 4)
                Button("Cancel") { finish(cancel: true) }.buttonStyle(.dashy)
                Button("Done") { finish(cancel: false) }.buttonStyle(.dashyProminent)
            }
            .controlSize(.small)
        }
        .onAppear { if !loaded { load() } }
        .onChange(of: name) { changed() }
        .onChange(of: prompt) { changed() }
        .onChange(of: spec) { changed() }
        .onDisappear { commit() }
    }
}
