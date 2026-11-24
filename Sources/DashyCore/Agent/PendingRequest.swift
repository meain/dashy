import Foundation

/// Something the agent is blocked on: a permission or an elicitation (AskUserQuestion or a form).
public struct PendingRequest: Identifiable, Sendable {
    public enum Kind: Sendable {
        case permission(RequestPermissionRequest)
        case question(QuestionForm)
        case form(GenericForm)
        case url(message: String, url: String)
    }

    public var id: String
    public var kind: Kind
    public var toolCallId: String?
    public var createdAt: Date

    public init(id: String = UUID().uuidString, kind: Kind, toolCallId: String?, createdAt: Date = Date()) {
        self.id = id
        self.kind = kind
        self.toolCallId = toolCallId
        self.createdAt = createdAt
    }

    public var isPermission: Bool {
        if case .permission = kind { return true }
        return false
    }

    /// Short description for sidebars, menus and notifications.
    public var summary: String {
        switch kind {
        case .permission(let r):
            if let cmd = r.toolCall.rawInput?["command"]?.stringValue { return "Run: \(cmd)" }
            if let title = r.toolCall.title, !title.isEmpty { return title }
            return "Wants permission"
        case .question(let f):
            let q = f.questions.first?.question ?? f.message
            return f.questions.count > 1 ? "Asks: \(q) (1/\(f.questions.count))" : "Asks: \(q)"
        case .form(let f): return f.message.isEmpty ? "Needs input" : f.message
        case .url(let m, _): return m
        }
    }

    /// Plan-mode exit arrives as a permission whose options switch the mode. An AIR client
    /// (we send `_meta.jetbrains.air`) gets no `kind` or `toolName`, so the `exit-plan-*`
    /// option ids and the `plan` input are checked too.
    public var isPlanApproval: Bool {
        guard case .permission(let r) = kind else { return false }
        if r.toolCall.kind == .switchMode { return true }
        let name = r.toolCall._meta?["claudeCode"]?["toolName"]?.stringValue ?? ""
        if name == "ExitPlanMode" { return true }
        if r.options.contains(where: { $0.optionId.hasPrefix("exit-plan-") }) { return true }
        return r.toolCall.rawInput?["plan"] != nil
    }

    /// The option a plain "approve" sends (the card's Approve button, ↩ on the grid, a notification's
    /// Allow), so all of them agree. On a plan approval that is the auto-accept option (not "clear
    /// context" or "bypass"), then any always-option, then allow-once. On any other permission it is
    /// allow-once, then any allow option. Nil when this isn't a permission or nothing allows.
    public var approveOption: PermissionOption? {
        guard case .permission(let r) = kind else { return nil }
        let once = r.options.first { $0.kind == .allowOnce }
        guard isPlanApproval else { return once ?? r.options.first { $0.isAllow } }
        let always = r.options.filter { $0.kind == .allowAlways }
        let plain = always.first { o in
            let n = o.name.lowercased()
            return !n.contains("clear context") && !n.contains("bypass")
        }
        return plain ?? always.first ?? once
    }
}

enum PendingResolution: Sendable {
    case permission(PermissionOutcome)
    case elicitation(ElicitationResponse)
}
