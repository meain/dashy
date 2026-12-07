import DashyCore
import SwiftUI

/// The ⓘ beside a setting: hover it (or click to keep it open) for a popover that shows what the setting does.
/// Only settings that have something to draw get one; the others stay a plain row.
struct SettingInfoButton<Preview: View>: View {
    @ViewBuilder var preview: () -> Preview
    @ViewState private var hovering = false
    @ViewState private var pinned = false

    var body: some View {
        Icon("info.circle", size: .small, role: hovering || pinned ? .tint(.primary) : .muted)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture { pinned.toggle() }
            .popover(isPresented: Binding(get: { hovering || pinned }, set: { if !$0 { hovering = false; pinned = false } }),
                     arrowEdge: .trailing) {
                preview().padding(12)
            }
            .help("Show a preview")
    }
}

/// A tiny chat: your prompts on the right, replies as grey lines, optionally with the chat rail on the edge.
struct MiniChat: View {
    var rail = false
    var width: CGFloat = 120
    var height: CGFloat = 78

    private let rows: [(prompt: Bool, w: CGFloat)] = [(true, 0.5), (false, 0.8), (false, 0.5), (true, 0.45), (false, 0.8), (false, 0.55), (true, 0.5), (false, 0.8)]

    var body: some View {
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(rows.indices, id: \.self) { i in
                    let r = rows[i]
                    HStack {
                        if r.prompt { Spacer(minLength: 0) }
                        Capsule().fill(r.prompt ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.12))
                            .frame(width: (width - 28) * r.w, height: 6)
                        if !r.prompt { Spacer(minLength: 0) }
                    }
                }
            }
            .padding(.leading, 8).padding(.trailing, 18).padding(.vertical, 8)
            if rail {
                GeometryReader { geo in
                    ForEach(Array(ticks.enumerated()), id: \.offset) { _, t in
                        Capsule().fill(t.color)
                            .frame(width: t.w, height: 2)
                            .position(x: geo.size.width - 5 - t.w / 2 + 2, y: 6 + t.y * (geo.size.height - 12))
                    }
                }
            }
        }
        .frame(width: width, height: height)
        .background(RoundedRectangle(cornerRadius: 8).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.line))
    }

    private var ticks: [(y: CGFloat, w: CGFloat, color: Color)] {
        let blue = Color.accentColor, grey = Color.secondary.opacity(0.5)
        return [(0.05, 9, blue), (0.2, 4, grey), (0.33, 4, grey), (0.47, 9, blue), (0.58, 9, Palette.error), (0.7, 4, grey), (0.83, 9, blue), (0.95, 4, grey)]
    }
}

/// What the chat rail setting does, on and off side by side; the current state is outlined.
struct ChatRailPreview: View {
    let on: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                state("On", rail: true)
                state("Off", rail: false)
            }
            Text("Blue ticks are your prompts, red an error, grey a reply. Click one to jump there. Faded until the pointer is near the edge or the chat scrolls.")
                .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                .frame(width: 252, alignment: .leading)
        }
    }

    private func state(_ title: String, rail: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            MiniChat(rail: rail)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: on == rail ? 1.5 : 0))
            Text(title).font(Typo.ui(size: 11.5, weight: on == rail ? .semibold : .regular))
                .foregroundStyle(on == rail ? .primary : .secondary)
        }
    }
}
