import AppKit
import DashyCore
import SwiftUI
import UserNotifications

/// Actionable notifications, Dock badge. Only active when running from the .app bundle.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    let model: AppModel
    /// Per-question categories that are still on screen; all are re-registered together.
    private var questionCategories: [String: [UNNotificationAction]] = [:]
    /// Request ids we posted notifications for, to clear them once answered anywhere.
    private var posted: Set<String> = []

    init(model: AppModel) {
        self.model = model
    }

    private var center: UNUserNotificationCenter? {
        // UNUserNotificationCenter traps without a bundle identifier (e.g. `swift run`).
        Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    }

    func start() {
        let store = model.store
        let previousPending = store.onPending
        store.onPending = { [weak self] s, p in
            previousPending?(s, p)
            self?.pending(s, p)
        }
        let previousEnd = store.onTurnEnd
        store.onTurnEnd = { [weak self] s, stop in
            previousEnd?(s, stop)
            self?.turnEnded(s, stop)
        }
        store.onNotify = { [weak self] s, title, body, level in self?.agentNotification(s, title, body, level) }
        store.onScheduleAlert = { [weak self] sid, s, title, body in self?.scheduleNotification(sid, s, title, body) }
        trackBadge()
        trackActivity()
        guard let center else { return }
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        center.setNotificationCategories(baseCategories)
    }

    private var baseCategories: Set<UNNotificationCategory> {
        [
            UNNotificationCategory(identifier: "permission", actions: [
                UNNotificationAction(identifier: "allow", title: "Allow"),
                UNNotificationAction(identifier: "always", title: "Always"),
                UNNotificationAction(identifier: "deny", title: "Deny", options: [.destructive]),
            ], intentIdentifiers: []),
            UNNotificationCategory(identifier: "permission-once", actions: [
                UNNotificationAction(identifier: "allow", title: "Allow"),
                UNNotificationAction(identifier: "deny", title: "Deny", options: [.destructive]),
            ], intentIdentifiers: []),
            UNNotificationCategory(identifier: "done", actions: [
                UNTextInputNotificationAction(identifier: "reply", title: "Reply", options: [],
                                              textInputButtonTitle: "Send", textInputPlaceholder: "Message Claude…"),
            ], intentIdentifiers: []),
            UNNotificationCategory(identifier: "open", actions: [], intentIdentifiers: []),
        ]
    }

    /// Update the badge whenever the pending requests change (it reads only those), instead of polling
    /// every second, which woke the main thread even with nothing running. Re-armed on every change.
    private func trackBadge() {
        withObservationTracking { updateBadge() } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.trackBadge() } }
        }
    }

    /// Feed the Session tab's Attention lane: note each agent's state now and again after any change.
    private func trackActivity() {
        withObservationTracking { model.store.recordActivity() } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.trackActivity() } }
        }
    }

    private func updateBadge() {
        let pending = model.store.allPending
        // Unread board entries count too, so something waiting for a quiet moment still shows.
        let n = pending.count + model.store.unreadBoardCount
        let label = n > 0 ? "\(n)" : nil
        if NSApp.dockTile.badgeLabel != label { NSApp.dockTile.badgeLabel = label }
        // Answered in the app (or cancelled): take the notification down.
        let live = Set(pending.map(\.1.id))
        let stale = posted.subtracting(live)
        guard !stale.isEmpty else { return }
        posted.subtract(stale)
        center?.removeDeliveredNotifications(withIdentifiers: Array(stale))
        for id in stale { questionCategories["question-\(id)"] = nil }
        registerCategories()
    }

    private func registerCategories() {
        center?.setNotificationCategories(baseCategories.union(questionCategories.map {
            UNNotificationCategory(identifier: $0.key, actions: $0.value, intentIdentifiers: [])
        }))
    }

    /// Don't notify about what you're already looking at.
    private func isWatching(_ s: AgentSession) -> Bool {
        return model.isActive && model.isShowing(s)
    }

    /// The "Done" notification is also held back while Dashy is frontmost, unless Settings allows it.
    private func suppressDone(_ s: AgentSession) -> Bool {
        DoneNotifyPolicy.suppress(watching: isWatching(s), appActive: model.isActive,
                                  allowFocused: model.store.settings.notifiesDoneWhileFocused)
    }

    /// The Settings sound for a notification that is about to be posted (needs you, done, or one an agent asked
    /// for): the system default rides on the notification, a custom sound is played here, Silent does neither.
    private func applySound(to content: UNMutableNotificationContent) {
        let setting = model.store.settings.notificationSound
        if NotificationSound.usesDefault(setting) {
            content.sound = .default
        } else {
            NotificationSound.play(setting)
        }
    }

    private func pending(_ s: AgentSession, _ p: PendingRequest) {
        guard model.store.settings.notifications, !isWatching(s), let center else { return }
        let root = s.parent ?? s
        let content = UNMutableNotificationContent()
        content.title = root.title
        content.userInfo = ["agent": s.id.uuidString, "root": root.id.uuidString, "request": p.id]
        applySound(to: content)
        switch p.kind {
        case .permission(let r):
            content.body = p.isPlanApproval ? "Plan ready — start implementing?" : p.summary
            content.categoryIdentifier = r.options.contains { $0.kind == .allowAlways } && !p.isPlanApproval
                ? "permission" : "permission-once"
        case .question(let f):
            content.body = f.questions.first?.question ?? f.message
            if f.questions.count == 1, let q = f.questions.first, !q.multiSelect, q.options.count <= 3 {
                let cat = "question-\(p.id)"
                let actions: [UNNotificationAction] = q.options.enumerated().map {
                    UNNotificationAction(identifier: "opt-\($0.offset)", title: $0.element.label)
                } + [UNTextInputNotificationAction(identifier: "other", title: "Other…", options: [],
                                                   textInputButtonTitle: "Send", textInputPlaceholder: "Your answer")]
                questionCategories[cat] = actions
                registerCategories()
                content.categoryIdentifier = cat
            } else {
                content.subtitle = "Open to answer"
                content.categoryIdentifier = "open"
            }
        case .form(let f):
            content.body = f.message.isEmpty ? "Needs input" : f.message
            content.categoryIdentifier = "open"
        case .url(let m, _):
            content.body = m
            content.categoryIdentifier = "open"
        }
        posted.insert(p.id)
        center.add(UNNotificationRequest(identifier: p.id, content: content, trigger: nil))
    }

    /// A notification the agent asked for through the `dashy` tools. Clicking it focuses the agent.
    private func agentNotification(_ s: AgentSession, _ title: String, _ body: String, _ level: String) {
        guard model.store.settings.notifications, !isWatching(s), let center else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = level == "info" ? "" : level == "warn" ? "Warning" : "Error"
        content.body = body
        content.categoryIdentifier = "open"
        content.userInfo = ["agent": s.id.uuidString, "root": (s.parent ?? s).id.uuidString]
        applySound(to: content)
        center.add(UNNotificationRequest(identifier: "agent-\(s.id)-\(UUID().uuidString)", content: content, trigger: nil))
    }

    /// A scheduled run failed or was skipped. With an agent, clicking opens it; without, it opens the schedule.
    private func scheduleNotification(_ sid: UUID, _ s: AgentSession?, _ title: String, _ body: String) {
        if let s { agentNotification(s, title, body, "warn"); return }
        guard model.store.settings.notifications, let center else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = "Warning"
        content.body = body
        content.categoryIdentifier = "open"
        content.userInfo = ["schedule": sid.uuidString]
        applySound(to: content)
        center.add(UNNotificationRequest(identifier: "schedule-\(sid)-\(UUID().uuidString)", content: content, trigger: nil))
    }

    private func turnEnded(_ s: AgentSession, _ stop: StopReason) {
        guard model.store.settings.notifications, stop != .cancelled, s.inFlightPrompts == 0, !suppressDone(s),
              !s.isSubagent, let center else { return }
        let turn = s.turn
        Task {
            // The on-device summary is bounded by its own timeout; without one this doesn't wait.
            await s.summaryTask?.value
            guard s.turn == turn, s.inFlightPrompts == 0, !suppressDone(s) else { return }
            let content = UNMutableNotificationContent()
            content.title = s.title
            let last = s.entries.last { $0.kind == .agent }?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            content.body = s.turnSummary ?? (last.isEmpty ? "Finished" : String(last.prefix(240)))
            content.subtitle = stop == .endTurn ? "Done" : "Stopped: \(stop.rawValue)"
            content.categoryIdentifier = "done"
            content.userInfo = ["agent": s.id.uuidString, "root": s.id.uuidString]
            applySound(to: content)
            try? await center.add(UNNotificationRequest(identifier: "done-\(s.id)-\(s.turn)", content: content, trigger: nil))
        }
    }

    func clear(requestId: String) {
        center?.removeDeliveredNotifications(withIdentifiers: [requestId])
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void)
    {
        completionHandler([.banner, .sound, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void)
    {
        let info = response.notification.request.content.userInfo
        let agentId = (info["agent"] as? String).flatMap(UUID.init(uuidString:))
        let rootId = (info["root"] as? String).flatMap(UUID.init(uuidString:))
        let requestId = info["request"] as? String
        let action = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText
        let scheduleId = (info["schedule"] as? String).flatMap(UUID.init(uuidString:))
        Task { @MainActor in
            if agentId == nil, let scheduleId { NSApp.activate(); self.model.showSchedule(scheduleId); return }
            self.handle(action: action, agentId: agentId, rootId: rootId, requestId: requestId, text: text)
        }
        completionHandler()
    }

    private func session(_ id: UUID?) -> AgentSession? {
        guard let id else { return nil }
        for a in model.store.agents {
            if a.id == id { return a }
            if let c = a.descendant(id: id) { return c }
        }
        return nil
    }

    private func handle(action: String, agentId: UUID?, rootId: UUID?, requestId: String?, text: String?) {
        guard let s = session(agentId) else { return }
        let req = requestId.flatMap { rid in s.pending.first { $0.id == rid } }
        // A button on a notification whose request was already answered: nothing to do.
        if req == nil, requestId != nil, action != UNNotificationDefaultActionIdentifier { return }
        switch (action, req?.kind) {
        case ("allow", .permission(let r)?), ("always", .permission(let r)?):
            // "Allow" sends what the card's Approve does (on a plan that isn't the first allow-once).
            if let o = action == "allow" ? req!.approveOption
                : r.options.first(where: { $0.kind == .allowAlways }) ?? r.options.first(where: { $0.isAllow }) {
                s.answerPermission(req!.id, optionId: o.optionId)
            }
        case ("deny", .permission?):
            s.rejectPermission(req!.id)
        case (let a, .question(let f)?) where a.hasPrefix("opt-"):
            if let i = Int(a.dropFirst(4)), let q = f.questions.first, q.options.indices.contains(i) {
                var ans = QuestionAnswers()
                ans.select(q, q.options[i].label)
                s.answerQuestion(req!.id, form: f, answers: ans)
            }
        case ("other", .question(let f)?):
            if let q = f.questions.first, let text, !text.isEmpty {
                var ans = QuestionAnswers()
                ans.custom[q.key] = text
                s.answerQuestion(req!.id, form: f, answers: ans)
            }
        case ("reply", _):
            if let text, !text.trimmingCharacters(in: .whitespaces).isEmpty { s.send(text) }
        default:
            // Tapping the notification itself: bring the agent up.
            NSApp.activate()
            if let root = model.store.agent(rootId) { model.focus(root) }
        }
    }
}

// MARK: - Settings

struct AppearanceSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let fs = FontSettings.shared
        let uiFamilies = Self.withCurrent(fs.uiFamilies, fs.uiFamily)
        let monoFamilies = Self.withCurrent(fs.monoFamilies, fs.monoFamily)
        Section("Appearance") {
            Picker("Interface font", selection: Binding(get: { fs.uiFamily ?? "" },
                                                        set: { model.setFonts(ui: .some($0.isEmpty ? nil : $0)) })) {
                Text("System (SF Pro)").tag("")
                Divider()
                ForEach(uiFamilies, id: \.self) { Text($0).tag($0) }
            }
            Picker("Code & terminal font", selection: Binding(get: { fs.monoFamily ?? "" },
                                                              set: { model.setFonts(mono: .some($0.isEmpty ? nil : $0)) })) {
                Text("System (SF Mono)").tag("")
                Divider()
                ForEach(monoFamilies, id: \.self) { Text($0).tag($0) }
            }
            .disabled(fs.monoFollowsUI)
            Toggle("Use the interface font for code and terminals too", isOn: Binding(get: { fs.monoFollowsUI },
                                                                                      set: { model.setFonts(follow: $0) }))
                .toggleStyle(DashyCheckboxStyle())
            Picker("Interface weight", selection: Binding(get: { fs.uiWeight }, set: { model.setFontWeights(ui: $0) })) {
                ForEach(FontWeightChoice.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("Code & terminal weight", selection: Binding(get: { fs.monoWeight }, set: { model.setFontWeights(mono: $0) })) {
                ForEach(FontWeightChoice.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .disabled(fs.monoFollowsUI)
            HStack {
                Text("Text size")
                Slider(value: Binding(get: { fs.scale }, set: { model.setFonts(scale: ($0 * 20).rounded() / 20) }),
                       in: FontSettings.scaleRange)
                Text("\(Int((fs.scale * 100).rounded()))%").monospacedDigit().frame(width: 44, alignment: .trailing)
                Button("Reset") { model.setFonts(ui: .some(nil), mono: .some(nil), scale: 1); model.setFontWeights(ui: .regular, mono: .regular) }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Two goroutines can both see the token as expired.").font(Typo.ui(size: 13))
                Text("if tok.ExpiresWithin(m.skew) { … }").font(Typo.mono(size: 12))
            }
            .padding(.vertical, 2)
            Text("⌘+ / ⌘− / ⌘0 change the size from anywhere.").font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { fs.loadFamilies() }
    }

    /// Until the font list has loaded, still offer the chosen family so the picker shows it.
    private static func withCurrent(_ families: [String], _ current: String?) -> [String] {
        guard let current, !families.contains(current) else { return families }
        return [current] + families
    }
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case appearance, agents, ai, voice, links, notifications, shortcuts, remote, system, health, debugging
    var id: String { rawValue }

    var title: String {
        switch self {
        case .appearance: "Appearance"
        case .agents: "Agents"
        case .ai: "Replies & AI"
        case .voice: "Voice"
        case .links: "Links"
        case .notifications: "Notifications"
        case .shortcuts: "Shortcuts"
        case .remote: "Remote"
        case .system: "System"
        case .health: "Health"
        case .debugging: "Debugging"
        }
    }

    var icon: String {
        switch self {
        case .appearance: "textformat"
        case .agents: "cpu"
        case .ai: "sparkles"
        case .voice: "speaker.wave.2"
        case .links: "link"
        case .notifications: "bell"
        case .shortcuts: "keyboard"
        case .remote: "iphone"
        case .system: "gearshape"
        case .health: "checkmark.shield"
        case .debugging: "ladybug"
        }
    }

    /// Words the sidebar search matches besides the title.
    var keywords: String {
        switch self {
        case .appearance: "font text size scale code terminal chat rail minimap ticks"
        case .agents: "adapter claude cli path mode model effort isolation workspace worktree folder compact compaction idle cache"
        case .ai: "quick reply chips prompts on-device summaries names apple intelligence"
        case .voice: "read aloud listen speak speech tts voice speed preview highlight follow samantha"
        case .links: "rules groups regex title lookup gh github jira confluence cli status chips fetch hide"
        case .notifications: "notify sound alert"
        case .shortcuts: "keyboard keys keybindings hotkeys cheat sheet notes review chat"
        case .remote: "phone android mobile pair qr tailscale port devices revoke"
        case .system: "menu bar hotkey shortcut keep awake power sleep notes vim"
        case .health: "health doctor permissions calendar reminders contacts photos accessibility screen recording full disk access automation folders desktop documents downloads node adapter claude sign in login project roots local network notifications apple intelligence"
        case .debugging: "freeze hang stall slow watchdog debug logs sample agent instructions"
        }
    }

    static func matching(_ query: String) -> [SettingsPage] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return allCases }
        return allCases.filter { ($0.title + " " + $0.keywords).lowercased().contains(q) }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    private func linkRuleBinding(_ id: UUID, _ key: WritableKeyPath<LinkRule, String>) -> Binding<String> {
        Binding {
            model.store.settings.effectiveLinkRules.first { $0.id == id }?[keyPath: key] ?? ""
        } set: { value in
            var rules = model.store.settings.effectiveLinkRules
            guard let i = rules.firstIndex(where: { $0.id == id }) else { return }
            rules[i][keyPath: key] = value
            model.store.settings.linkRules = rules
        }
    }

    private func moveLinkRule(_ id: UUID, by delta: Int) {
        var rules = model.store.settings.effectiveLinkRules
        guard let i = rules.firstIndex(where: { $0.id == id }), rules.indices.contains(i + delta) else { return }
        rules.swapAt(i, i + delta)
        model.store.settings.linkRules = rules
    }

    @ViewState private var page: SettingsPage = .appearance
    @ViewState private var query = ""

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Palette.line).frame(width: 1)
            pageContent
        }
        .frame(width: 760, height: 560)
        .onAppear { takePageRequest() }
        .onChange(of: model.settingsPageRequest) { takePageRequest() }
    }

    /// The command palette asks for a page by name.
    private func takePageRequest() {
        guard let p = model.settingsPageRequest else { return }
        page = p
        model.settingsPageRequest = nil
    }

    private var sidebar: some View {
        let pages = SettingsPage.matching(query)
        return VStack(alignment: .leading, spacing: 2) {
            TextField("Search settings", text: $query)
                .textFieldStyle(.plain)
                .font(Typo.ui(size: 12))
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                .onSubmit { if let first = pages.first { page = first } }
                .padding(.bottom, 6)
            ForEach(pages) { p in
                HStack(spacing: 7) {
                    Image(systemName: p.icon).font(Typo.ui(size: 11)).frame(width: 14)
                    Text(p.title).font(Typo.ui(size: 12.5))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .foregroundStyle(page == p ? Color.white : Color.primary)
                .background(RoundedRectangle(cornerRadius: 6).fill(page == p ? Color.accentColor : Color.clear))
                .contentShape(Rectangle())
                .onTapGesture { page = p }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(width: 170)
    }

    @ViewBuilder private var pageContent: some View {
        switch page {
        case .appearance: appearancePage
        case .agents: agentsPage
        case .ai: aiPage
        case .voice: VoicePage()
        case .links: linksPage
        case .notifications: notificationsPage
        case .shortcuts: ShortcutsPage()
        case .remote: RemotePage()
        case .system: systemPage
        case .health: HealthPage()
        case .debugging: DebuggingPage()
        }
    }

    @ViewBuilder private var appearancePage: some View {
        @Bindable var store = model.store
        Form {
            AppearanceSection()
            Section("Chat") {
                HStack(spacing: 8) {
                    Toggle(isOn: Binding(get: { store.settings.showsChatRail }, set: { store.settings.chatRail = $0 ? nil : false })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Chat rail")
                            Text("A tick per message on the chat's edge, to jump around long chats.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(DashyCheckboxStyle())
                    Spacer(minLength: 0)
                    SettingInfoButton { ChatRailPreview(on: store.settings.showsChatRail) }
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var agentsPage: some View {
        @Bindable var store = model.store
        Form {
            Section("Agent") {
                pathField("Adapter (claude-agent-acp)", text: Binding(get: { store.settings.adapterPath ?? "" },
                                                                      set: { store.settings.adapterPath = $0.isEmpty ? nil : $0 }),
                          detected: ToolDiscovery.adapter(override: store.settings.adapterPath))
                pathField("Claude CLI", text: Binding(get: { store.settings.claudePath ?? "" },
                                                      set: { store.settings.claudePath = $0.isEmpty ? nil : $0 }),
                          detected: ToolDiscovery.claude(override: store.settings.claudePath))
                Picker("Default mode", selection: Binding(get: { store.settings.defaultMode ?? "acceptEdits" },
                                                          set: { store.settings.defaultMode = $0 })) {
                    ForEach(NewAgentSheet.modes, id: \.0) { Text($0.1).tag($0.0) }
                }
                Picker("Default model", selection: Binding(get: { store.settings.defaultModel ?? "default" },
                                                           set: { store.settings.defaultModel = $0 == "default" ? nil : $0 })) {
                    ForEach(NewAgentSheet.models, id: \.0) { Text($0.1).tag($0.0) }
                }
                Picker("Default effort", selection: Binding(get: { store.settings.defaultEffort ?? "default" },
                                                            set: { store.settings.defaultEffort = $0 == "default" ? nil : $0 })) {
                    ForEach(NewAgentSheet.efforts, id: \.self) { Text($0).tag($0) }
                }
                Toggle("Focus mode for all agents", isOn: Binding(get: { store.settings.focusAll == true },
                                                                  set: { store.setFocusAll($0) }))
                Picker("Quick agent waits", selection: Binding(get: { store.settings.quickStartCountdown ?? 10 },
                                                               set: { store.settings.quickStartCountdown = $0 })) {
                    Text("Starts at once").tag(0)
                    ForEach([3, 5, 10, 15, 30], id: \.self) { Text("\($0) seconds").tag($0) }
                }
                Picker("Default isolation", selection: Binding(get: { store.settings.defaultIsolation.flatMap(Isolation.init(rawValue:)) ?? .sameDirectory },
                                                               set: { store.settings.defaultIsolation = $0.rawValue })) {
                    ForEach(Isolation.allCases) { Text($0.label).tag($0) }
                }
            }
            Section("Project environment") {
                Toggle("Start agents in the project's direnv environment", isOn: Binding(get: { store.settings.direnvEnv != false },
                                                                                          set: { store.settings.direnvEnv = $0 ? nil : false }))
                Text("Runs `direnv export json` in the agent's folder (nix flakes, `use nix`, anything in the `.envrc`) and gives the result to the agent's commands. Dashy's own git and jj calls use it too once an agent in that project has loaded it. A blocked `.envrc` needs your `direnv allow`, which the agent card offers.")
                    .font(.caption).foregroundStyle(.secondary)
                if let off = store.settings.direnvOffRoots, !off.isEmpty {
                    ForEach(off, id: \.self) { root in
                        HStack {
                            Text(root).font(Typo.mono(size: 11)).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Use direnv again") { let rest = off.filter { $0 != root }; store.settings.direnvOffRoots = rest.isEmpty ? nil : rest }
                        }
                    }
                }
            }
            Section("Dashy tools") {
                Toggle("Give agents the dashy tools (status line, widgets, notifications)", isOn: Binding(get: { store.settings.dashyTools != false },
                                                                                                          set: { store.settings.dashyTools = $0 ? nil : false }))
                Text("An MCP server named `dashy`. It is passed when an agent starts or resumes, so running agents get it the next time they are resumed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Idle compaction") {
                Toggle("Compact idle agents", isOn: Binding(get: { store.settings.idleCompaction != false },
                                                            set: { store.settings.idleCompaction = $0 ? nil : false }))
                Picker("Only when the context is above", selection: Binding(get: { store.settings.idleCompactionMinTokens ?? 100_000 },
                                                                            set: { store.settings.idleCompactionMinTokens = $0 == 100_000 ? nil : $0 })) {
                    ForEach([50_000, 100_000, 150_000, 200_000, 300_000, 500_000], id: \.self) { Text(CompactionText.tokens($0)).tag($0) }
                }
                .disabled(store.settings.idleCompaction == false)
                Toggle("Show a countdown on the card", isOn: Binding(get: { store.settings.idleCompactionCountdown != false },
                                                                     set: { store.settings.idleCompactionCountdown = $0 ? nil : false }))
                    .disabled(store.settings.idleCompaction == false)
                Toggle("Ask for the 1-hour cache for agents on the 5-minute one", isOn: Binding(get: { store.settings.forceOneHourCache == true },
                                                                                                   set: { store.settings.forceOneHourCache = $0 ? true : nil }))
                Text("Just before an agent's 1-hour prompt cache runs out (54 minutes after its last request), Dashy compacts its conversation, so your next message reads a short summary instead of rewriting the whole history. Every compaction can be undone from the card or the chat, which brings the full history back in a new session. Agents on an API key or usage credits get the 5-minute cache and are skipped unless you ask for the 1-hour one, which costs more per cache write. It applies to agents started or resumed after you change it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Workspaces") {
                TextField("Folder for new jj workspaces / git worktrees",
                          text: Binding(get: { store.settings.workspacesRoot ?? "" },
                                        set: { store.settings.workspacesRoot = $0.isEmpty ? nil : $0 }),
                          prompt: Text("next to the repository"))
                Text("A workspace for repo `~/dev/acme/api` named `fix` goes to `<folder>/acme/api-fix`, or `~/dev/acme/api-fix` when empty.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ProjectRootsSection()
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var aiPage: some View {
        @Bindable var store = model.store
        Form {
            Section("On-device AI") {
                Toggle("One-line summaries on cards", isOn: Binding(get: { store.settings.aiSummariesEnabled },
                                                                    set: { store.settings.onDeviceSummaries = $0 }))
                Toggle("Suggested quick reply pills", isOn: Binding(get: { store.settings.aiRepliesEnabled },
                                                                    set: { store.settings.onDeviceReplies = $0 }))
                Toggle("Workspace names", isOn: Binding(get: { store.settings.aiNamesEnabled },
                                                        set: { store.settings.onDeviceNames = $0 }))
                Toggle("Fork names", isOn: Binding(get: { store.settings.aiForkNamesEnabled },
                                                   set: { store.settings.onDeviceForkNames = $0 }))
                Text("Fork names: the versions of a conversation and cards made by forking get a short name from the on-device model, after the first reply. Off keeps Claude's own name for a fork, the original with \"(fork)\" after it.")
                    .font(.caption).foregroundStyle(.secondary)
                Text(Summarizer.isAvailable
                     ? "Written by Apple's on-device model; nothing leaves your Mac."
                     : "Needs macOS 26 or later with Apple Intelligence turned on. Until then cards show the agent's reply as is.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Quick replies") {
                Toggle("Show quick replies on cards", isOn: Binding(get: { store.settings.quickRepliesEnabled },
                                                                    set: { store.settings.quickRepliesShown = $0 ? nil : false }))
            }
            ForEach([QuickReplyChip.When.working, .idle], id: \.self) { when in
                Section(when == .working ? "Quick replies while working" : "Quick replies when finished or idle") {
                    let chips = store.settings.quickReplyChips.filter { $0.when == when }
                    ForEach(chips) { chip in
                        HStack(spacing: 6) {
                            TextField("", text: chipBinding(chip.id, \.label), prompt: Text("Label"))
                                .labelsHidden().multilineTextAlignment(.leading).frame(width: 130)
                            TextField("", text: chipBinding(chip.id, \.prompt), prompt: Text("Message"), axis: .vertical)
                                .labelsHidden().multilineTextAlignment(.leading).lineLimit(1...3)
                            IconButton("chevron.up", help: "Move up", size: .small) { moveChip(chip.id, by: -1) }
                                .disabled(chip.id == chips.first?.id)
                            IconButton("chevron.down", help: "Move down", size: .small) { moveChip(chip.id, by: 1) }
                                .disabled(chip.id == chips.last?.id)
                            IconButton("xmark", help: "Delete", size: .small) { store.settings.editQuickReplies { $0.removeAll { $0.id == chip.id } } }
                        }
                    }
                    Button("Add reply") {
                        store.settings.editQuickReplies { $0.append(QuickReplyChip(label: "", prompt: "", when: when)) }
                    }
                    .controlSize(.small)
                }
            }
            Section {
                HStack {
                    Text("The chips that slide up when you hover a card. Rows with an empty label or message are hidden. Stop is always first while working.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset to defaults") { store.settings.resetQuickReplies() }
                        .controlSize(.small).disabled(store.settings.quickReplies == nil && store.settings.chipPrompts == nil)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func chipBinding(_ id: String, _ key: WritableKeyPath<QuickReplyChip, String>) -> Binding<String> {
        Binding(get: { model.store.settings.quickReplyChips.first { $0.id == id }?[keyPath: key] ?? "" },
                set: { v in model.store.settings.editQuickReplies { list in
                    if let i = list.firstIndex(where: { $0.id == id }) { list[i][keyPath: key] = v }
                } })
    }

    /// Swaps a chip with its neighbour in the same group.
    private func moveChip(_ id: String, by step: Int) {
        model.store.settings.editQuickReplies { list in
            guard let i = list.firstIndex(where: { $0.id == id }) else { return }
            var j = i + step
            while list.indices.contains(j), list[j].when != list[i].when { j += step }
            if list.indices.contains(j) { list.swapAt(i, j) }
        }
    }

    @ViewBuilder private var linksPage: some View {
        @Bindable var store = model.store
        Form {
            Section("Groups") {
                let rules = store.settings.effectiveLinkRules
                ForEach(rules) { rule in
                    HStack(spacing: 6) {
                        TextField("Name", text: linkRuleBinding(rule.id, \.name)).frame(width: 120)
                        TextField("Regex", text: linkRuleBinding(rule.id, \.pattern))
                            .font(Typo.mono(size: 12))
                            .foregroundStyle(rule.isValid ? Color.primary : Palette.error)
                        IconButton("arrow.up", help: "Move up", size: .small) { moveLinkRule(rule.id, by: -1) }
                            .disabled(rules.first?.id == rule.id)
                        IconButton("arrow.down", help: "Move down", size: .small) { moveLinkRule(rule.id, by: 1) }
                            .disabled(rules.last?.id == rule.id)
                        IconButton("minus.circle", help: "Remove rule", size: .small) { store.settings.linkRules = rules.filter { $0.id != rule.id } }
                    }
                    .controlSize(.small)
                }
                HStack {
                    Text("Links in a conversation are listed under the first rule whose regex matches the URL; the rules' order is the groups' order. The rest go under Other.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Add") { store.settings.linkRules = rules + [LinkRule(name: "New", pattern: #"^https?://example\.com/"#)] }
                    Button("Reset") { store.settings.linkRules = nil }.disabled(store.settings.linkRules == nil)
                }
                .controlSize(.small)
            }
            Section("Title lookups") {
                Toggle("Look up titles and status", isOn: Binding(get: { store.settings.linkLookupsEnabled },
                                                                  set: { store.settings.lookupLinks = $0 }))
                    .toggleStyle(DashyCheckboxStyle())
                pathField("GitHub CLI (gh)", text: Binding(get: { store.settings.ghPath ?? "" },
                                                           set: { store.settings.ghPath = $0.isEmpty ? nil : $0 }),
                          detected: ToolDiscovery.gh(override: store.settings.ghPath),
                          missing: "Not found — GitHub links fall back to their URL label")
                pathField("Jira CLI (jira)", text: Binding(get: { store.settings.jiraPath ?? "" },
                                                           set: { store.settings.jiraPath = $0.isEmpty ? nil : $0 }),
                          detected: ToolDiscovery.jira(override: store.settings.jiraPath),
                          missing: "Not found — Jira links fall back to their ticket key")
                pathField("Confluence CLI (confluence)", text: Binding(get: { store.settings.confluencePath ?? "" },
                                                                       set: { store.settings.confluencePath = $0.isEmpty ? nil : $0 }),
                          detected: ToolDiscovery.confluence(override: store.settings.confluencePath),
                          missing: "Not found — Confluence links fall back to fetching the page")
                TextField("Jira site", text: Binding(get: { store.settings.jiraSite ?? "" },
                                                     set: { store.settings.jiraSite = $0.isEmpty ? nil : $0 }),
                          prompt: Text("any host with /browse/KEY-123"))
                Toggle("Fetch titles of other pages", isOn: Binding(get: { store.settings.lookupWeb ?? true },
                                                                    set: { store.settings.lookupWeb = $0 }))
                    .toggleStyle(DashyCheckboxStyle())
                Toggle("Show status next to PRs and tickets", isOn: Binding(get: { store.settings.showsLinkStatus },
                                                                           set: { store.settings.linkStatusChips = $0 }))
                    .toggleStyle(DashyCheckboxStyle())
                TextField("Hide links matching", text: Binding(get: { store.settings.linkHideRegex ?? "" },
                                                               set: { store.settings.linkHideRegex = $0.isEmpty ? nil : $0 }),
                          prompt: Text(#"^https?://localhost"#))
                    .font(Typo.mono(size: 12))
                Text("GitHub, Jira and Confluence titles come from your own gh, jira and confluence logins; only the link is passed to them. Other pages are fetched over HTTP, so switch that off to keep links from being visited.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var systemPage: some View {
        @Bindable var store = model.store
        Form {
            Section("Menu bar") {
                let bar = AppDelegate.shared.menuBar!
                HotKeyRecorder(keyCode: bar.hotKeyCode, modifiers: bar.hotKeyModifiers) { bar.setHotKey(code: $0, modifiers: $1) }
                if bar.hotKeyFailed {
                    Text("\(HotKeyFormatter.string(keyCode: bar.hotKeyCode, modifiers: bar.hotKeyModifiers)) didn't register: another app probably owns it.")
                        .font(.caption).foregroundStyle(Palette.error)
                }
                Text("Global shortcut that opens the menu bar popover to find an agent and message it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Notes") {
                Toggle("Vim keys in the notes editor", isOn: Binding(get: { store.settings.vimNotes != false },
                                                                    set: { store.settings.vimNotes = $0 }))
                    .toggleStyle(DashyCheckboxStyle())
                Text("Normal, insert, visual and visual-line modes with motions, operators, text objects, / search and dot repeat. The caret is a line in insert mode and a block otherwise; a new note starts in insert mode.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Power") {
                Toggle("Keep the Mac awake while an agent is working or has background tasks", isOn: Binding(get: { store.settings.keepAwakeWhileWorking ?? false },
                                                                                       set: { store.settings.keepAwakeWhileWorking = $0; AppDelegate.shared.awake.update() }))
                    .toggleStyle(DashyCheckboxStyle())
                Text("Stops sleep from inactivity. Closing the lid still sleeps the Mac, and it can't wake a sleeping Mac for a schedule.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Also keep the screen on (no display sleep, no screensaver)", isOn: Binding(get: { store.settings.keepScreenOnWhileWorking ?? true },
                                                                                       set: { store.settings.keepScreenOnWhileWorking = $0; AppDelegate.shared.awake.update() }))
                    .toggleStyle(DashyCheckboxStyle())
                    .disabled(store.settings.keepAwakeWhileWorking != true)
                Text("The screensaver only starts when the display would idle, so holding the display on keeps it off. Turn this off to let the screen sleep or the screensaver run while the Mac stays awake.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var notificationsPage: some View {
        @Bindable var store = model.store
        Form {
            Section("Notifications") {
                Toggle("Notify when an agent needs me or finishes", isOn: $store.settings.notifications)
                Toggle("Also notify when an agent finishes while Dashy is focused", isOn: Binding(
                    get: { store.settings.notifiesDoneWhileFocused },
                    set: { store.settings.doneWhileFocused = $0 }))
                    .disabled(!store.settings.notifications)
                let sound = store.settings.notificationSound ?? ""
                Picker("Sound", selection: Binding(get: { sound }, set: { store.settings.notificationSound = $0.isEmpty ? nil : $0 })) {
                    Text("Default").tag("")
                    Text("Silent").tag(NotificationSound.silent)
                    Divider()
                    ForEach(NotificationSound.systemNames, id: \.self) { Text($0).tag($0) }
                    if NotificationSound.isPath(sound) {
                        Divider()
                        Text(URL(fileURLWithPath: sound).lastPathComponent).tag(sound)
                    }
                }
                HStack {
                    Button("Choose file…") { chooseSound() }
                    Button("Test") { NotificationSound.play(store.settings.notificationSound) }
                        .disabled(NotificationSound.usesDefault(store.settings.notificationSound))
                }
                .controlSize(.small)
                if NotificationSound.isPath(sound) {
                    Text(FileManager.default.isReadableFile(atPath: sound)
                         ? Format.tildify(sound) : "\(Format.tildify(sound)) not found — using the default sound")
                        .font(.caption)
                        .foregroundStyle(FileManager.default.isReadableFile(atPath: sound) ? Color.secondary : Palette.error)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func chooseSound() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio]
        panel.directoryURL = URL(fileURLWithPath: "/System/Library/Sounds")
        panel.message = "Choose a notification sound"
        if panel.runModal() == .OK, let url = panel.url {
            model.store.settings.notificationSound = url.path
            NotificationSound.play(url.path)
        }
    }

    private func pathField(_ label: String, text: Binding<String>, detected: String?,
                           missing: String = "Not found — run scripts/install-adapter.sh or set a path") -> some View
    {
        VStack(alignment: .leading, spacing: 3) {
            TextField(label, text: text, prompt: Text("auto-detect"))
            Text(detected.map { "Using \(Format.tildify($0))" } ?? missing)
                .font(.caption).foregroundStyle(detected == nil ? Palette.error : .secondary)
        }
    }
}
