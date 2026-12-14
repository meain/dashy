import DashyCore
import SwiftUI

/// The macOS 27 SDK turns `@State` into a macro whose plugin only ships with Xcode, not the
/// CommandLineTools. Naming the property-wrapper struct through an alias skips the macro.
typealias ViewState = SwiftUI.State

enum Palette {
    /// A colour with a light and a dark variant, picked by the view's appearance.
    private static func dynamic(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { a in
            let c = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
    static let need = Color(red: 0.91, green: 0.47, blue: 0.05)
    static let needBackground = dynamic(light: (1.0, 0.957, 0.91), dark: (0.24, 0.16, 0.08))
    static let work = Color(red: 0.12, green: 0.62, blue: 0.33)
    static let done = Color(red: 0.49, green: 0.30, blue: 0.86)
    static let idle = Color(nsColor: .tertiaryLabelColor)
    static let error = Color(red: 0.85, green: 0.19, blue: 0.15)
    static let added = Color(red: 0.12, green: 0.62, blue: 0.33)
    static let removed = Color(red: 0.85, green: 0.19, blue: 0.15)
    static let addedBackground = dynamic(light: (0.91, 0.97, 0.93), dark: (0.10, 0.20, 0.13))
    static let removedBackground = dynamic(light: (0.99, 0.93, 0.93), dark: (0.24, 0.11, 0.11))
    static let hunkBackground = Color(nsColor: .quaternaryLabelColor).opacity(0.25)
    /// Find-in-diff hits: every match, and the one the arrows are on.
    static let findHit = Color.yellow.opacity(0.45)
    static let findCurrent = Color.orange.opacity(0.65)
    /// Behind inline code: translucent so selection shows through and it works in light and dark.
    static let codeBackground = Color(nsColor: .labelColor).opacity(0.08)
    /// The sentence and word being read aloud.
    static let readingSentence = Color.accentColor.opacity(0.16)
    static let readingWord = Color.accentColor
    static let card = Color(nsColor: .textBackgroundColor)
    static let subtle = Color(nsColor: .quaternaryLabelColor).opacity(0.35)
    static let line = Color(nsColor: .separatorColor)
    static let changeId = Color(red: 0.69, green: 0.31, blue: 0.84)
    /// Idle itself, but a shell or subagent is still running: yellow, apart from working green, needs-you orange and done purple.
    static let background = Color(red: 0.95, green: 0.76, blue: 0.06)
    /// The same hue dark enough to read as text on a light background.
    static let backgroundText = Color(red: 0.63, green: 0.46, blue: 0.0)
    static let accentSoft = Color.accentColor.opacity(0.1)
}

extension AgentState {
    var color: Color {
        switch self {
        case .needsYou: return Palette.need
        case .working, .connecting: return Palette.work
        case .unread: return Palette.done
        case .background: return Palette.background
        case .idle: return Palette.idle
        case .error: return Palette.error
        }
    }
}

struct StateDot: View {
    var state: AgentState
    var size: CGFloat = 8
    /// Fraction of the context window used. When set, a ring around the dot shows it (orange from 70%).
    var context: Double?

    var body: some View {
        let dot = Circle()
            .fill(state.color)
            .frame(width: size, height: size)
            .background(
                Circle()
                    .fill(state.color.opacity(state == .needsYou || state == .working ? 0.22 : (state == .background ? 0.18 : 0)))
                    .frame(width: size + 6, height: size + 6)
                    // A static halo: a repeatForever pulse keeps SwiftUI rendering every frame, per dot.
                    .scaleEffect(state == .working ? (context == nil ? 1.15 : 1.05) : 1)
            )
            .accessibilityLabel(state.label)
        if let context {
            ZStack {
                Circle().stroke(Palette.subtle, lineWidth: 2)
                Circle().trim(from: 0, to: max(0, min(1, context)))
                    .stroke(context >= 0.7 ? Palette.need : Color.secondary.opacity(0.7), style: StrokeStyle(lineWidth: 2, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
                dot
            }
            .frame(width: size + 8, height: size + 8)
            .help("\(Int(context * 100))% of the context window used")
        } else {
            dot
        }
    }
}

struct Pill: View {
    enum Style { case plain, need, accent, done, mono }
    var text: String
    var style: Style = .plain
    var systemImage: String?
    /// A trailing glyph, e.g. a chevron on a pill that opens a menu.
    var trailingImage: String?

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage).font(Typo.ui(size: 10, weight: .semibold)) }
            Text(text)
                .font(style == .mono ? Typo.mono(size: 11) : Typo.ui(size: 11.5, weight: style == .need ? .semibold : .regular))
                .lineLimit(1)
            if let trailingImage { Image(systemName: trailingImage).font(Typo.ui(size: 8, weight: .semibold)) }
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

// MARK: - Controls that use the app font
//
// macOS's built-in bordered/prominent button styles and segmented pickers draw their labels
// with the system control font and ignore `.font`, so they'd skip the user's font settings.

struct DashyButtonStyle: ButtonStyle {
    enum Kind { case standard, prominent, borderless }
    var kind: Kind = .standard

    init(_ kind: Kind = .standard) { self.kind = kind }

    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration, kind: kind)
    }

    // Not named `Body`: that's ButtonStyle's associated type.
    struct StyledLabel: View {
        let configuration: Configuration
        let kind: Kind
        @Environment(\.isEnabled) private var enabled
        @Environment(\.controlSize) private var size
        @ViewState private var hovering = false

        private var fontSize: CGFloat {
            switch size {
            case .mini: return 10.5
            case .small: return 11.5
            case .large, .extraLarge: return 14
            default: return 13
            }
        }

        private var padding: (h: CGFloat, v: CGFloat) {
            switch size {
            case .mini: return (6, 1)
            case .small: return (8, 2.5)
            case .large, .extraLarge: return (14, 6)
            default: return (10, 4)
            }
        }

        var body: some View {
            let pressed = configuration.isPressed
            configuration.label
                .font(Typo.ui(size: fontSize, weight: kind == .prominent ? .medium : nil))
                .lineLimit(1)
                .padding(.horizontal, kind == .borderless ? 2 : padding.h)
                .padding(.vertical, kind == .borderless ? 1 : padding.v)
                .foregroundStyle(foreground)
                .background(background(pressed), in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    if hovering && enabled && !pressed {
                        RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08))
                    }
                }
                .onHover { hovering = $0 }
                .overlay {
                    if kind == .standard {
                        RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor))
                    }
                }
                .opacity(enabled ? (pressed && kind == .borderless ? 0.6 : 1) : 0.45)
                .contentShape(Rectangle())
                // Icon buttons are often 16pt: grow the hit area to ~22pt without moving the layout.
                .padding(kind == .borderless ? 3 : 0)
                .contentShape(Rectangle())
                .padding(kind == .borderless ? -3 : 0)
        }

        private var foreground: Color {
            switch kind {
            case .prominent: return .white
            case .standard, .borderless: return .primary
            }
        }

        private func background(_ pressed: Bool) -> Color {
            switch kind {
            case .prominent: return Color.accentColor.opacity(pressed ? 0.8 : 1)
            case .standard: return Color(nsColor: pressed ? .selectedControlColor : .controlColor)
            case .borderless: return .clear
            }
        }
    }
}

