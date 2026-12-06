import DashyCore
import AppKit
import SwiftUI

/// A thin rail on the chat's right edge: one tick per message, long accent ticks for your prompts, red for
/// errors, short grey for replies. At rest it is thin and faded; it comes to full colour while the pointer is in
/// the chat's right 60 points (`hotWidth`, invisible) and for a moment after scrolling (`awake`, from the
/// transcript). Hovering the strip shows the first line of the nearest message; a click scrolls the chat there
/// (through `AppModel.jumpInChat`, which also washes the row). Positions follow the entry order, not pixels,
/// so the rail covers messages above the loaded window too.
struct ChatRail: View {
    let agent: AgentSession
    let entries: [TranscriptEntry]
    /// The chat was scrolled a moment ago.
    var awake = false
    @Environment(AppModel.self) private var model
    /// The pointer in the strip's coordinates (x is negative to the left of it) while it is in the hot zone.
    @ViewState private var pointer: CGPoint?

    static let stripWidth: CGFloat = 18
    static let hotWidth: CGFloat = 60

    /// Fewer prompts than this and a rail has nothing to navigate.
    static let minPrompts = 3

    static func shows(_ entries: [TranscriptEntry]) -> Bool {
        entries.lazy.filter { $0.kind == .user && $0.id != "subagent-prompt" }.prefix(minPrompts).count >= minPrompts
    }

    private var ticks: [RailTick] {
        let n = max(entries.count - 1, 1)
        return entries.enumerated().compactMap { i, e in
            let kind: RailTick.Kind
            switch e.kind {
            case .user: kind = .user
            case .error: kind = .error
            case .notice(let severity) where severity == "error": kind = .error
            case .agent: kind = .reply
            default: return nil
            }
            return RailTick(y: CGFloat(i) / CGFloat(n), id: e.id, kind: kind, text: e.text)
        }
    }

    var body: some View {
        let ticks = self.ticks
        let revealed = awake || pointer != nil
        // The tooltip only follows the pointer while it is on the strip itself, not anywhere in the hot zone.
        let hoverY = pointer.flatMap { $0.x >= -4 ? $0.y : nil }
        GeometryReader { geo in
            let h = geo.size.height
            ZStack(alignment: .topTrailing) {
                RailTicks(progress: revealed ? 1 : 0, ticks: ticks)
                    .animation(.easeOut(duration: 0.18), value: revealed)
                    .allowsHitTesting(false)
                RailMouse(hotExtra: Self.hotWidth - Self.stripWidth, move: { pointer = $0 }, click: { y in
                    if let t = Self.nearest(ticks, y: y, height: h) { model.jumpInChat(agent, to: t.id) }
                })
            }
            // Anchored to the strip's trailing edge, so the tooltip grows leftwards over the chat.
            .overlay(alignment: .topTrailing) {
                if revealed, let y = hoverY, let t = Self.nearest(ticks, y: y, height: h) {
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
        .frame(width: Self.stripWidth)
        .padding(.vertical, 8).padding(.trailing, 2)
    }

    /// The tick nearest a pointer at `y` points (with the 4-point inset the drawing uses), within a few points.
    /// Replies are the faint ticks between your prompts, so a prompt or error wins a near tie.
    private static func nearest(_ ticks: [RailTick], y: CGFloat, height: CGFloat) -> RailTick? {
        func distance(_ t: RailTick) -> CGFloat { abs(4 + t.y * (height - 8) - y) + (t.kind == .reply ? 3 : 0) }
        return ticks.min { distance($0) < distance($1) }.flatMap { distance($0) <= 10 ? $0 : nil }
    }

    private static func preview(_ text: String, kind: RailTick.Kind) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let s = line.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? (kind == .error ? "Error" : "(attachment)") : s
    }
}

struct RailTick {
    enum Kind { case user, error, reply }
    var y: CGFloat
    var id: String
    var kind: Kind
    var text: String
}

/// The ticks, drawn for a reveal `progress` of 0 (thin and faded) to 1 (full). Animatable, so a Canvas redraws
/// on every step of the transition.
private struct RailTicks: View, @preconcurrency Animatable {
    var progress: CGFloat
    let ticks: [RailTick]
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { ctx, size in
            func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progress }
            for t in ticks {
                let y = 4 + t.y * (size.height - 8)
                let w: CGFloat, thick: CGFloat, color: Color
                switch t.kind {
                case .user: (w, thick, color) = (mix(10, 14), mix(2, 3), Color.accentColor.opacity(mix(0.35, 1)))
                case .error: (w, thick, color) = (mix(10, 14), mix(2, 3), Color.red.opacity(mix(0.35, 1)))
                case .reply: (w, thick, color) = (mix(5, 7), 2, Color.secondary.opacity(mix(0.2, 0.4)))
                }
                ctx.fill(Path(roundedRect: CGRect(x: size.width - w - 2, y: y - thick / 2, width: w, height: thick),
                              cornerRadius: 1.5), with: .color(color))
            }
        }
    }
}

/// The rail's pointer handling as a plain AppKit view: SwiftUI's hover and tap gestures never reached the thin
/// strip beside the transcript's scroll view. Reports the pointer in the strip's coordinates (y from the top) while
/// it is over the strip or the `hotExtra` points left of it, nil when it leaves.
private struct RailMouse: NSViewRepresentable {
    var hotExtra: CGFloat
    var move: (CGPoint?) -> Void
    var click: (CGFloat) -> Void

    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ v: View, context: Context) {
        v.move = move; v.click = click
        if v.hotExtra != hotExtra { v.hotExtra = hotExtra; v.updateTrackingAreas() }
    }

    final class View: NSView {
        var move: (CGPoint?) -> Void = { _ in }
        var click: (CGFloat) -> Void = { _ in }
        var hotExtra: CGFloat = 0
        override var isFlipped: Bool { true }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            // Wider than the view, to the left: the hot zone over the chat's right edge.
            let rect = NSRect(x: -hotExtra, y: 0, width: bounds.width + hotExtra, height: bounds.height)
            addTrackingArea(NSTrackingArea(rect: rect, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways],
                                           owner: self, userInfo: nil))
        }
        override func layout() { super.layout(); updateTrackingAreas() }
        private func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
        override func mouseMoved(with e: NSEvent) { move(point(e)) }
        override func mouseEntered(with e: NSEvent) { move(point(e)) }
        override func mouseExited(with e: NSEvent) { move(nil) }
        override func mouseDown(with e: NSEvent) {
            let p = point(e)
            move(p) // the pointer is over the rail: show its tooltip too
            click(p.y)
        }
        override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    }
}
