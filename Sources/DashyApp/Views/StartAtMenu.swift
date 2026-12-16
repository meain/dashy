import DashyCore
import SwiftUI

/// "Start at": the planned agent's start time (PlannedStart.swift), picked from the same presets as snooze.
/// The card's clock button, its context menu, the planned banner and the Custom… sheet all share these.
struct StartAtItems: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.store
        if agent.record.plannedStartAt != nil {
            Button("Start now") { model.startPlanned(agent) }
            Button("Cancel start time") { store.clearStartTime(agent) }
            SwiftUI.Divider()
        }
        Section(agent.record.plannedStartAt == nil ? "Start at" : "Change to") {
            Button { store.setStartTime(agent, at: Date().addingTimeInterval(3600)) } label: { Text("In 1 hour") }
            Button { store.setStartTime(agent, at: Date().addingTimeInterval(3 * 3600)) } label: { Text("In 3 hours") }
            Button { store.setStartTime(agent, at: SnoozeUntil.tomorrow()) } label: {
                Text("Tomorrow · \(SnoozeUntil.tomorrow().formatted(.dateTime.weekday(.abbreviated).hour().minute()))")
            }
            Button { store.setStartTime(agent, at: SnoozeUntil.nextMonday()) } label: {
                Text("Next Monday · \(SnoozeUntil.nextMonday().formatted(.dateTime.day().month(.abbreviated).hour().minute()))")
            }
            SwiftUI.Divider()
            Button("Custom…") { model.snoozingId = agent.id }
        }
    }
}

/// The clock button on a planned card: a menu to set, change or cancel the start time.
struct StartAtButton: View {
    let agent: AgentSession

    var body: some View {
        let on = agent.record.plannedStartAt != nil
        Menu {
            StartAtItems(agent: agent)
        } label: {
            Icon(on ? "clock.fill" : "clock", role: on ? .active : .muted)
        }
        .menuStyle(.button).buttonStyle(.dashyBorderless).menuIndicator(.hidden).fixedSize()
        .help(on ? "Starts \(StartAtText.when(agent.record.plannedStartAt)). Click to change or cancel" : "Start at a time")
    }
}

/// "starts Fri, 9:00 AM" on a planned card; inside the last `startLead` it counts down ("starts in 4:12").
/// A menu with Start now and Cancel, like the queued pill.
struct StartChip: View {
    let agent: AgentSession

    var body: some View {
        if let at = agent.record.plannedStartAt, agent.record.plannedPrompt != nil {
            Menu {
                StartAtItems(agent: agent)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "clock").font(Typo.ui(size: 9.5))
                    if at.timeIntervalSinceNow <= AgentStore.startLead {
                        // One tick a second only while it is close; the rest of the time the text never changes.
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            Text("starts in \(StartAtText.countdown(to: at, now: ctx.date))")
                        }
                    } else {
                        Text("starts \(StartAtText.when(at))")
                    }
                }
                .font(Typo.ui(size: 10.5, weight: .semibold)).lineLimit(1).fixedSize()
                .padding(.horizontal, 7).padding(.vertical, 1)
                .foregroundStyle(Color.accentColor)
                .background(Palette.accentSoft, in: Capsule())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
            .help("Starts \(at.formatted(date: .abbreviated, time: .shortened))")
        }
    }
}

@MainActor enum StartAtText {
    /// "9:05 AM" today, "Fri, 9:00 AM" this week, else "5 Dec, 9:00 AM".
    static func when(_ d: Date?) -> String {
        guard let d else { return "" }
        let cal = Calendar.current
        if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if d.timeIntervalSinceNow < 6 * 86400 { return d.formatted(.dateTime.weekday(.abbreviated).hour().minute()) }
        return d.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }

    /// When a waiting agent comes back, short: "Fri, 9:00 AM", "until next message", "until done".
    static func note(_ a: AgentSession) -> String {
        if let d = a.record.plannedStartAt, a.record.plannedPrompt != nil { return "starts " + when(d) }
        if let d = a.record.snoozedUntil { return when(d) }
        return a.record.snoozedUntilDone == true ? "until done" : "until next message"
    }

    /// "4:12", or "0:00" once due.
    static func countdown(to d: Date, now: Date = Date()) -> String {
        let s = max(0, Int(d.timeIntervalSince(now).rounded(.up)))
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }
}

/// In a planned agent's banner: when it starts, with Start now and Cancel.
struct StartAtBanner: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        if let at = agent.record.plannedStartAt, agent.record.plannedPrompt != nil {
            HStack(spacing: 8) {
                Image(systemName: "clock").foregroundStyle(Color.accentColor)
                Text("Starts \(at.formatted(date: .abbreviated, time: .shortened))").font(Typo.ui(size: 11.5, weight: .medium)).lineLimit(1)
                Spacer()
                Button("Start now") { model.startPlanned(agent) }.buttonStyle(.dashyBorderless).font(Typo.ui(size: 11.5))
                Button("Cancel") { model.store.clearStartTime(agent) }.buttonStyle(.dashyBorderless).font(Typo.ui(size: 11.5))
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Palette.accentSoft, in: RoundedRectangle(cornerRadius: 8))
        }
    }
}
