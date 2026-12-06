import DashyCore
import SwiftUI

/// A thin rail on the chat's right edge: one tick per message, long accent ticks for your prompts, red for
/// errors, short grey for replies. Hover shows the first line of the nearest prompt; a click scrolls the chat
/// there (through `AppModel.jumpInChat`, which also washes the row). Positions follow the entry order, not pixels,
/// so the rail covers messages above the loaded window too.
struct ChatRail: View {
    let agent: AgentSession
    let entries: [TranscriptEntry]
    @Environment(AppModel.self) private var model
    @ViewState private var hoverY: CGFloat?

    /// Fewer prompts than this and a rail has nothing to navigate.
    static let minPrompts = 3

    private struct Tick { var y: CGFloat; var id: String; var kind: Kind; var text: String }
    private enum Kind { case user, error, reply }

    static func shows(_ entries: [TranscriptEntry]) -> Bool {
        entries.lazy.filter { $0.kind == .user && $0.id != "subagent-prompt" }.prefix(minPrompts).count >= minPrompts
    }

    private var ticks: [Tick] {
        let n = max(entries.count - 1, 1)
        return entries.enumerated().compactMap { i, e in
            let kind: Kind
            switch e.kind {
            case .user: kind = .user
            case .error: kind = .error
            case .notice(let severity) where severity == "error": kind = .error
            case .agent: kind = .reply
            default: return nil
            }
            return Tick(y: CGFloat(i) / CGFloat(n), id: e.id, kind: kind, text: e.text)
        }
    }

    var body: some View {
        let ticks = self.ticks
        GeometryReader { geo in
            let h = geo.size.height
            ZStack(alignment: .topTrailing) {
                Canvas { ctx, size in
                    for t in ticks {
                        let y = 4 + t.y * (size.height - 8)
                        let (w, color, thick): (CGFloat, Color, CGFloat) = switch t.kind {
                        case .user: (14, .accentColor, 3)
                        case .error: (14, .red, 3)
                        case .reply: (7, Color.secondary.opacity(0.35), 2)
                        }
                        ctx.fill(Path(roundedRect: CGRect(x: size.width - w - 2, y: y - thick / 2, width: w, height: thick),
                                      cornerRadius: 1.5), with: .color(color))
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p): hoverY = p.y
                    case .ended: hoverY = nil
                    }
                }
                .onTapGesture { p in
                    if let t = Self.nearest(ticks, y: p.y, height: h) { model.jumpInChat(agent, to: t.id) }
                }
                if let y = hoverY, let t = Self.nearest(ticks, y: y, height: h) {
                    Text(Self.preview(t.text, kind: t.kind))
                        .font(Typo.ui(size: 11.5)).foregroundStyle(.white)
                        .lineLimit(2).frame(maxWidth: 220, alignment: .leading)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 6))
                        .offset(x: -22, y: min(max(4 + t.y * (h - 8) - 12, 0), max(h - 30, 0)))
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(width: 18)
        .padding(.vertical, 8).padding(.trailing, 3)
    }

    /// Nearest prompt or error to a pointer at `y` points, with the 4-point inset the drawing uses.
    private static func nearest(_ ticks: [Tick], y: CGFloat, height: CGFloat) -> Tick? {
        ticks.filter { $0.kind != .reply }
            .min { abs(4 + $0.y * (height - 8) - y) < abs(4 + $1.y * (height - 8) - y) }
            .flatMap { abs(4 + $0.y * (height - 8) - y) <= 10 ? $0 : nil }
    }

    private static func preview(_ text: String, kind: Kind) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let s = line.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? (kind == .error ? "Error" : "(attachment)") : s
    }
}
