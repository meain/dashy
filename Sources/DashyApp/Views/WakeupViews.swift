import DashyCore
import SwiftUI

/// Counts down to a wakeup: "~4m 12s" (the "~" because the time is read from the adapter's text), "due" once it passes.
enum WakeupFormat {
    static func countdown(_ w: Wakeup, now: Date) -> String {
        guard let due = w.due else { return "—" }
        let left = due.timeIntervalSince(now)
        if left <= 0 { return "due" }
        if left >= 3600 { return "~\(Int(left / 3600))h \(Int(left.truncatingRemainder(dividingBy: 3600) / 60))m" }
        return "~" + Format.duration(left)
    }

    static func clock(_ d: Date) -> String {
        (Calendar.current.isDateInToday(d) ? todayFormat : dayFormat).string(from: d)
    }

    /// Made once: a row asked for a new formatter on every tick.
    /// Set up once and only read after that; DateFormatter is safe to format with from any thread.
    nonisolated(unsafe) private static let todayFormat: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
    nonisolated(unsafe) private static let dayFormat: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEE HH:mm"; return f }()

    /// "Wakes in ~4m" for the card; hours when far off.
    static func short(_ w: Wakeup, now: Date) -> String {
        guard let due = w.due else { return "wakeup set" }
        let left = due.timeIntervalSince(now)
        if left <= 0 { return "waking now" }
        if left < 90 { return "wakes in ~\(Int(left))s" }
        if left < 3600 { return "wakes in ~\(Int((left / 60).rounded()))m" }
        return "wakes in ~\(Int((left / 3600).rounded()))h"
    }

    /// Something is due within five minutes: the tab's badge goes yellow.
    static func isSoon(_ w: Wakeup, now: Date) -> Bool {
        guard w.isPending, let due = w.due else { return false }
        return due.timeIntervalSince(now) < 300
    }
}

/// On an idle card, so an agent that will wake itself doesn't look finished.
struct WakeupChip: View {
    let agent: AgentSession

    var body: some View {
        if let w = agent.nextWakeup {
            Ticking(interval: 15) { now in
                HStack(spacing: 3) {
                    Image(systemName: "clock").font(Typo.ui(size: 9.5))
                    Text(WakeupFormat.short(w, now: now))
                }
                .font(Typo.ui(size: 10.5)).lineLimit(1).fixedSize()
                .padding(.horizontal, 7).padding(.vertical, 1)
                .foregroundStyle(Palette.backgroundText)
                .background(Palette.background.opacity(0.18), in: Capsule())
            }
            .help(w.title)
        }
    }
}

/// The divider in the thread where a wakeup fired, so the agent's reply doesn't look unprompted.
struct WakeupDivider: View {
    let text: String

    var body: some View {
        // The text wraps within the row (no fixedSize, no line limit), so a long reason never widens the thread
        // and a resized pane just re-wraps it. The rules give way first.
        HStack(spacing: 8) {
            Rectangle().fill(Palette.background.opacity(0.5)).frame(minWidth: 8, maxWidth: .infinity).frame(height: 1)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: "clock").font(Typo.ui(size: 10.5))
                Text(text).font(Typo.ui(size: 11)).multilineTextAlignment(.center)
            }
            .foregroundStyle(Palette.backgroundText)
            .layoutPriority(1)
            Rectangle().fill(Palette.background.opacity(0.5)).frame(minWidth: 8, maxWidth: .infinity).frame(height: 1)
        }
        .padding(.vertical, 2)
    }
}

/// The line in the thread where a subagent finished; a click opens it in the Subagents tab.
struct SubagentDoneDivider: View {
    let text: String
    let failed: Bool
    let open: () -> Void

    var body: some View {
        let tint = failed ? Palette.error : Palette.background
        Button(action: open) {
            HStack(spacing: 8) {
                Rectangle().fill(tint.opacity(0.5)).frame(minWidth: 8, maxWidth: .infinity).frame(height: 1)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: failed ? "xmark.circle" : "checkmark.circle").font(Typo.ui(size: 10.5))
                    Text(text).font(Typo.ui(size: 11)).multilineTextAlignment(.center)
                    Image(systemName: "chevron.right").font(Typo.ui(size: 9))
                }
                .foregroundStyle(failed ? Palette.error : Palette.backgroundText)
                .layoutPriority(1)
                Rectangle().fill(tint.opacity(0.5)).frame(minWidth: 8, maxWidth: .infinity).frame(height: 1)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open in Subagents")
    }
}

