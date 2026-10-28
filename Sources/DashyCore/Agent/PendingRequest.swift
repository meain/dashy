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
}

enum PendingResolution: Sendable {
    case permission(PermissionOutcome)
    case elicitation(ElicitationResponse)
}
