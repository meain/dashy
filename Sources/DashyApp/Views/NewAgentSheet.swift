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
    enum Step { case project, message }

    /// What a key pressed while the sheet is up means. Decided by `classify`, run from `perform`.
    enum KeyAction: Equatable {
        case up, down, enter, escape, back, chooseFolder
        case jump(Int), mode(Int), repeatKind(Int)
        case provider, isolation, model, effort, resume, schedule, catchUp, attach, star
    }

    struct KeyEvent: Equatable {
        let id: Int
        let action: KeyAction
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @FocusState private var queryFocused: Bool
    @FocusState private var whenFocused: Bool
    @ViewState private var step: Step = .project
    @ViewState private var query = ""
    @ViewState private var cursor = 0
    @ViewState private var scanned: [String] = []
    @ViewState private var prompt = ""
    @ViewState private var project: String?
    @ViewState private var isolation: Isolation = .sameDirectory
    @ViewState private var provider: ProviderID = .claude
    @ViewState private var modelPickerOpen = false
    @ViewState private var mode = "acceptEdits"
    @ViewState private var modelId = "default"
    @ViewState private var effort = "default"
    @ViewState private var vcs: VCSKind?
    @ViewState private var sessions: [SessionInfo] = []
    @ViewState private var loadingSessions = false
    @ViewState private var resume: SessionInfo?
    @ViewState private var resumeOpen = false
    @ViewState private var resumeCursor = 0
    @ViewState private var starting = false
    /// Bookmark the agent as it is created (⌘S).
    @ViewState private var starred = false
    @ViewState private var listTask: Task<Void, Never>?
    @ViewState private var sessionsError: String?
    @ViewState private var resumePreview: [(role: String, text: String)]?
    @ViewState private var scheduling = false
    @ViewState private var whenText = ""
    @ViewState private var draft = ScheduleDraft()
    @ViewState private var attachments: [Attachment] = []
    @ViewState private var promptHeight: CGFloat = 70
    @ViewState private var focusToken = 0
    @ViewState private var isDropTargeted = false
    @ViewState private var slashIndex = 0
    @ViewState private var skills: [AvailableCommand] = []
    @ViewState private var probeTask: Task<Void, Never>?
    @ViewState private var keyMonitor: Any?
    @ViewState private var keyEvent: KeyEvent?
    @ViewState private var keyCount = 0
    /// Set when a `dashy://new` link opened the sheet: the options it asked for and what to double-check.
    @ViewState private var linkOptions: LinkNew?
    @ViewState private var linkNotes: [LinkNote] = []

    init(startAtMessage: Bool = false) {
        _step = ViewState(initialValue: startAtMessage ? .message : .project)
    }

    @ViewState private var promptCaret = 0
    private var slashMatches: [AvailableCommand] { SlashMenu.matches(prompt, caret: promptCaret, in: skills) }

    private func pickSlash(_ c: AvailableCommand) {
        let r = SlashMenu.apply(c, to: prompt, caret: promptCaret)
        promptCaret = r.caret
        prompt = r.text
    }

    /// The shared lists (`AgentOptions`): built-in values first, then any model or effort the adapter reported.
    static var modes: [(String, String)] { AgentOptions.shared.modes.map { ($0.value, $0.name) } }
    static var models: [(String, String)] { AgentOptions.shared.models.map { ($0.value, $0.name) } }
    static var efforts: [String] { AgentOptions.shared.values(.effort) }
    /// The lists for the provider picked in the sheet. A provider that has reported nothing yet offers only its default.
    private var modeList: [(String, String)] { provider == .claude ? Self.modes : AgentOptions.shared.list(.mode, for: provider).map { ($0.value, $0.name) } }
    private var modelList: [(String, String)] {
        if provider == .claude { return Self.models }
        let l = AgentOptions.shared.list(.model, for: provider).map { ($0.value, $0.name) }
        return l.contains { $0.0 == "default" } ? l : [("default", "Default")] + l
    }
    private var effortList: [String] {
        if provider == .claude { return Self.efforts }
        let l = AgentOptions.shared.values(.effort, for: provider)
        return l.contains("default") ? l : ["default"] + l
    }
    private var providerFeatures: ProviderFeatures { model.store.settings.provider(provider)?.features ?? .plain }
    /// The repeat choices behind ⌥1–⌥4.
    static let repeats: [ScheduleDraft.Repeat] = [.hourly, .daily, .weekdays, .custom]

    var body: some View {
        Group {
            switch step {
            case .project: projectStep
            case .message: messageStep
            }
        }
        .onAppear {
            if let l = model.linkPrefill {
                model.linkPrefill = nil; linkOptions = l; prompt = l.prompt; linkNotes = Self.linkNotes(l, recents: model.store.recentProjects)
            } else if let d = model.newAgentDraft {
                // What you typed last time and didn't start (a link's prompt wins, and leaves this for later).
                prompt = d
            }
            let initial = model.newAgentPrefillProject ?? model.selected?.record.projectPath ?? model.store.recentProjects.first
            model.newAgentPrefillProject = nil
            model.linkStartsAtMessage = false
            if let initial { setProject(initial) }
            if model.newAgentRepeats { turnScheduleOn(); model.newAgentRepeats = false }
            scanProjects()
            installKeys()
            if step == .project { DispatchQueue.main.async { queryFocused = true } } else { focusToken += 1 }
        }
        .onDisappear {
            // Closed without starting: keep the text for the next open. A link's sheet leaves the earlier draft alone.
            if !starting, linkOptions == nil {
                let t = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
                model.newAgentDraft = t.isEmpty ? nil : prompt
            }
            listTask?.cancel()
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        }
        .onChange(of: keyEvent) { _, e in if let e { perform(e.action) } }
        .onChange(of: prompt) { _, _ in slashIndex = 0 }
        .onChange(of: query) { _, _ in cursor = 0 }
        .onChange(of: whenText) { _, t in draft.apply(typed: t) }
    }

    // MARK: Step 1: project

    /// The prefilled project first, so a bare ↩ keeps it.
    private var entries: [ProjectEntry] {
        var recents = model.store.recentProjects
        if let project { recents.removeAll { $0 == project }; recents.insert(project, at: 0) }
        return ProjectIndex.rank(query: query, recents: recents, scanned: scanned)
    }

    private var projectStep: some View {
        let rows = entries
        let sel = rows.isEmpty ? 0 : min(cursor, rows.count - 1)
        return VStack(spacing: 0) {
            if linkOptions != nil { linkBanner }
            HStack(spacing: 10) {
                Text("Project").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                TextField("", text: $query, prompt: Text("Type to filter, or a path"))
                    .textFieldStyle(.plain).font(Typo.ui(size: 15)).focused($queryFocused)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { i, e in
                            if query.isEmpty, i == 0 || rows[i - 1].isRecent != e.isRecent {
                                sectionLabel(e.isRecent ? "Recent" : "All in ~/dev")
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 3)
                            }
                            projectRow(e, index: i, selected: i == sel)
                        }
                        if rows.isEmpty {
                            Text("No match. Type a full path, or ⌘O to browse.")
                                .font(Typo.ui(size: 12)).foregroundStyle(.tertiary).padding(18)
                        }
                    }
                }
                .frame(height: 330)
                .onChange(of: cursor) { _, _ in if let id = rows[safe: sel]?.id { proxy.scrollTo(id) } }
            }
            Divider()
            HStack(spacing: 12) {
                hint("↑↓", "move"); hint("↩", "select"); hint("⌘1–9", "jump"); hint("⌘O", "browse")
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18).padding(.vertical, 10)
        }
        .frame(width: 540)
    }

    private func projectRow(_ e: ProjectEntry, index i: Int, selected: Bool) -> some View {
        Button { pickProject(e.path) } label: {
            HStack(spacing: 10) {
                Text(i < 9 ? "\(i + 1)" : "").font(Typo.mono(size: 10)).foregroundStyle(selected ? Color.white : .secondary)
                    .frame(width: 17, height: 17)
                    .background(selected ? Color.accentColor : Palette.subtle, in: RoundedRectangle(cornerRadius: 4))
                    .opacity(i < 9 ? 1 : 0)
                Text(e.name).font(Typo.ui(size: 13, weight: selected ? .medium : .regular)).lineLimit(1)
                Spacer()
                Text(Format.tildify((e.path as NSString).deletingLastPathComponent)).font(Typo.ui(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
            }
            .padding(.horizontal, 18).padding(.vertical, 5)
            .background(selected ? Color.accentColor.opacity(0.12) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(e.id)
    }

    // MARK: Step 2: message

    private var messageStep: some View {
        VStack(spacing: 0) {
            if linkOptions != nil { linkBanner }
            FlowRow {
                tokenRow
            }
            .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 4)

            if resumeOpen { resumePanel.padding(.horizontal, 18).padding(.bottom, 6) }

            VStack(alignment: .leading, spacing: 8) {
                if !slashMatches.isEmpty {
                    SlashMenu(commands: slashMatches, selected: slashIndex) { pickSlash($0) }
                }
                if !attachments.isEmpty {
                    AttachmentStrip(attachments: attachments) { a in attachments.removeAll { $0.id == a.id } }
                }
                ComposerTextView(text: $prompt, height: $promptHeight,
                                 placeholder: placeholder,
                                 focusToken: focusToken, caret: $promptCaret,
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
                                     SlashMenu.handle(key, matches: slashMatches, index: $slashIndex) { pickSlash($0) }
                                 },
                                 onEscape: { false },
                                 autofocus: true, fontSize: 15,
                                 onCommandShiftReturn: repeating ? nil : { if canPlan { start(planOnly: true) } },
                                 onOptionReturn: repeating ? nil : { if canPlan { start(planOnly: true, whenFree: true) } })
                    .frame(height: min(160 * FontSettings.shared.scale, max(80 * FontSettings.shared.scale, promptHeight)))
                HStack(spacing: 8) {
                    IconButton("paperclip", help: "Attach images or files (⌥A, or paste / drop them)") { pickFiles() }
                    IconButton(starred ? "star.fill" : "star", help: starred ? "Starred (⌘S)" : "Star this agent (⌘S)", role: starred ? .active : .muted) { starred.toggle() }
                    if !attachments.isEmpty {
                        Text(repeating ? "Schedules can't carry attachments" : "Sent with Start agent; not kept by Plan for later")
                            .font(Typo.ui(size: 11)).foregroundStyle(repeating ? Palette.error : Color.secondary.opacity(0.7))
                    }
                    Spacer()
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 10)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2).padding(4).opacity(isDropTargeted ? 1 : 0))
            .dropDestination(for: URL.self) { urls, _ in
                attachments += urls.compactMap(Attachment.from(url:))
                return !urls.isEmpty
            } isTargeted: { isDropTargeted = $0 }

            if repeating { whenStrip }

            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    if let resume {
                        token("Resuming: \(resume.title ?? "chat")", key: "⌥R", accent: true) { self.resume = nil }
                    } else {
                        token("Resume", key: "⌥R") { toggleResume() }
                    }
                    token(scheduling ? "Scheduled" : "Schedule", key: "⌥S", accent: scheduling) { toggleSchedule() }
                    Spacer()
                    Button { dismiss() } label: { keyed("Cancel", "esc") }.keyboardShortcut(.cancelAction)
                    if !repeating {
                        Button { start(planOnly: true, whenFree: true) } label: { Text("Queue").lineLimit(1).fixedSize() }
                            .buttonStyle(.dashy)
                            .disabled(!canPlan)
                            .help("Start once no other agent in this repo is busy, one at a time, first in first out (⌥↩)")
                        Button { start(planOnly: true) } label: { keyed("Plan for later", "⌘⇧↩") }
                            .buttonStyle(.dashy)
                            .keyboardShortcut(.return, modifiers: [.command, .shift])
                            .disabled(!canPlan)
                    }
                    if repeating {
                        Button { createSchedule() } label: { keyed("Create schedule", "↩", prominent: true) }
                            .buttonStyle(.dashyProminent)
                            .keyboardShortcut(.return, modifiers: .command)
                            .disabled(!canSchedule)
                    } else {
                        Button { start() } label: { keyed(resume == nil ? "Start agent" : "Resume agent", "↩", prominent: true) }
                            .buttonStyle(.dashyProminent)
                            .keyboardShortcut(.return, modifiers: .command)
                            .disabled(!canStart)
                    }
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 10)
        }
        .frame(width: 640)
        // The text view starts out with the current token, so bumping it before the step exists focuses nothing.
        .onAppear { DispatchQueue.main.async { focusToken += 1 } }
    }

    private var placeholder: String {
        if resume != nil { return "Optional message to send when it resumes…" }
        return repeating ? "What should it do each time it runs?" : "What should this agent do?"
    }

    @ViewBuilder private var tokenRow: some View {
        token((project.map { ($0 as NSString).lastPathComponent } ?? "Choose project"), key: "⌘[", accent: true) { goBack() }
            .help(project.map(Format.tildify) ?? "")
        if model.store.settings.hasMultipleProviders {
            token(model.store.settings.provider(provider)?.name ?? provider.rawValue, key: "⌥P") { cycleProvider() }
        }
        token(isolation.label, key: "⌥I") { cycleIsolation() }
        if !modeList.isEmpty { token(modeList.first { $0.0 == mode }?.1 ?? (mode.isEmpty ? "Mode: agent's own" : mode), key: "⌥M") { cycleMode() } }
        token(modelLabel, key: "⌥O") { cycleModel() }
            .popover(isPresented: $modelPickerOpen, arrowEdge: .bottom) {
                ModelPickerView(provider: provider, options: AgentOptions.shared.list(.model, for: provider), current: modelId) {
                    modelId = $0; modelPickerOpen = false; focusToken += 1
                }
            }
        if effortList.count > 1 { token("Effort: \(effort)", key: "⌥E") { cycleEffort() } }
    }

    private var modelLabel: String {
        modelList.first { $0.0 == modelId }?.1 ?? modelId
    }

    /// Button label with its shortcut shown as a small key cap.
    private func keyed(_ title: String, _ key: String, prominent: Bool = false) -> some View {
        HStack(spacing: 6) {
            Text(title)
            Text(key).font(Typo.mono(size: 9.5)).opacity(prominent ? 0.75 : 0.5)
        }
    }

    private func token(_ text: String, key: String, accent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(text).font(Typo.ui(size: 12, weight: accent ? .medium : .regular)).lineLimit(1)
                Text(key).font(Typo.mono(size: 9.5)).foregroundStyle(.tertiary)
            }
            .foregroundStyle(accent ? Color.accentColor : .primary)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(accent ? Color.accentColor.opacity(0.1) : Palette.subtle, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    // MARK: Schedule strip

    private var whenStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                sectionLabel("When")
                Rectangle().fill(Palette.line).frame(height: 1)
            }
            HStack(spacing: 6) {
                ForEach(Array(Self.repeats.enumerated()), id: \.offset) { i, k in
                    ChoiceChip(text: "\(i + 1) \(k.rawValue)", on: draft.repeatKind == k) { setRepeat(k) }
                }
                Text("⌥1–4").font(Typo.mono(size: 10)).foregroundStyle(.tertiary)
            }
            HStack(spacing: 8) {
                TextField("", text: $whenText, prompt: Text("weekdays 09:00, every 30m, or a cron expression"))
                    .textFieldStyle(.plain).font(Typo.mono(size: 12)).focused($whenFocused)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(whenFocused ? Color.accentColor : Palette.line))
                    .onSubmit { focusToken += 1 }
                if let p = whenProblem {
                    Text(p).font(Typo.ui(size: 11.5)).foregroundStyle(Palette.error).lineLimit(1)
                } else if let n = draft.nextRun() {
                    Text("Next run \(n.formatted(date: .abbreviated, time: .shortened))").font(Typo.ui(size: 11.5)).foregroundStyle(Palette.work).lineLimit(1)
                }
            }
            HStack(spacing: 6) {
                Text("If missed").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                ChoiceChip(text: "Skip", on: !draft.catchUp) { draft.catchUp = false }
                ChoiceChip(text: "Catch up", on: draft.catchUp) { draft.catchUp = true }
                Text("⌥C").font(Typo.mono(size: 10)).foregroundStyle(.tertiary)
            }
            Text(draft.catchUp ? "Missed runs become one run when Dashy next opens, however late."
                               : "Wait for the next run. Dashy still starts it if it opens within 5 minutes.")
                .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
            // OpenCode never times out a question, so an unattended run in a level that asks waits for you.
            if provider == .opencode, !OpenCodeModes.scheduleSafe(mode) {
                Text("This level asks before some actions, and nobody is there to answer a scheduled run. Pick Plan or Bypass permissions to let it finish alone.")
                    .font(Typo.ui(size: 11.5)).foregroundStyle(Palette.work)
            }
        }
        .padding(.horizontal, 18).padding(.bottom, 10)
    }

    private var whenProblem: String? {
        if whenText.trimmingCharacters(in: .whitespaces).isEmpty { return "Type when it should run" }
        return draft.problem
    }

    // MARK: Past chats

    private var resumePanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                SectionHeader("Past chats")
                if loadingSessions { ProgressView().controlSize(.mini) }
                Spacer()
                hint("↑↓", "move"); hint("↩", "pick"); hint("esc", "close")
            }
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 4)
            if sessions.isEmpty && !loadingSessions {
                Text(sessionsError ?? "No earlier sessions").font(Typo.ui(size: 12)).foregroundStyle(.tertiary).padding(.horizontal, 10).padding(.vertical, 6)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(sessions.prefix(30).enumerated()), id: \.element.id) { i, s in
                            let active = i == min(resumeCursor, max(0, sessions.count - 1))
                            Button { pickSession(s) } label: {
                                HStack(spacing: 10) {
                                    Circle().fill(resume?.id == s.id ? Color.accentColor : Palette.idle).frame(width: 7, height: 7)
                                    Text(s.title ?? s.sessionId).lineLimit(1)
                                    Spacer()
                                    Text(s.updatedDate.map { Format.ago($0) + " ago" } ?? "").foregroundStyle(.tertiary)
                                }
                                .font(Typo.ui(size: 12.5))
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(active ? Color.accentColor.opacity(0.12) : .clear)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(s.id)
                        }
                    }
                }
                .frame(maxHeight: 170)
                .onChange(of: resumeCursor) { _, i in if let s = sessions[safe: i] { proxy.scrollTo(s.id) } }
            }
            if resume != nil {
                SessionPreviewBox(lines: resumePreview).padding(8)
            }
        }
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.line))
        .onChange(of: resume?.sessionId) { _, sid in loadPreview(sid) }
    }

    // MARK: Pieces

    private func sectionLabel(_ s: String) -> some View {
        Text(s.uppercased()).font(Typo.ui(size: 10.5, weight: .semibold)).kerning(0.4).foregroundStyle(.secondary)
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key).font(Typo.mono(size: 10)).foregroundStyle(.secondary)
                .padding(.horizontal, 4).padding(.vertical, 1)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Palette.line))
            Text(label).font(Typo.ui(size: 11)).foregroundStyle(.secondary)
        }
    }

    // MARK: State

    private var canStart: Bool {
        guard project != nil, !starting else { return false }
        return resume != nil || !attachments.isEmpty || !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Planning needs a prompt to store and a fresh session (not a resume). Attachments aren't stored with a plan.
    private var canPlan: Bool {
        canStart && resume == nil && attachments.isEmpty
    }

    private var repeating: Bool { scheduling && resume == nil }

    private var defaultScheduleName: String {
        let w = prompt.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).prefix(4).joined(separator: "-").lowercased()
        return w.isEmpty ? "scheduled" : String(w.prefix(32))
    }

    private var canSchedule: Bool {
        project != nil && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && whenProblem == nil && draft.spec != nil
            && attachments.isEmpty
    }

    private func available(_ iso: Isolation) -> Bool {
        switch iso {
        case .sameDirectory: return true
        case .jjWorkspace: return vcs == .jj
        case .gitWorktree: return vcs == .git
        }
    }

    private func pickProject(_ p: String) {
        if p != project { setProject(p) }
        queryFocused = false
        step = .message
        focusToken += 1
    }

    private func goBack() {
        resumeOpen = false
        query = ""
        step = .project
        DispatchQueue.main.async { queryFocused = true }
    }

    private func setProject(_ p: String) {
        project = p
        resume = nil
        resumeOpen = false
        // The disk scan shows at once; the adapter's list (plugin and bundled skills too) replaces it when it arrives.
        skills = SkillScanner.commands(project: p)
        probeSkills(p)
        let settings = model.store.settings
        let kind = VCSDetector.kind(p)
        vcs = kind
        // Always start from the Settings defaults; past choices are never remembered.
        let iso = settings.defaultIsolation.flatMap(Isolation.init(rawValue:)) ?? .sameDirectory
        isolation = available(iso) ? iso : .sameDirectory
        let l = linkOptions?.provider.map { ProviderID.resolve($0) }
        provider = l.flatMap { settings.isEnabled($0) ? $0 : nil } ?? settings.defaultProviderID
        applyProviderDefaults()
        applyLinkOptions()
        loadSessions(p)
    }

    /// What a new agent on this sheet's provider starts with. Past choices are never remembered.
    private func applyProviderDefaults() {
        let d = model.store.settings.defaults(for: provider)
        mode = d.mode ?? (provider == .claude ? "acceptEdits" : "")
        modelId = d.model ?? "default"
        effort = d.effort ?? "default"
    }

    /// Switch agent: its own model, mode and effort lists apply, so those go back to its defaults, and its past chats
    /// and slash commands replace the old agent's.
    private func setProvider(_ p: ProviderID) {
        guard p != provider else { return }
        let was = (provider, mode)
        provider = p
        applyProviderDefaults()
        // The same level on the new agent when it has one (Manual stays Manual); otherwise its own default.
        if let same = PermissionLevel.translate(was.1, from: was.0, to: p, fallback: nil),
           modeList.contains(where: { $0.0 == same }) { mode = same }
        resume = nil
        if let project { skills = p == .claude ? SkillScanner.commands(project: project) : []; probeSkills(project); loadSessions(project) }
    }

    private func cycleProvider() {
        let on = model.store.settings.enabledProviders.map(\.id)
        guard on.count > 1 else { return }
        setProvider(next(on, after: provider))
    }

    private func probeSkills(_ p: String) {
        probeTask?.cancel()
        let pid = provider
        probeTask = Task { @MainActor in
            guard let found = await model.store.probeCommands(cwd: p, provider: pid), !Task.isCancelled, project == p, provider == pid else { return }
            skills = found.sorted { $0.name < $1.name }
        }
    }

    /// What a link asked for beyond the prompt. A resumed session ignores isolation, like the sheet does.
    private func applyLinkOptions() {
        guard let l = linkOptions else { return }
        // Rebuilt for each folder: the isolation note belongs to the folder picked now, not to every one tried.
        var notes = Self.linkNotes(l, recents: model.store.recentProjects)
        if let i = l.isolation {
            if available(i) { isolation = i } else {
                notes.append(LinkNote(text: "no \(i.rawValue) here", detail: "Isolation “\(i.rawValue)” isn't available in this folder."))
            }
        }
        linkNotes = notes
        if let m = l.mode { mode = m }
        if let m = l.model { modelId = m }
        if let e = l.effort { effort = e }
    }

    /// Things worth a second look before pressing Start: the full prompt is already in the box, so only the folder
    /// is called out. The permission mode isn't: it is visible in the chips, and a link can't pick a mode you can't pick.
    static func linkNotes(_ l: LinkNew, recents: [String]) -> [LinkNote] {
        var notes: [LinkNote] = []
        if let p = l.project {
            let path = (p as NSString).expandingTildeInPath
            if !FileManager.default.fileExists(atPath: path) {
                notes.append(LinkNote(text: "folder not found", detail: "\(p) doesn't exist. Pick a folder."))
            } else if !recents.contains(path) {
                notes.append(LinkNote(text: "new folder", detail: "You haven't used \(p) before."))
            }
        }
        return notes
    }

    private var linkBanner: some View {
        LinkStrip(message: "Opened from a link · nothing has run yet", notes: linkNotes)
    }

    private func scanProjects() {
        Task.detached(priority: .userInitiated) {
            let found = ProjectIndex.scan()
            await MainActor.run { scanned = found }
        }
    }

    // MARK: Keys

    /// Keys that mean something to the sheet. Pure, so the routing is easy to follow: nil lets the key through.
    static func classify(keyCode: UInt16, flags: NSEvent.ModifierFlags, chars: String, step: Step, resumeOpen: Bool, queryEmpty: Bool, scheduling: Bool) -> KeyAction? {
        let mods = flags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        let key = chars.lowercased()
        let digit = key.first?.wholeNumberValue
        if mods.isEmpty {
            let list = (step == .project) || resumeOpen
            switch keyCode {
            case 126 where list: return .up
            case 125 where list: return .down
            case 36 where list, 76 where list: return .enter
            case 53:
                if step == .project { return queryEmpty ? nil : .escape }
                return resumeOpen ? .escape : .back
            default: return nil
            }
        }
        if mods == .command {
            switch step {
            case .project:
                if let digit, (1...9).contains(digit) { return .jump(digit) }
                if key == "o" { return .chooseFolder }
            case .message:
                if key == "[" { return .back }
                if key == "s" { return .star }
            }
            return nil
        }
        if step == .message, !mods.isEmpty {
            // The sheet's keys (⌥I, ⌥M, … by default) are rebindable: see `ContextKey.sheet*`.
            var f = 0
            if mods.contains(.command) { f |= KeyChord.command }
            if mods.contains(.shift) { f |= KeyChord.shift }
            if mods.contains(.option) { f |= KeyChord.option }
            if mods.contains(.control) { f |= KeyChord.control }
            let pressed = KeyChord(key: key, flags: f)
            let table: [(ContextKey, KeyAction?)] = [
                (.sheetProvider, .provider), (.sheetIsolation, .isolation), (.sheetMode, .mode(0)), (.sheetModel, .model), (.sheetEffort, .effort),
                (.sheetResume, .resume), (.sheetSchedule, .schedule), (.sheetCatchUp, scheduling ? .catchUp : nil), (.sheetAttach, .attach),
            ]
            if let hit = table.first(where: { $0.0.chord == pressed }) { return hit.1 }
            if mods == .option, scheduling, let digit, (1...4).contains(digit) { return .repeatKind(digit) }
            return nil
        }
        return nil
    }

    private func installKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let code = e.keyCode, flags = e.modifierFlags, chars = e.charactersIgnoringModifiers ?? ""
            let passThrough = MainActor.assumeIsolated { () -> Bool in
                guard let action = Self.classify(keyCode: code, flags: flags, chars: chars, step: step, resumeOpen: resumeOpen, queryEmpty: query.isEmpty, scheduling: repeating)
                else { return true }
                keyCount += 1
                keyEvent = KeyEvent(id: keyCount, action: action)
                return false
            }
            return passThrough ? e : nil
        }
    }

    private func perform(_ action: KeyAction) {
        switch action {
        case .up: move(-1)
        case .down: move(1)
        case .enter:
            if step == .project {
                let rows = entries
                if let e = rows[safe: min(cursor, rows.count - 1)] { pickProject(e.path) }
            } else if let s = sessions[safe: resumeCursor] {
                pickSession(s)
            }
        case .escape:
            if step == .project { query = "" } else { resumeOpen = false; focusToken += 1 }
        case .back: goBack()
        case .chooseFolder: chooseFolder()
        case .jump(let n): if let e = entries[safe: n - 1] { pickProject(e.path) }
        case .mode(let n):
            if n == 0 { cycleMode() } else if let m = modeList[safe: n - 1] { mode = m.0 }
        case .provider: cycleProvider()
        case .isolation: cycleIsolation()
        case .model: cycleModel()
        case .effort: cycleEffort()
        case .resume: toggleResume()
        case .schedule: toggleSchedule()
        case .catchUp: draft.catchUp.toggle()
        case .repeatKind(let n): if let k = Self.repeats[safe: n - 1] { setRepeat(k) }
        case .attach: pickFiles()
        case .star: starred.toggle()
        }
    }

    private func move(_ d: Int) {
        if step == .project {
            let n = entries.count
            if n > 0 { cursor = max(0, min(n - 1, min(cursor, n - 1) + d)) }
        } else {
            let n = min(sessions.count, 30)
            if n > 0 { resumeCursor = max(0, min(n - 1, resumeCursor + d)) }
        }
    }

    private func next<T: Equatable>(_ items: [T], after cur: T) -> T {
        items[((items.firstIndex(of: cur) ?? -1) + 1) % items.count]
    }

    private func cycleIsolation() { isolation = next(Isolation.allCases.filter(available), after: isolation) }
    private func cycleMode() { if !modeList.isEmpty { mode = next(modeList.map(\.0), after: mode) } }
    /// A long list (opencode) opens the searchable picker; a short one still cycles.
    private func cycleModel() {
        if ModelPicker.isLong(modelList.count) { modelPickerOpen.toggle() } else { modelId = next(modelList.map(\.0), after: modelId) }
    }
    private func cycleEffort() { effort = next(effortList, after: effort) }

    private func toggleResume() {
        resumeOpen.toggle()
        if resumeOpen { resumeCursor = resume.flatMap { r in sessions.firstIndex { $0.id == r.id } } ?? 0 } else { focusToken += 1 }
    }

    private func pickSession(_ s: SessionInfo) {
        resume = resume?.id == s.id ? nil : s
        if resume != nil { scheduling = false }
        resumeOpen = false
        focusToken += 1
    }

    private func toggleSchedule() {
        if scheduling { scheduling = false; focusToken += 1 } else { turnScheduleOn() }
    }

    private func turnScheduleOn() {
        resume = nil
        resumeOpen = false
        scheduling = true
        whenText = ScheduleDraft.defaultSpec(.weekdays)
        draft.apply(typed: whenText)
        DispatchQueue.main.async { whenFocused = true }
    }

    private func setRepeat(_ k: ScheduleDraft.Repeat) {
        let keepTime = draft.clock != nil ? draft.time : "09:00"
        whenText = ScheduleDraft.defaultSpec(k, time: keepTime)
        draft.apply(typed: whenText)
        whenFocused = true
    }

    // MARK: Actions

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
        var name = defaultScheduleName
        let taken = Set(model.store.schedules.map { $0.name.lowercased() })
        var n = 2
        let base = name
        while taken.contains(name.lowercased()) { name = "\(base)-\(n)"; n += 1 }
        let s = Schedule(name: name, prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines), projectPath: project,
                         spec: spec, isolation: isolation, model: modelId == "default" ? nil : modelId, mode: mode.isEmpty ? nil : mode,
                         effort: effort == "default" ? nil : effort, catchUp: draft.catchUp, provider: provider.stored)
        model.store.schedules.append(s)
        // Made from it, so the prompt isn't kept as an unsent draft (`starting` stops onDisappear saving it).
        starting = true
        if linkOptions == nil { model.newAgentDraft = nil }
        dismiss()
        let when = s.nextRun().map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "never"
        model.showNotice("Scheduled \(name) · next run \(when). Find it under the Schedules filter.")
        model.overviewMode = .schedules
        model.selectedScheduleId = s.id
    }

    private func loadSessions(_ p: String) {
        listTask?.cancel()
        sessions = []
        sessionsError = nil
        loadingSessions = true
        let store = model.store
        let pid = provider
        listTask = Task {
            do {
                let list = try await withTimeout(seconds: 15) { try await store.listSessions(cwd: p, provider: pid) }
                guard !Task.isCancelled, project == p, provider == pid else { return }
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
        guard providerFeatures.sessionLog, let sid, let s = sessions.first(where: { $0.sessionId == sid }) else { return }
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
        panel.directoryURL = URL(fileURLWithPath: ProjectIndex.defaultRoot)
        // Not runModal: this runs inside a SwiftUI update, and a modal loop there leaves the panel behind the sheet.
        let done: (NSApplication.ModalResponse) -> Void = { r in
            if r == .OK, let url = panel.url { pickProject(url.path) }
        }
        DispatchQueue.main.async {
            if let w = NSApp.keyWindow { panel.beginSheetModal(for: w, completionHandler: done) } else { panel.begin(completionHandler: done) }
        }
    }

    /// `whenFree`: created planned and queued, so it starts once no other agent in its repo is busy.
    private func start(planOnly: Bool = false, whenFree: Bool = false) {
        guard let project else { return }
        starting = true
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let msg = planOnly || attachments.isEmpty ? nil : Attachment.compose(text, attachments)
        let req = NewAgentRequest(prompt: text, projectPath: project,
                                  isolation: resume == nil ? isolation : .sameDirectory,
                                  mode: mode.isEmpty ? nil : mode, model: modelId == "default" ? nil : modelId,
                                  effort: effort == "default" ? nil : effort,
                                  resumeSessionId: resume?.sessionId, title: resume?.title ?? linkOptions?.title, planOnly: planOnly,
                                  blocks: msg?.blocks, display: msg?.display, provider: provider.rawValue)
        let star = starred
        let linkTag = linkOptions?.tag
        // The sheet closes before the agent exists, so the text stays as the draft until it does: a failed start
        // shows its error and the next ⌘N still has the prompt. A link's sheet leaves the earlier draft alone.
        let keep: String? = linkOptions == nil && !text.isEmpty ? prompt : nil
        if linkOptions == nil { model.newAgentDraft = keep }
        dismiss()
        // Stay where you are (Review, Board, expanded view...); the new card is highlighted in Overview.
        Task {
            if let a = await model.store.create(req, keepSelection: true) {
                if keep != nil, model.newAgentDraft == keep { model.newAgentDraft = nil }
                if star { model.store.setBookmarked(a.id, true) }
                if let tag = linkTag { model.store.setTag(a.id, tag) }
                if whenFree { model.store.startWhenFree(a) }
                // Only highlight it where its card is shown; elsewhere the cursor change would pull you to Agents.
                if model.overviewMode == .agents, !model.reviewOpen, model.expandedId == nil { model.overviewCursor = a.id }
            }
        }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