extension ButtonStyle where Self == DashyButtonStyle {
    static var dashy: DashyButtonStyle { DashyButtonStyle(.standard) }
    static var dashyProminent: DashyButtonStyle { DashyButtonStyle(.prominent) }
    static var dashyBorderless: DashyButtonStyle { DashyButtonStyle(.borderless) }
}

/// Small pill button for quick picks (snooze time chips); `on` fills it with the accent colour.
struct DashyChipStyle: ButtonStyle {
    var on = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typo.mono(size: 11))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .foregroundStyle(on ? Color.white : Color.primary)
            .background(on ? Color.accentColor : Palette.card, in: Capsule())
            .overlay(Capsule().strokeBorder(on ? Color.clear : Palette.line))
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            .contentShape(Capsule())
    }
}

extension ButtonStyle where Self == DashyChipStyle {
    static func dashyChip(on: Bool) -> DashyChipStyle { DashyChipStyle(on: on) }
}

/// Checkbox whose label uses the app font (the native one uses the system control font).
struct DashyCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                    .foregroundStyle(configuration.isOn ? Color.accentColor : .secondary)
                configuration.label
            }
            .font(Typo.ui(size: 12.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Radio list drawn in SwiftUI so its labels use the app font.
struct RadioList<T: Hashable>: View {
    @Binding var selection: T
    let options: [(T, String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, o in
                Button { selection = o.0 } label: {
                    HStack(spacing: 7) {
                        Image(systemName: o.0 == selection ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(o.0 == selection ? Color.accentColor : .secondary)
                        Text(o.1)
                    }
                    .font(Typo.ui(size: 12.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Segmented control drawn in SwiftUI so its labels use the app font.
struct SegmentedPicker<T: Hashable>: View {
    @Binding var selection: T
    let options: [(T, String)]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, o in
                let on = o.0 == selection
                Button { selection = o.0 } label: {
                    Text(o.1)
                        .font(Typo.ui(size: 12, weight: on ? .medium : nil))
                        .padding(.horizontal, 12).padding(.vertical, 3)
                        .foregroundStyle(on ? .primary : .secondary)
                        .background(on ? Color(nsColor: .controlBackgroundColor) : .clear, in: RoundedRectangle(cornerRadius: 5))
                        .shadow(color: on ? .black.opacity(0.12) : .clear, radius: 1, y: 0.5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Palette.subtle.opacity(0.9), in: RoundedRectangle(cornerRadius: 7))
        .fixedSize()
    }
}

/// A segmented control whose segments are icons (with a tooltip each), same look as `SegmentedPicker`.
struct IconSegmentedPicker<T: Hashable>: View {
    @Binding var selection: T
    let options: [(value: T, symbol: String, help: String)]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, o in
                let on = o.value == selection
                Button { selection = o.value } label: {
                    Icon(o.symbol, size: .small, role: on ? .tint(.primary) : .muted, weight: on ? .medium : nil)
                        .frame(width: 26, height: 18)
                        .background(on ? Color(nsColor: .controlBackgroundColor) : .clear, in: RoundedRectangle(cornerRadius: 5))
                        .shadow(color: on ? .black.opacity(0.12) : .clear, radius: 1, y: 0.5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(o.help)
            }
        }
        .padding(2)
        .background(Palette.subtle.opacity(0.9), in: RoundedRectangle(cornerRadius: 7))
        .fixedSize()
    }
}

extension View {
    /// Default font and control styles for a window's content, so everything follows the font settings.
    func dashyControls() -> some View {
        font(Typo.ui(size: 13))
            .buttonStyle(.dashy)
            .toggleStyle(DashyCheckboxStyle())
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
