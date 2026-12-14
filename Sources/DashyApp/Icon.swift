import SwiftUI

/// The one way to draw an SF Symbol as a control or inline mark, so sizes and greys match everywhere.
/// Three sizes, a few colour roles, and a fixed square frame so differently shaped glyphs take equal room.
enum IconSize {
    case small, regular, large

    var font: CGFloat {
        switch self {
        case .small: return 11
        case .regular: return 12
        case .large: return 14
        }
    }

    var frame: CGFloat {
        switch self {
        case .small: return 16
        case .regular: return 22
        case .large: return 28
        }
    }
}

enum IconRole {
    /// Resting icon buttons and most marks: the muted grey.
    case muted
    /// Decorations inside fields (search magnifier, clear button).
    case faint
    /// A toggled-on state.
    case active
    case danger
    /// A state colour such as `Palette.work`.
    case tint(Color)

    var color: Color {
        switch self {
        case .muted: return .secondary
        case .faint: return Color(nsColor: .tertiaryLabelColor)
        case .active: return .accentColor
        case .danger: return Palette.error
        case .tint(let c): return c
        }
    }
}

/// Glyphs whose natural size is off from the rest at the same point size.
private let opticalScale: [String: CGFloat] = [
    "plusminus": 1.2,
    "terminal": 0.92,
    // The file viewer header's three bare icons, tuned to read as one size.
    "arrow.up.forward.square": 1.2,
    "arrow.up.left.and.arrow.down.right": 1.05,
    "arrow.down.right.and.arrow.up.left": 1.05,
    "xmark": 1.2,
]

/// The one symbol for "keep this window above others", shared by every window that has the toggle.
func keepOnTopSymbol(_ on: Bool) -> String { on ? "arrow.up.square.fill" : "arrow.up.square" }

struct Icon: View {
    let symbol: String
    var size: IconSize = .regular
    var role: IconRole = .muted
    var weight: Font.Weight? = nil
    /// Draw in the fixed square frame (buttons) or at the glyph's own size (inline marks).
    var framed = true

    init(_ symbol: String, size: IconSize = .regular, role: IconRole = .muted, weight: Font.Weight? = nil, framed: Bool = true) {
        self.symbol = symbol
        self.size = size
        self.role = role
        self.weight = weight
        self.framed = framed
    }

    var body: some View {
        let scale = CGFloat(FontSettings.shared.scale)
        let glyph = Image(systemName: symbol)
            .font(Typo.ui(size: size.font * (opticalScale[symbol] ?? 1), weight: weight))
            .foregroundStyle(role.color)
        if framed {
            glyph.frame(width: size.frame * scale, height: size.frame * scale)
        } else {
            glyph
        }
    }
}

/// A borderless icon button: muted at rest, darker on hover, with a constant hit area.
struct IconButton: View {
    let symbol: String
    var help: String
    var size: IconSize = .regular
    var role: IconRole = .muted
    let action: () -> Void
    @ViewState private var hovering = false
    @Environment(\.isEnabled) private var enabled

    init(_ symbol: String, help: String, size: IconSize = .regular, role: IconRole = .muted, action: @escaping () -> Void) {
        self.symbol = symbol
        self.help = help
        self.size = size
        self.role = role
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Icon(symbol, size: size, role: hovering && enabled ? hoverRole : role)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(hovering && enabled ? 0.07 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .opacity(enabled ? 1 : 0.45)
        .help(help)
    }

    /// Muted icons go dark on hover; coloured ones keep their colour.
    private var hoverRole: IconRole {
        if case .muted = role { return .tint(.primary) }
        return role
    }
}
