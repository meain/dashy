import AppKit
import DashyCore
import SwiftUI

/// The last few prompts/replies of a session, read from its log.
struct SessionPreviewBox: View {
    let lines: [(role: String, text: String)]?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let lines {
                if lines.isEmpty { Text("No messages in the session log").foregroundStyle(.tertiary) }
                ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(l.role).font(Typo.ui(size: 11, weight: .semibold))
                            .foregroundStyle(l.role == "You" ? Color.accentColor : .secondary)
                            .frame(width: 44, alignment: .leading)
                        Text(l.text.replacingOccurrences(of: "\n", with: " ")).lineLimit(2)
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .font(Typo.ui(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Palette.subtle.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct NewAgentSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @ViewState private var prompt = ""
    @ViewState private var project: String?
    @ViewState private var isolation: Isolation = .sameDirectory
    @ViewState private var mode = "acceptEdits"
    @ViewState private var modelId = "default"
    @ViewState private var effort = "default"
    @ViewState private var vcs: VCSKind?
    @ViewState private var sessions: [SessionInfo] = []
    @ViewState private var loadingSessions = false
    @ViewState private var resume: SessionInfo?
    @ViewState private var starting = false
    @ViewState private var listTask: Task<Void, Never>?
    @ViewState private var sessionsError: String?
    @ViewState private var resumePreview: [(role: String, text: String)]?
    @ViewState private var scheduling = false
    @ViewState private var scheduleName = ""
    @ViewState private var scheduleSpec = "weekdays 09:00"
    @ViewState private var catchUp = false
    @FocusState private var promptFocused: Bool

    static let modes: [(String, String)] = [("default", "Manual"), ("acceptEdits", "Accept edits"), ("plan", "Plan first"), ("auto", "Auto")]
    static let models: [(String, String)] = [("default", "Default"), ("opus", "Opus"), ("sonnet", "Sonnet"), ("haiku", "Haiku")]
    static let efforts = ["default", "low", "medium", "high", "xhigh", "max"]

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                if prompt.isEmpty {
                    Text(resume == nil ? "What should this agent do?" : "Optional message to send when it resumes…")
                        .foregroundStyle(.tertiary).padding(.top, 1)
                }
                TextEditor(text: $prompt)
                    .scrollContentBackground(.hidden)
                    .focused($promptFocused)
            }
            .font(Typo.ui(size: 15))
            .frame(minHeight: 70, maxHeight: 140)
            .padding(.horizontal, 18).padding(.vertical, 14)

            Divider()

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    label("Project")
                    FlowRow {
                        ForEach(projects, id: \.self) { p in
                            chip(Format.tildify(p), on: project == p) { setProject(p) }
                        }
                        chip("Choose…", on: false) { chooseFolder() }
                    }
                }
                GridRow {
                    label("Isolation")
                    HStack(spacing: 6) {
                        ForEach(Isolation.allCases) { iso in
                            chip(iso.label, on: isolation == iso, disabled: !available(iso)) { isolation = iso }
                        }
                    }
                }
                GridRow {
                    label("Mode")
                    HStack(spacing: 6) {
                        ForEach(Array(Self.modes.enumerated()), id: \.offset) { i, m in
                            chip(m.1, on: mode == m.0) { mode = m.0 }
                                .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                        }
                    }
                }
                GridRow {
                    label("Model")
                    HStack(spacing: 6) {
                        ForEach(Self.models, id: \.0) { m in chip(m.1, on: modelId == m.0) { modelId = m.0 } }
                        Menu {
                            ForEach(Self.efforts, id: \.self) { e in Button(e) { effort = e } }
                        } label: {
                            Text("effort: \(effort) ▾").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                        }
                        .menuStyle(.button).buttonStyle(.plain).fixedSize()
                    }
                }
                if scheduling {
                    GridRow {
                        label("Name")
                        TextField("", text: $scheduleName, prompt: Text(defaultScheduleName))
                            .textFieldStyle(.plain).font(Typo.ui(size: 12.5))
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line))
                    }
                    GridRow {
                        label("When")
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                ForEach(Self.schedulePresets, id: \.1) { p in chip(p.0, on: scheduleSpec == p.1) { scheduleSpec = p.1 } }
                            }
                            TextField("", text: $scheduleSpec, prompt: Text("every 30m, daily 09:00 or a cron expression"))
                                .textFieldStyle(.plain).font(Typo.mono(size: 12))
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line))
                            Text(schedulePreview.text).font(Typo.ui(size: 11.5))
                                .foregroundStyle(schedulePreview.ok ? Color.secondary : Palette.error)
                        }
                    }
                    GridRow {
                        label("If missed")
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                chip("Run when Dashy opens", on: catchUp) { catchUp = true }
                                chip("Skip it", on: !catchUp) { catchUp = false }
                            }
                            Text("When Dashy is closed or the Mac is asleep at the scheduled time.")
                                .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 12)

            Divider()

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    SectionHeader("Or resume a Claude Code session in this project")
                    if loadingSessions { ProgressView().controlSize(.mini) }
                }
                .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 4)
                if sessions.isEmpty && !loadingSessions {
                    Text(project == nil ? "Pick a project to see its sessions" : (sessionsError ?? "No earlier sessions"))
                        .font(Typo.ui(size: 12)).foregroundStyle(.tertiary).padding(.horizontal, 18).padding(.vertical, 6)
                }
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(sessions.prefix(30)) { s in
                            Button { resume = resume?.id == s.id ? nil : s } label: {
                                HStack(spacing: 10) {
                                    Circle().fill(Palette.idle).frame(width: 7, height: 7)
                                    Text(s.title ?? s.sessionId).lineLimit(1)
                                    Spacer()
                                    Text(s.updatedDate.map { Format.ago($0) + " ago" } ?? "").foregroundStyle(.tertiary)
                                }
                                .font(Typo.ui(size: 12.5))
                                .padding(.horizontal, 18).padding(.vertical, 6)
                                .background(resume?.id == s.id ? Color.accentColor.opacity(0.12) : .clear)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 150)
                if resume != nil {
                    SessionPreviewBox(lines: resumePreview)
                        .padding(.horizontal, 18).padding(.top, 6)
                }
            }
            .padding(.bottom, 6)
            .onChange(of: resume?.sessionId) { _, sid in loadPreview(sid) }

            Divider()
            HStack(spacing: 8) {
                Text("⌘1–4 mode").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(scheduling ? "Not on a schedule" : "Schedule…") { scheduling.toggle() }
                    .buttonStyle(.dashy)
                    .disabled(resume != nil)
                Button("Plan for later") { start(planOnly: true) }
                    .buttonStyle(.dashy)
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .disabled(!canPlan)
                if scheduling {
                    Button("Create schedule") { createSchedule() }
                        .buttonStyle(.dashyProminent)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!canSchedule)
                } else {
                    Button(resume == nil ? "Start agent" : "Resume agent") { start() }
                        .buttonStyle(.dashyProminent)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!canStart)
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 10)
        }
        .frame(width: 720)
        .onAppear {
            let initial = model.newAgentPrefillProject ?? model.selected?.record.projectPath ?? model.store.recentProjects.first
            if let initial { setProject(initial) }
            promptFocused = true
        }
        .onDisappear { listTask?.cancel() }
    }

    private var projects: [String] {
        var p = model.store.recentProjects
        if let project, !p.contains(project) { p.insert(project, at: 0) }
        return Array(p.prefix(6))
    }

    private var canStart: Bool {
        guard project != nil, !starting else { return false }
        return resume != nil || !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Planning needs a prompt to store and a fresh session (not a resume).
    private var canPlan: Bool {
        canStart && resume == nil
    }

    static let schedulePresets: [(String, String)] = [("Hourly", "hourly"), ("Daily 09:00", "daily 09:00"), ("Weekdays 09:00", "weekdays 09:00")]

    private var defaultScheduleName: String {
        let w = prompt.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).prefix(4).joined(separator: "-").lowercased()
        return w.isEmpty ? "scheduled" : String(w.prefix(32))
    }

    /// What the typed schedule means, or why it doesn't parse.
    private var schedulePreview: (text: String, ok: Bool) {
        do {
            let spec = try ScheduleSpec.parse(scheduleSpec)
            guard let next = spec.next(after: Date()) else { return ("Never runs", false) }
            return ("Next run \(next.formatted(date: .abbreviated, time: .shortened))", true)
        } catch {
            return ("\(error)", false)
        }
    }

    private var canSchedule: Bool {
        project != nil && resume == nil && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && schedulePreview.ok
    }

    private func createSchedule() {
        guard let project, canSchedule else { return }
        let typed = scheduleName.trimmingCharacters(in: .whitespaces)
        var name = typed.isEmpty ? defaultScheduleName : typed
        let taken = Set(model.store.schedules.map { $0.name.lowercased() })
        var n = 2
        let base = name
        while taken.contains(name.lowercased()) { name = "\(base)-\(n)"; n += 1 }
        let s = Schedule(name: name, prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines), projectPath: project,
                         spec: scheduleSpec.trimmingCharacters(in: .whitespaces), isolation: isolation,
                         model: modelId == "default" ? nil : modelId, mode: mode, effort: effort == "default" ? nil : effort, catchUp: catchUp)
        model.store.schedules.append(s)
        dismiss()
        let when = s.nextRun().map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "never"
        model.showNotice("Scheduled \(name) · next run \(when). Manage it in Settings → Schedules.")
    }

    private func available(_ iso: Isolation) -> Bool {
        switch iso {
        case .sameDirectory: return true
        case .jjWorkspace: return vcs == .jj
        case .gitWorktree: return vcs == .git
        }
    }

    private func label(_ s: String) -> some View {
        Text(s).font(Typo.ui(size: 12)).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
    }

    private func chip(_ text: String, on: Bool, disabled: Bool = false, action: @escaping () -> Void) -> some View {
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

    private func setProject(_ p: String) {
        project = p
        resume = nil
        let d = model.store.defaults(for: p)
        let kind = VCSDetector.detect(p)?.kind
        vcs = kind
        isolation = available(d.isolation) ? d.isolation : .sameDirectory
        // Start from the global defaults so one project's choices don't leak into the next.
        mode = d.mode ?? model.store.settings.defaultMode ?? "acceptEdits"
        modelId = d.model ?? model.store.settings.defaultModel ?? "default"
        effort = d.effort ?? "default"
        loadSessions(p)
    }

    private func loadSessions(_ p: String) {
        listTask?.cancel()
        sessions = []
        sessionsError = nil
        loadingSessions = true
        let store = model.store
        listTask = Task {
            do {
                let list = try await withTimeout(seconds: 15) { try await store.listSessions(cwd: p) }
                guard !Task.isCancelled, project == p else { return }
                // Hide sessions Dashy already has open.
                let open = Set(model.store.agents.compactMap(\.sessionId))
                sessions = list.filter { !open.contains($0.sessionId) }
            } catch {
                guard !Task.isCancelled, project == p else { return }
                sessionsError = error is TimeoutError ? "Timed out listing sessions" : "\(error)"
            }
            loadingSessions = false
        }
    }

    private func loadPreview(_ sid: String?) {
        resumePreview = nil
        guard let sid, let s = sessions.first(where: { $0.sessionId == sid }) else { return }
        let cwd = s.cwd
        Task.detached(priority: .userInitiated) {
            let lines = SessionLog.preview(sessionId: sid, cwd: cwd).map { Array($0.lines.suffix(6)) } ?? []
            await MainActor.run { if resume?.sessionId == sid { resumePreview = lines } }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory() + "/dev")
        if panel.runModal() == .OK, let url = panel.url { setProject(url.path) }
    }

    private func start(planOnly: Bool = false) {
        guard let project else { return }
        starting = true
        let req = NewAgentRequest(prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines), projectPath: project,
                                  isolation: resume == nil ? isolation : .sameDirectory,
                                  mode: mode, model: modelId == "default" ? nil : modelId,
                                  effort: effort == "default" ? nil : effort,
                                  resumeSessionId: resume?.sessionId, title: resume?.title, planOnly: planOnly)
        dismiss()
        // Stay where you are (usually Overview); the new card is highlighted there.
        model.reviewOpen = false
        Task {
            if let a = await model.store.create(req) { model.overviewCursor = a.id }
        }
    }
}
