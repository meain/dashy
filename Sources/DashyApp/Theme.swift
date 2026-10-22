import DashyCore
import SwiftUI

/// The macOS 27 SDK turns `@State` into a macro whose plugin only ships with Xcode, not the
/// CommandLineTools. Naming the property-wrapper struct through an alias skips the macro.
typealias ViewState = SwiftUI.State

enum Palette {
    static let need = Color(red: 0.91, green: 0.47, blue: 0.05)
    static let needBackground = Color(red: 1.0, green: 0.957, blue: 0.91)
    static let work = Color(red: 0.12, green: 0.62, blue: 0.33)
    static let done = Color(red: 0.49, green: 0.30, blue: 0.86)
    static let idle = Color(nsColor: .tertiaryLabelColor)
    static let error = Color(red: 0.85, green: 0.19, blue: 0.15)
    static let added = Color(red: 0.12, green: 0.62, blue: 0.33)
    static let removed = Color(red: 0.85, green: 0.19, blue: 0.15)
    static let addedBackground = Color(red: 0.91, green: 0.97, blue: 0.93)
    static let removedBackground = Color(red: 0.99, green: 0.93, blue: 0.93)
    static let hunkBackground = Color(nsColor: .quaternaryLabelColor).opacity(0.25)
    static let card = Color(nsColor: .textBackgroundColor)
    static let subtle = Color(nsColor: .quaternaryLabelColor).opacity(0.35)
    static let line = Color(nsColor: .separatorColor)
    static let changeId = Color(red: 0.69, green: 0.31, blue: 0.84)
    static let accentSoft = Color.accentColor.opacity(0.1)
}

extension AgentState {
    var color: Color {
        switch self {
        case .needsYou: return Palette.need
        case .working, .connecting: return Palette.work
        case .unread: return Palette.done
        case .idle: return Palette.idle
        case .error: return Palette.error
        }
    }
}

struct StateDot: View {
    var state: AgentState
    var size: CGFloat = 8
    @ViewState private var pulse = false

    var body: some View {
        Circle()
            .fill(state.color)
            .frame(width: size, height: size)
            .background(
                Circle()
                    .fill(state.color.opacity(state == .needsYou || state == .working ? 0.22 : 0))
                    .frame(width: size + 6, height: size + 6)
                    .scaleEffect(state == .working && pulse ? 1.25 : 1)
            )
            .onAppear {
                guard state == .working else { return }
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { pulse = true }
            }
            .accessibilityLabel(state.label)
    }
}

struct Pill: View {
    enum Style { case plain, need, accent, done, mono }
    var text: String
    var style: Style = .plain
    var systemImage: String?

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage).font(Typo.ui(size: 10, weight: .semibold)) }
            Text(text)
                .font(style == .mono ? Typo.mono(size: 11) : Typo.ui(size: 11.5, weight: style == .need ? .semibold : .regular))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2.5)
        .foregroundStyle(foreground)
        .background(background, in: Capsule())
    }

    private var foreground: Color {
        switch style {
        case .need: return Palette.need
        case .accent: return .accentColor
        case .done: return Palette.done
        default: return .secondary
        }
    }

    private var background: Color {
        switch style {
        case .need: return Palette.needBackground
        case .accent: return Palette.accentSoft
        case .done: return Palette.done.opacity(0.1)
        default: return Palette.subtle
        }
    }
}

struct Kbd: View {
    var keys: String
    init(_ keys: String) { self.keys = keys }
    var body: some View {
        Text(keys)
            .font(Typo.ui(size: 10.5, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 0.5)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Palette.line))
    }
}

struct Meter: View {
    var fraction: Double
    var height: CGFloat = 3
    var hot: Bool { fraction >= 0.7 }

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.subtle)
                Capsule().fill(hot ? Palette.need : Color.secondary.opacity(0.7))
                    .frame(width: max(0, min(1, fraction)) * g.size.width)
            }
        }
        .frame(height: height)
    }
}

struct SectionHeader: View {
    var title: String
    var trailing: String?
    init(_ title: String, trailing: String? = nil) {
        self.title = title
        self.trailing = trailing
    }
    var body: some View {
        HStack {
            Text(title.uppercased()).font(Typo.ui(size: 10.5, weight: .semibold)).kerning(0.4)
            Spacer()
            if let trailing { Text(trailing).font(Typo.ui(size: 10.5, weight: .semibold)) }
        }
        .foregroundStyle(.secondary)
    }
}

enum Format {
    static func ago(_ d: Date, now: Date = Date()) -> String {
        let s = Int(now.timeIntervalSince(d))
        if s < 5 { return "now" }
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { return "\(s / 3600)h" }
        return "\(s / 86400)d"
    }

    /// "just now" / "5m ago" — for prose, where `ago` alone reads oddly.
    static func agoPhrase(_ d: Date, now: Date = Date()) -> String {
        let a = ago(d, now: now)
        return a == "now" ? "just now" : "\(a) ago"
    }

    static func duration(_ t: TimeInterval) -> String {
        let s = Int(t)
        if s < 60 { return "\(s)s" }
        return "\(s / 60)m \(s % 60)s"
    }

    static func cost(_ c: Double) -> String { String(format: "$%.2f", c) }

    static func tokens(_ n: Int) -> String {
        n >= 1000 ? "\(n / 1000)k" : "\(n)"
    }

    /// Path relative to a base directory, for display.
    static func relative(_ path: String, to base: String) -> String {
        if path.hasPrefix(base + "/") { return String(path.dropFirst(base.count + 1)) }
        let home = NSHomeDirectory()
        if path.hasPrefix(home) { return "~" + path.dropFirst(home.count) }
        return path
    }

    static func tildify(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}

struct CardStyle: ViewModifier {
    var highlight: Color?
    func body(content: Content) -> some View {
        content
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(highlight ?? Palette.line, lineWidth: highlight == nil ? 1 : 1.5))
    }
}

extension View {
    func card(highlight: Color? = nil) -> some View { modifier(CardStyle(highlight: highlight)) }
}
