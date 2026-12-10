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
                                              textInputButtonTitle: "Send", textInputPlaceholder: "Message the agent…"),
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
