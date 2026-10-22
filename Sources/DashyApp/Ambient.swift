import AppKit
import DashyCore
import SwiftUI
import UserNotifications

/// Actionable notifications, Dock badge. Only active when running from the .app bundle.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    let model: AppModel
    private var badgeTimer: Timer?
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
        badgeTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateBadge() }
        }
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

    private func updateBadge() {
        let pending = model.store.allPending
        let n = pending.count
        NSApp.dockTile.badgeLabel = n > 0 ? "\(n)" : nil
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

    private func pending(_ s: AgentSession, _ p: PendingRequest) {
        guard model.store.settings.notifications, !isWatching(s), let center else { return }
        let root = s.parent ?? s
        let content = UNMutableNotificationContent()
        content.title = root.title
        content.userInfo = ["agent": s.id.uuidString, "root": root.id.uuidString, "request": p.id]
        content.sound = .default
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

    private func turnEnded(_ s: AgentSession, _ stop: StopReason) {
        guard model.store.settings.notifications, stop != .cancelled, s.inFlightPrompts == 0, !isWatching(s),
              !s.isSubagent, let center else { return }
        let content = UNMutableNotificationContent()
        content.title = s.title
        let last = s.entries.last { $0.kind == .agent }?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        content.body = last.isEmpty ? "Finished" : String(last.prefix(240))
        content.subtitle = stop == .endTurn ? "Done" : "Stopped: \(stop.rawValue)"
        content.categoryIdentifier = "done"
        content.userInfo = ["agent": s.id.uuidString, "root": s.id.uuidString]
        center.add(UNNotificationRequest(identifier: "done-\(s.id)-\(s.turn)", content: content, trigger: nil))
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
        Task { @MainActor in
            self.handle(action: action, agentId: agentId, rootId: rootId, requestId: requestId, text: text)
        }
        completionHandler()
    }

    private func session(_ id: UUID?) -> AgentSession? {
        guard let id else { return nil }
        for a in model.store.agents {
            if a.id == id { return a }
            if let c = a.children.first(where: { $0.id == id }) { return c }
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
            let kind: PermissionOption.Kind = action == "allow" ? .allowOnce : .allowAlways
            if let o = r.options.first(where: { $0.kind == kind }) ?? r.options.first(where: { $0.isAllow }) {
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
    @ViewState private var uiFamilies: [String] = []
    @ViewState private var monoFamilies: [String] = []

    var body: some View {
        let fs = FontSettings.shared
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
            HStack {
                Text("Text size")
                Slider(value: Binding(get: { fs.scale }, set: { model.setFonts(scale: ($0 * 20).rounded() / 20) }),
                       in: FontSettings.scaleRange)
                Text("\(Int((fs.scale * 100).rounded()))%").monospacedDigit().frame(width: 44, alignment: .trailing)
                Button("Reset") { model.setFonts(ui: .some(nil), mono: .some(nil), scale: 1) }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Two goroutines can both see the token as expired.").font(Typo.ui(size: 13))
                Text("if tok.ExpiresWithin(m.skew) { … }").font(Typo.mono(size: 12))
            }
            .padding(.vertical, 2)
            Text("⌘+ / ⌘− / ⌘0 change the size from anywhere.").font(.caption).foregroundStyle(.secondary)
        }
        .onAppear {
            if uiFamilies.isEmpty { uiFamilies = FontSettings.uiFamilies }
            if monoFamilies.isEmpty { monoFamilies = FontSettings.monoFamilies }
        }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var store = model.store
        Form {
            AppearanceSection()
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
            }
            Section("Workspaces") {
                TextField("Folder for new jj workspaces / git worktrees",
                          text: Binding(get: { store.settings.workspacesRoot ?? "" },
                                        set: { store.settings.workspacesRoot = $0.isEmpty ? nil : $0 }),
                          prompt: Text("next to the repository"))
                Text("A workspace for repo `~/dev/acme/api` named `fix` goes to `<folder>/acme/api-fix`, or `~/dev/acme/api-fix` when empty.")
                    .font(.caption).foregroundStyle(.secondary)
            }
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
            SchedulesSection()
            Section("Power") {
                Toggle("Keep the Mac awake while an agent is working", isOn: Binding(get: { store.settings.keepAwakeWhileWorking ?? false },
                                                                                       set: { store.settings.keepAwakeWhileWorking = $0; AppDelegate.shared.awake.update() }))
                    .toggleStyle(DashyCheckboxStyle())
                Text("Stops sleep from inactivity. Closing the lid still sleeps the Mac, and it can't wake a sleeping Mac for a schedule.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Notifications") {
                Toggle("Notify when an agent needs me or finishes", isOn: $store.settings.notifications)
            }
        }
        .formStyle(.grouped)
        .frame(width: 580, height: 680)
    }

    private func pathField(_ label: String, text: Binding<String>, detected: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            TextField(label, text: text, prompt: Text("auto-detect"))
            Text(detected.map { "Using \(Format.tildify($0))" } ?? "Not found — run scripts/install-adapter.sh or set a path")
                .font(.caption).foregroundStyle(detected == nil ? Palette.error : .secondary)
        }
    }
}

struct SchedulesSection: View {
    @Environment(AppModel.self) private var model
    @ViewState private var expanded: Set<UUID> = []

    var body: some View {
        let store = model.store
        Section("Schedules") {
            if store.schedules.isEmpty {
                Text("None yet. Add one with `dashy-cli schedule add NAME --when \"weekdays 09:00\" --project DIR \"prompt\"`.")
                    .font(Typo.ui(size: 12)).foregroundStyle(.secondary)
            }
            ForEach(store.schedules) { s in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(s.name).font(Typo.ui(size: 13, weight: .semibold))
                        Text(s.spec).font(Typo.mono(size: 11.5)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Runs (\(store.runs(of: s.id).count))") {
                            if expanded.contains(s.id) { expanded.remove(s.id) } else { expanded.insert(s.id) }
                        }.buttonStyle(.dashy).controlSize(.small)
                        Button("Show") { model.showSchedule(s.id); NSApp.activate(ignoringOtherApps: true) }.buttonStyle(.dashy).controlSize(.small)
                        Button("Edit") { model.editingScheduleId = s.id }.buttonStyle(.dashy).controlSize(.small)
                        Button("Run now") { Task { await store.runSchedule(s.id, force: true) } }.buttonStyle(.dashy).controlSize(.small)
                        Button(s.enabled ? "Pause" : "Resume") { toggle(s) }.buttonStyle(.dashy).controlSize(.small)
                        Button("Remove") { store.schedules.removeAll { $0.id == s.id } }.buttonStyle(.dashy).controlSize(.small)
                    }
                    Text(s.prompt).font(Typo.ui(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                    Text(detail(s)).font(Typo.ui(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                    Toggle("If missed, run once when Dashy opens", isOn: Binding(get: { s.catchUp }, set: { model.setScheduleCatchUp(s.id, $0) }))
                        .toggleStyle(DashyCheckboxStyle()).font(Typo.ui(size: 11.5))
                    if expanded.contains(s.id) { runList(s) }
                }
                .padding(.vertical, 2)
            }
        }
    }

    @ViewBuilder private func runList(_ s: Schedule) -> some View {
        let runs = model.store.runs(of: s.id)
        VStack(alignment: .leading, spacing: 3) {
            if runs.isEmpty { Text("No runs yet").font(Typo.ui(size: 11.5)).foregroundStyle(.tertiary) }
            ForEach(runs.prefix(20)) { r in
                HStack(spacing: 8) {
                    Text(r.state).font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                    Text(r.title).font(Typo.ui(size: 12)).lineLimit(1)
                    Spacer()
                    Text(Format.ago(r.startedAt) + " ago").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                    Text(Format.cost(r.cost)).font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                    if !r.archived {
                        Button("Open") {
                            model.select(r.id)
                            NSApp.activate(ignoringOtherApps: true)
                            NSApp.windows.first { $0.title == "Dashy" }?.makeKeyAndOrderFront(nil)
                        }.buttonStyle(.dashy).controlSize(.small)
                    }
                }
            }
            if runs.count > 20 { Text("\(runs.count - 20) older runs").font(Typo.ui(size: 11)).foregroundStyle(.tertiary) }
        }
        .padding(.leading, 8).padding(.top, 2)
    }

    private func toggle(_ s: Schedule) {
        guard let i = model.store.schedules.firstIndex(where: { $0.id == s.id }) else { return }
        model.store.schedules[i].enabled.toggle()
        // Resuming doesn't replay what was due while it was paused.
        if model.store.schedules[i].enabled { model.store.schedules[i].cursor = Date() }
    }

    private func detail(_ s: Schedule) -> String {
        var parts = [Format.tildify(s.projectPath)]
        if let n = s.nextRun() { parts.append("next \(n.formatted(date: .abbreviated, time: .shortened))") } else if !s.enabled { parts.append("paused") }
        if let r = s.lastResult { parts.append("last: \(r)" + (s.lastRunAt.map { " \(Format.ago($0))" } ?? "")) }
        return parts.joined(separator: " · ")
    }
}
