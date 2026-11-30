import DashyCore
import SwiftUI

/// The Session tab's "Attention" section: when this agent worked and when it waited on you today, as one lane.
/// Hidden until the log has something for the agent.
struct AttentionSection: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        // Re-read every half minute: the open stretch grows with the clock.
        Ticking(interval: 30) { now in
            let day = Calendar.current.startOfDay(for: now)
            let segs = model.store.activity.segments(since: day, until: now).filter { $0.agentId == agent.id }
            if !segs.isEmpty { content(segs, now: now) }
        }
    }

    private func content(_ segs: [ActivitySegment], now: Date) -> some View {
        // From the hour of the first stretch, so the lane isn't mostly empty early in the day.
        let first = segs.map(\.start).min() ?? now
        let start = Calendar.current.dateInterval(of: .hour, for: first)?.start ?? first
        let span = max(now.timeIntervalSince(start), 3600)
        let stats = ActivityStats(segs)
        return VStack(alignment: .leading, spacing: 14) {
        VStack(alignment: .leading, spacing: 7) {
            SectionHeader("Attention", trailing: "today")
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4).fill(Palette.subtle)
                    ForEach(segs) { s in
                        let x = s.start.timeIntervalSince(start) / span * g.size.width
                        let w = max(s.duration / span * g.size.width, 1.5)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(s.kind == .needsYou ? Palette.need : Palette.work)
                            .frame(width: w, height: 12)
                            .offset(x: x)
                            .help("\(s.kind == .needsYou ? "Waiting on you" : "Working") \(Self.length(s.duration)) from \(Self.clock.string(from: s.start))")
                    }
                }
            }
            .frame(height: 18)
            HStack {
                Text(Self.clock.string(from: start))
                Spacer()
                Text("now")
            }
            .font(Typo.ui(size: 9.5)).foregroundStyle(.tertiary)
            HStack(spacing: 0) {
                stat("Worked", stats.busy)
                Spacer(minLength: 8)
                stat("Waited on you", stats.waited)
                Spacer(minLength: 8)
                stat("Longest wait", stats.longestWait)
            }
        }
        Divider()
        }
    }

    private func stat(_ label: String, _ seconds: TimeInterval) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            Text(Self.length(seconds))
        }
        .font(Typo.ui(size: 11.5)).lineLimit(1)
    }

    /// "45s", "12m", "3h 40m".
    private static func length(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        if s < 1 { return "—" }
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        return "\(s / 3600)h \((s % 3600) / 60)m"
    }

    private static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
}
