import DashyCore
import AppKit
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
                .allowsHitTesting(false)
                RailMouse(move: { hoverY = $0 }, click: { y in
                    if let t = Self.nearest(ticks, y: y, height: h) { model.jumpInChat(agent, to: t.id) }
                })
            }
            // Anchored to the strip's trailing edge, so the tooltip grows leftwards over the chat.
            .overlay(alignment: .topTrailing) {
                if let y = hoverY, let t = Self.nearest(ticks, y: y, height: h) {
                    let text = Self.preview(t.text, kind: t.kind)
                    let width: CGFloat = min(200, CGFloat(text.count) * 6.5 + 4)
                    Text(text)
                        .font(Typo.ui(size: 11.5)).foregroundStyle(.white)
                        // An explicit width: the strip is 18 pt wide, so a flexible frame would wrap the text to nothing.
                        .lineLimit(3).frame(width: width, alignment: .leading)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 6))
                        .offset(x: -22, y: min(max(4 + t.y * (h - 8) - 12, 0), max(h - 30, 0)))
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(width: 18)
        .padding(.vertical, 8).padding(.trailing, 2)
    }

    /// The tick nearest a pointer at `y` points (with the 4-point inset the drawing uses), within a few points.
    /// Replies are the faint ticks between your prompts, so a prompt or error wins a near tie.
    private static func nearest(_ ticks: [Tick], y: CGFloat, height: CGFloat) -> Tick? {
        func distance(_ t: Tick) -> CGFloat { abs(4 + t.y * (height - 8) - y) + (t.kind == .reply ? 3 : 0) }
        return ticks.min { distance($0) < distance($1) }.flatMap { distance($0) <= 10 ? $0 : nil }
    }

    private static func preview(_ text: String, kind: Kind) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let s = line.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? (kind == .error ? "Error" : "(attachment)") : s
    }
}

/// The rail's pointer handling as a plain AppKit view: SwiftUI's hover and tap gestures never reached the thin
/// strip beside the transcript's scroll view. Reports the pointer's y from the top, nil when it leaves.
private struct RailMouse: NSViewRepresentable {
    var move: (CGFloat?) -> Void
    var click: (CGFloat) -> Void

    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ v: View, context: Context) { v.move = move; v.click = click }

    final class View: NSView {
        var move: (CGFloat?) -> Void = { _ in }
        var click: (CGFloat) -> Void = { _ in }
        override var isFlipped: Bool { true }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }
        override func mouseMoved(with e: NSEvent) { move(convert(e.locationInWindow, from: nil).y) }
        override func mouseEntered(with e: NSEvent) { move(convert(e.locationInWindow, from: nil).y) }
        override func mouseExited(with e: NSEvent) { move(nil) }
        override func mouseDown(with e: NSEvent) {
            let y = convert(e.locationInWindow, from: nil).y
            move(y) // the pointer is over the rail: show its tooltip too
            click(y)
        }
        override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    }
}
