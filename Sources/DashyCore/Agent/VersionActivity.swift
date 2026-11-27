import Foundation

/// What a version of a card is doing, for the versions outline, the header icon and the Overview card. Each version
/// runs on its own session, so one can work or wait for you while another is on screen.
public enum VersionActivity: Equatable, Sendable {
    case idle
    case working(since: Date?)
    /// Waiting on a permission, a question or a plan approval; the request shows once you switch to the version.
    case needsYou(String?)
    /// A turn ended while it was off screen and you haven't looked.
    case finished
    case error(String?)

    public var isWorking: Bool { if case .working = self { return true } else { return false } }
    public var needsYou: Bool { if case .needsYou = self { return true } else { return false } }
    public var isFinished: Bool { self == .finished }
    public var isError: Bool { if case .error = self { return true } else { return false } }

    /// The word for the outline's right-hand slot; nil for an idle version, which shows its turns and age instead.
    public func word(now: Date = Date()) -> String? {
        switch self {
        case .idle: return nil
        case .working(let since):
            guard let since else { return "working" }
            let s = max(0, Int(now.timeIntervalSince(since)))
            return s < 60 ? "working \(s)s" : "working \(s / 60)m"
        case .needsYou: return "needs you"
        case .finished: return "finished"
        case .error: return "error"
        }
    }

    /// The tooltip: what it is doing or waiting for.
    public var detail: String? {
        switch self {
        case .idle, .finished: return nil
        case .working: return nil
        case .needsYou(let what): return what
        case .error(let message): return message
        }
    }

    /// The most urgent of several: needs you, then error, then working, then finished.
    public static func combined(_ all: [VersionActivity]) -> VersionActivity {
        if let n = all.first(where: \.needsYou) { return n }
        if let e = all.first(where: \.isError) { return e }
        if let w = all.first(where: \.isWorking) { return w }
        if all.contains(where: \.isFinished) { return .finished }
        return .idle
    }
}

extension AgentSession {
    /// This session's own activity (not its card's, which also counts the other versions).
    public var activity: VersionActivity {
        if let p = firstPending {
            let what: String
            switch p.1.kind {
            case .permission(let r): what = r.toolCall.title.map { "Wants to: \($0)" } ?? "Waiting for permission"
            case .question: what = "Has a question for you"
            case .form: what = "Has a form for you"
            case .url: what = "Wants you to open a link"
            }
            return .needsYou(what)
        }
        if case .failed(let message) = status { return .error(message) }
        if lastError != nil { return .error(lastError) }
        if isWorking { return .working(since: turnStartedAt) }
        if unread { return .finished }
        return .idle
    }
}