/// Wakeups the agent scheduled: pending ones with a countdown, then what already fired or was cancelled.
struct WakeupsTab: View {
    let agent: AgentSession

    var body: some View {
        let all = agent.wakeupsSorted
        let pending = all.filter(\.isPending)
        let done = all.filter { !$0.isPending }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if pending.isEmpty {
                    Text("Nothing is scheduled.").font(Typo.ui(size: 12)).foregroundStyle(.tertiary)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                }
                ForEach(pending) { w in PendingRow(agent: agent, wakeup: w) }
                if !done.isEmpty {
                    Text("FIRED OR CANCELLED").font(Typo.ui(size: 9.5, weight: .semibold)).kerning(0.5).foregroundStyle(.tertiary)
                        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
                    ForEach(done) { w in DoneRow(agent: agent, wakeup: w) }
                }
            }
        }
    }

    private struct PendingRow: View {
        let agent: AgentSession
        let wakeup: Wakeup

        var body: some View {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: wakeup.kind == .cron ? "arrow.triangle.2.circlepath" : "clock")
                    .font(Typo.ui(size: 11)).foregroundStyle(Palette.backgroundText).frame(width: 14).padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(wakeup.title).font(Typo.ui(size: 12.5, weight: .semibold)).lineLimit(2)
                    HStack(spacing: 6) {
                        tag(wakeup.kind == .cron ? "cron" : "wakeup")
                        if let s = wakeup.scheduleText { Text(s).foregroundStyle(.secondary) }
                        if wakeup.firedCount > 0 { Text("ran \(wakeup.firedCount)×").foregroundStyle(.secondary) }
                        if let e = wakeup.expiresAt { Text("expires \(WakeupFormat.clock(e))").foregroundStyle(.tertiary) }
                    }
                    .font(Typo.ui(size: 11)).lineLimit(1)
                    if !wakeup.promptIsSentinel, wakeup.reason != nil {
                        Text(wakeup.prompt).font(Typo.ui(size: 11)).foregroundStyle(.tertiary).lineLimit(2)
                    }
                }
                Spacer(minLength: 6)
                Ticking(interval: 1) { now in
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(WakeupFormat.countdown(wakeup, now: now)).font(Typo.mono(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.backgroundText)
                        if let d = wakeup.due { Text(WakeupFormat.clock(d)).font(Typo.mono(size: 10)).foregroundStyle(.tertiary) }
                    }
                }
                if wakeup.cancellable {
                    Button(wakeup.cancelling ? "Asking…" : "Cancel") { agent.cancelWakeup(wakeup) }
                        .buttonStyle(.dashy).disabled(wakeup.cancelling)
                        .help("Asks the agent to remove this job (it takes one turn)")
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            Divider()
        }

        private func tag(_ t: String) -> some View {
            Text(t).font(Typo.ui(size: 10)).padding(.horizontal, 6).padding(.vertical, 0.5)
                .background(Palette.subtle, in: Capsule())
        }
    }

    private struct DoneRow: View {
        let agent: AgentSession
        let wakeup: Wakeup

        var body: some View {
            HStack(alignment: .top, spacing: 8) {
                Circle().fill(wakeup.state == .fired ? Palette.work : Palette.idle).frame(width: 7, height: 7).frame(width: 14).padding(.top, 5)
                VStack(alignment: .leading, spacing: 1) {
                    Text(wakeup.title).font(Typo.ui(size: 12)).lineLimit(1)
                    Text(detail).font(Typo.ui(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 5).opacity(0.8)
        }

        private var detail: String {
            switch wakeup.state {
            case .fired:
                var s = "fired \(wakeup.firedAt.map(WakeupFormat.clock) ?? "")"
                if let r = agent.wakeupReply(wakeup), !r.isEmpty { s += " · agent replied “\(r)”" }
                return s
            case .cancelled: return "cancelled"
            default: return wakeup.state.rawValue
            }
        }
    }
}
