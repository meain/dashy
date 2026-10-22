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
        let root = s.parent ?? s
        return model.isActive && model.mode == .focus && model.store.selectedId == root.id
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

// MARK: - Menu bar

struct MenuBarLabel: View {
    let model: AppModel
    var body: some View {
        // Same number as the Dock badge: requests waiting on you.
        let n = model.store.allPending.count
        HStack(spacing: 3) {
            Image(systemName: n > 0 ? "circle.hexagongrid.fill" : "circle.hexagongrid")
            if n > 0 { Text("\(n)") }
        }
    }
}

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let needs = model.store.ordered.filter { $0.state == .needsYou || $0.state == .error }
        let working = model.store.ordered.filter { $0.state == .working || $0.state == .connecting }
        let done = model.store.ordered.filter { $0.state == .unread }
        VStack(alignment: .leading, spacing: 2) {
            if !needs.isEmpty {
                header("Needs you")
                ForEach(Array(needs.prefix(9).enumerated()), id: \.element.id) { i, a in
                    row(a, trailing: "⌘\(i + 1)", subtitle: a.activityLine).keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                }
                Divider().padding(.vertical, 4)
            }
            if !working.isEmpty {
                header("Working · \(working.count)")
                ForEach(working.prefix(8)) { a in
                    row(a, trailing: a.usage.map { "\(Int($0.fraction * 100))%" } ?? "", subtitle: nil)
                }
                Divider().padding(.vertical, 4)
            }
            if !done.isEmpty {
                header("Done · \(done.count)")
                ForEach(done.prefix(5)) { a in row(a, trailing: "", subtitle: nil) }
                Divider().padding(.vertical, 4)
            }
            if model.store.agents.isEmpty {
                Text("No agents").foregroundStyle(.secondary).padding(8)
            }
            menuButton("New agent…", shortcut: "⌘N") { activate(); model.showNewAgent = true }
            menuButton("Open Dashy", shortcut: "") { activate() }
            Divider().padding(.vertical, 4)
            menuButton("Quit Dashy", shortcut: "⌘Q") { NSApp.terminate(nil) }
        }
        .padding(6)
        .frame(width: 360)
    }

    private func activate() {
        NSApp.activate()
        // The main window is the one titled "Dashy"; a pop-out terminal doesn't count.
        if let main = NSApp.windows.first(where: { $0.title == "Dashy" && $0.canBecomeMain }) {
            main.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
    }

    private func header(_ s: String) -> some View {
        Text(s.uppercased()).font(Typo.ui(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 2)
    }

    private func row(_ a: AgentSession, trailing: String, subtitle: String?) -> some View {
        Button {
            activate()
            model.focus(a)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                StateDot(state: a.state).padding(.top, 4)
                VStack(alignment: .leading, spacing: 1) {
                    Text(a.title).font(Typo.ui(size: 13)).lineLimit(1)
                    if let subtitle { Text(subtitle).font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer()
                Text(trailing).font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowStyle())
    }

    private func menuButton(_ title: String, shortcut: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).font(Typo.ui(size: 13))
                Spacer()
                Text(shortcut).font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowStyle())
    }
}

struct MenuRowStyle: ButtonStyle {
    @ViewState private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(hover ? Color.white : .primary)
            .background(hover ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 6))
            .onHover { hover = $0 }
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
            Section("Notifications") {
                Toggle("Notify when an agent needs me or finishes", isOn: $store.settings.notifications)
            }
            Section("Archived agents") {
                if store.archived.isEmpty { Text("None").foregroundStyle(.secondary) }
                ForEach(store.archived) { r in
                    HStack {
                        Text(r.title)
                        Text(r.projectName).foregroundStyle(.secondary)
                        Spacer()
                        Button("Restore") { store.unarchive(r.id) }
                    }
                }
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
