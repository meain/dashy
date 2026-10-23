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
    @ViewState private var draft = ScheduleDraft()
    @ViewState private var scheduleName = ""
    @ViewState private var attachments: [Attachment] = []
    @ViewState private var promptHeight: CGFloat = 70
    @ViewState private var focusToken = 0
    @ViewState private var isDropTargeted = false
    @ViewState private var slashIndex = 0
    @ViewState private var skills: [AvailableCommand] = []

    private var slashMatches: [AvailableCommand] { SlashMenu.matches(prompt, in: skills) }

    static let modes: [(String, String)] = [("default", "Manual"), ("acceptEdits", "Accept edits"), ("plan", "Plan"), ("auto", "Auto")]
    static let models: [(String, String)] = [("default", "Default"), ("opus", "Opus"), ("sonnet", "Sonnet"), ("haiku", "Haiku")]
    static let efforts = ["default", "low", "medium", "high", "xhigh", "max"]

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                if !slashMatches.isEmpty {
                    SlashMenu(commands: slashMatches, selected: slashIndex) { prompt = "/\($0.name) " }
                }
                if !attachments.isEmpty {
                    AttachmentStrip(attachments: attachments) { a in attachments.removeAll { $0.id == a.id } }
                }
                ComposerTextView(text: $prompt, height: $promptHeight,
                                 placeholder: resume == nil ? "What should this agent do?" : "Optional message to send when it resumes…",
                                 focusToken: focusToken,
                                 onPaste: { pb in
                                     let found = pb.attachments()
                                     guard !found.isEmpty else { return false }
                                     attachments += found
                                     return true
                                 },
                                 onDragTarget: { isDropTargeted = $0 },
                                 onSubmit: { _ in
                                     if repeating { createSchedule() } else if canStart { start() }
                                 },
                                 onMenuKey: { key in
                                     SlashMenu.handle(key, matches: slashMatches, index: $slashIndex) { prompt = "/\($0.name) " }
                                 },
                                 onEscape: { false },
                                 fontSize: 15, returnInsertsNewline: true)
                    .frame(height: min(140 * FontSettings.shared.scale, max(70 * FontSettings.shared.scale, promptHeight)))
                HStack(spacing: 8) {
                    Button { pickFiles() } label: { Image(systemName: "paperclip").font(Typo.ui(size: 13)) }
                        .buttonStyle(.dashyBorderless)
                        .help("Attach images or files (or paste / drop them)")
                    if !attachments.isEmpty {
                        Text("Sent with Start agent; not kept by Plan for later or schedules")
                            .font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                    }
                    Spacer()
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2).padding(4).opacity(isDropTargeted ? 1 : 0))
            .dropDestination(for: URL.self) { urls, _ in
                attachments += urls.compactMap(Attachment.from(url:))
                return !urls.isEmpty
            } isTargeted: { isDropTargeted = $0 }

            Divider()

            sectionLabel("Agent").frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.top, 10)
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
            }
            .padding(.horizontal, 18).padding(.vertical, 10)

            scheduleSection
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)

            Rectangle().fill(Palette.line).frame(width: 1)

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    SectionHeader("Past chats")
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
                .frame(maxHeight: .infinity)
                if resume != nil {
                    SessionPreviewBox(lines: resumePreview)
                        .padding(.horizontal, 18).padding(.top, 6)
                }
            }
            .padding(.bottom, 6)
            .frame(width: 320)
            .opacity(draft.repeatKind == .once ? 1 : 0.45)
            .allowsHitTesting(draft.repeatKind == .once)
            .onChange(of: resume?.sessionId) { _, sid in loadPreview(sid) }
            }
            .frame(height: 520)

            Divider()
            HStack(spacing: 8) {
                Text("⌘1–4 mode").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if !repeating {
                    Button("Plan for later") { start(planOnly: true) }
                        .buttonStyle(.dashy)
                        .keyboardShortcut(.return, modifiers: [.command, .shift])
                        .disabled(!canPlan)
                }
                if repeating {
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
        .frame(width: 940)
        .onAppear {
            let initial = model.newAgentPrefillProject ?? model.selected?.record.projectPath ?? model.store.recentProjects.first
            if let initial { setProject(initial) }
            if model.newAgentRepeats { draft.repeatKind = .weekdays; model.newAgentRepeats = false }
            focusToken += 1
        }
        .onDisappear { listTask?.cancel() }
        .onChange(of: prompt) { _, _ in slashIndex = 0 }
    }

    private func sectionLabel(_ s: String) -> some View {
        Text(s.uppercased()).font(Typo.ui(size: 10.5, weight: .semibold)).kerning(0.4).foregroundStyle(.secondary)
    }

    /// The Schedule section: a switch in its header; off means a one-off run now.
    private var scheduleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                sectionLabel("Schedule")
                Rectangle().fill(Palette.line).frame(height: 1)
                if draft.repeatKind == .once {
                    Text(resume == nil ? "runs once, now" : "not for a resumed session").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                }
                SwitchControl(isOn: Binding(get: { draft.repeatKind != .once },
                                            set: { on in
                                                if on { resume = nil; draft.repeatKind = .weekdays } else { draft.repeatKind = .once }
                                            }))
                    .opacity(resume == nil ? 1 : 0.4).allowsHitTesting(resume == nil)
            }
            if draft.repeatKind != .once {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 10) {
                    GridRow {
                        label("Name")
                        FieldBox(prompt: defaultScheduleName, text: $scheduleName)
                    }
                    GridRow {
                        label("Repeat")
                        ScheduleFields(draft: $draft, allowOnce: false)
                    }
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
    }

    private var projects: [String] {
        var p = model.store.recentProjects
        if let project, !p.contains(project) { p.insert(project, at: 0) }
        return Array(p.prefix(6))
    }

    private var canStart: Bool {
        guard project != nil, !starting else { return false }
        return resume != nil || !attachments.isEmpty || !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Planning needs a prompt to store and a fresh session (not a resume). Attachments aren't stored with a plan.
    private var canPlan: Bool {
        canStart && resume == nil && attachments.isEmpty
    }

    private var repeating: Bool { draft.repeatKind != .once && resume == nil }

    private var defaultScheduleName: String {
        let w = prompt.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).prefix(4).joined(separator: "-").lowercased()
        return w.isEmpty ? "scheduled" : String(w.prefix(32))
    }

    private var canSchedule: Bool {
        project != nil && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft.spec != nil && draft.problem == nil
            && attachments.isEmpty
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Attach images or files"
        guard panel.runModal() == .OK else { return }
        attachments += panel.urls.compactMap(Attachment.from(url:))
    }

    private func createSchedule() {
        guard let project, canSchedule, let spec = draft.spec else { return }
        let typed = scheduleName.trimmingCharacters(in: .whitespaces)
        var name = typed.isEmpty ? defaultScheduleName : typed
        let taken = Set(model.store.schedules.map { $0.name.lowercased() })
        var n = 2
        let base = name
        while taken.contains(name.lowercased()) { name = "\(base)-\(n)"; n += 1 }
        let s = Schedule(name: name, prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines), projectPath: project,
                         spec: spec, isolation: isolation, model: modelId == "default" ? nil : modelId, mode: mode,
                         effort: effort == "default" ? nil : effort, catchUp: draft.catchUp)
        model.store.schedules.append(s)
        dismiss()
        let when = s.nextRun().map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "never"
        model.showNotice("Scheduled \(name) · next run \(when). Find it under the Schedules filter.")
        model.overviewMode = .schedules
        model.selectedScheduleId = s.id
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
        skills = SkillScanner.commands(project: p)
        let settings = model.store.settings
        let kind = VCSDetector.detect(p)?.kind
        vcs = kind
        // Always start from the Settings defaults; past choices are never remembered.
        let iso = settings.defaultIsolation.flatMap(Isolation.init(rawValue:)) ?? .sameDirectory
        isolation = available(iso) ? iso : .sameDirectory
        mode = settings.defaultMode ?? "acceptEdits"
        modelId = settings.defaultModel ?? "default"
        effort = settings.defaultEffort ?? "default"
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
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let msg = planOnly || attachments.isEmpty ? nil : Attachment.compose(text, attachments)
        let req = NewAgentRequest(prompt: text, projectPath: project,
                                  isolation: resume == nil ? isolation : .sameDirectory,
                                  mode: mode, model: modelId == "default" ? nil : modelId,
                                  effort: effort == "default" ? nil : effort,
                                  resumeSessionId: resume?.sessionId, title: resume?.title, planOnly: planOnly,
                                  blocks: msg?.blocks, display: msg?.display)
        dismiss()
        // Stay where you are (usually Overview); the new card is highlighted there.
        model.reviewOpen = false
        Task {
            if let a = await model.store.create(req) { model.overviewCursor = a.id }
        }
    }
}
