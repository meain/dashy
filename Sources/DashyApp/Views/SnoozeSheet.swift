import DashyCore
import SwiftUI

/// Snooze one agent until a date and time the presets don't cover: a week strip (or the month), time chips and a typed
/// time. For a planned agent the same sheet picks its start time instead (`AgentStore.setStartTime`).
struct SnoozeSheet: View {
    let agentId: UUID
    /// Snapshots only: open on the month instead of the week strip.
    var startInMonth = false
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @ViewState private var day = Calendar.current.startOfDay(for: SnoozeUntil.tomorrow())
    @ViewState private var hour = 9
    @ViewState private var minute = 0
    /// First day of the strip, or the first of the month in month view.
    @ViewState private var anchor = Calendar.current.startOfDay(for: Date())
    @ViewState private var monthView = false
    @ViewState private var typed = ""
    @FocusState private var typing: Bool

    private var cal: Calendar { .current }
    private var today: Date { cal.startOfDay(for: Date()) }

    private var planned: AgentSession? {
        model.store.agent(agentId).flatMap { $0.record.plannedPrompt != nil && $0.status != .ready ? $0 : nil }
    }

    private var chosen: Date { SnoozeTime.date(day, hour: hour, minute: minute) }
    private var typedTime: (hour: Int, minute: Int)? { typed.isEmpty ? nil : SnoozeTime.parse(typed) }
    private var typedInvalid: Bool {
        guard !typed.isEmpty else { return false }
        guard let t = typedTime else { return true }
        return SnoozeTime.date(day, hour: t.hour, minute: t.minute) <= Date()
    }
    private var canConfirm: Bool { !typedInvalid && chosen > Date() }

    /// Days other snoozed agents wake, so the picker can show what is already planned.
    private var busyDays: Set<Date> {
        Set(model.store.snoozed.compactMap { $0.record.snoozedUntil.map { cal.startOfDay(for: $0) } })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(planned == nil ? "Snooze until" : "Start at").font(Typo.ui(size: 14, weight: .semibold))
            header
            if monthView { monthGrid } else { weekStrip }
            timeRow
            summary
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.dashy).keyboardShortcut(.cancelAction)
                Button(planned == nil ? "Snooze" : "Start at this time") { confirm() }
                    .buttonStyle(.dashyProminent).keyboardShortcut(.defaultAction).disabled(!canConfirm)
            }
        }
        .padding(18)
        .frame(width: 340)
        .focusable()
        .focusEffectDisabled()
        .onAppear { if startInMonth { toggleMonth() } }
        .onKeyPress(.leftArrow) { move(-1); return .handled }
        .onKeyPress(.rightArrow) { move(1); return .handled }
        .onKeyPress(.upArrow) { monthView ? { move(-7); return .handled }() : .ignored }
        .onKeyPress(.downArrow) { monthView ? { move(7); return .handled }() : .ignored }
        .onKeyPress(characters: CharacterSet(charactersIn: "[]")) { press in
            page(press.characters == "]" ? 1 : -1)
            return .handled
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            Text(headerTitle).font(Typo.ui(size: 12)).foregroundStyle(.secondary)
            Spacer()
            Button { page(-1) } label: { Text("‹").frame(width: 14) }
                .buttonStyle(.dashy).disabled(!canPageBack)
            Button { page(1) } label: { Text("›").frame(width: 14) }.buttonStyle(.dashy)
            Button(monthView ? "Week ▴" : "Month ▾") { toggleMonth() }.buttonStyle(.dashy)
        }
    }

    private var headerTitle: String {
        if monthView { return anchor.formatted(.dateTime.month(.wide).year()) }
        let last = cal.date(byAdding: .day, value: 6, to: anchor) ?? anchor
        let sameMonth = cal.component(.month, from: anchor) == cal.component(.month, from: last)
        let first = anchor.formatted(.dateTime.month(.abbreviated).day())
        return sameMonth ? "\(first) – \(last.formatted(.dateTime.day()))" : "\(first) – \(last.formatted(.dateTime.month(.abbreviated).day()))"
    }

    private var canPageBack: Bool {
        monthView ? anchor > monthStart(today) : anchor > today
    }

    // MARK: Week strip

    private var weekStrip: some View {
        HStack(spacing: 4) {
            ForEach(0..<7, id: \.self) { i in
                let d = cal.date(byAdding: .day, value: i, to: anchor) ?? anchor
                dayCell(d) {
                    VStack(spacing: 0) {
                        Text(d.formatted(.dateTime.weekday(.abbreviated))).font(Typo.ui(size: 11))
                        Text("\(cal.component(.day, from: d))").font(Typo.ui(size: 16, weight: .semibold))
                    }
                    .padding(.vertical, 5)
                }
            }
        }
    }

    // MARK: Month grid

    private var monthGrid: some View {
        let first = monthStart(anchor)
        let days = cal.range(of: .day, in: .month, for: first)?.count ?? 30
        let lead = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        let symbols = cal.shortWeekdaySymbols
        let rows = (lead + days + 6) / 7
        return Grid(horizontalSpacing: 2, verticalSpacing: 2) {
            GridRow {
                ForEach(0..<7, id: \.self) { i in
                    Text(String(symbols[(cal.firstWeekday - 1 + i) % 7].prefix(2)))
                        .font(Typo.ui(size: 11)).foregroundStyle(.secondary)
                }
            }
            ForEach(0..<rows, id: \.self) { r in
                GridRow {
                    ForEach(0..<7, id: \.self) { c in
                        let n = r * 7 + c - lead + 1
                        if n >= 1 && n <= days {
                            let d = cal.date(byAdding: .day, value: n - 1, to: first) ?? first
                            dayCell(d) { Text("\(n)").font(Typo.ui(size: 13)).padding(.vertical, 5) }
                        } else {
                            Color.clear.frame(height: 1)
                        }
                    }
                }
            }
        }
    }

    private func dayCell<Label: View>(_ d: Date, @ViewBuilder label: () -> Label) -> some View {
        let selected = cal.isDate(d, inSameDayAs: day)
        let past = d < today
        let isToday = cal.isDate(d, inSameDayAs: today)
        return Button { pick(d) } label: {
            label()
                .frame(maxWidth: .infinity)
                .foregroundStyle(selected ? Color.white : (past ? Color.secondary.opacity(0.5) : Color.primary))
                .background(selected ? Color.accentColor : Palette.card, in: RoundedRectangle(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(isToday && !selected ? Color.accentColor : Palette.line.opacity(past ? 0.4 : 1), lineWidth: isToday ? 1.5 : 1)
                }
                .overlay(alignment: .topTrailing) {
                    if busyDays.contains(cal.startOfDay(for: d)) {
                        Circle().fill(selected ? Color.white : Palette.work).frame(width: 5, height: 5).padding(4)
                    }
                }
        }
        .buttonStyle(.plain)
        .disabled(past)
    }

    // MARK: Time

    private var timeRow: some View {
        HStack(spacing: 4) {
            ForEach(Array(SnoozeTime.presets.enumerated()), id: \.offset) { _, p in
                let on = typed.isEmpty && hour == p.hour && minute == p.minute
                let past = SnoozeTime.date(day, hour: p.hour, minute: p.minute) <= Date()
                Button(String(format: "%02d:%02d", p.hour, p.minute)) {
                    hour = p.hour; minute = p.minute; typed = ""
                }
                .buttonStyle(.dashyChip(on: on)).disabled(past)
            }
            TextField("", text: $typed, prompt: Text(String(format: "%02d:%02d", hour, minute)))
                .textFieldStyle(.plain)
                .font(Typo.mono(size: 12))
                .multilineTextAlignment(.center)
                .focused($typing)
                .frame(width: 50)
                .padding(.vertical, 2)
                .background(Palette.card, in: Capsule())
                .overlay(Capsule().strokeBorder(typedInvalid ? Palette.error : Palette.line))
                .foregroundStyle(typedInvalid ? Palette.error : Color.primary)
                .onChange(of: typed) { _, _ in
                    if let t = typedTime, !typedInvalid { hour = t.hour; minute = t.minute }
                }
                .onSubmit { if canConfirm { confirm() } }
        }
    }

    private var summary: some View {
        let w = chosen
        return (Text(w.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))) + Text(", ")
            + Text(String(format: "%02d:%02d", hour, minute)).bold().foregroundColor(.accentColor)
            + Text(" · " + SnoozeTime.relative(w)))
            .font(Typo.ui(size: 13))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.line))
    }

    // MARK: Actions

    private func monthStart(_ d: Date) -> Date {
        cal.date(from: cal.dateComponents([.year, .month], from: d)) ?? d
    }

    private func pick(_ d: Date) {
        guard d >= today else { return }
        day = d
        fixPastTime()
    }

    /// Keep the chosen time in the future when the day changes to today.
    private func fixPastTime() {
        guard chosen <= Date() else { return }
        if let p = SnoozeTime.presets.first(where: { SnoozeTime.date(day, hour: $0.hour, minute: $0.minute) > Date() }) {
            hour = p.hour; minute = p.minute; typed = ""
        }
    }

    private func move(_ days: Int) {
        guard !typing, let d = cal.date(byAdding: .day, value: days, to: day), d >= today else { return }
        day = d
        fixPastTime()
        if monthView {
            anchor = monthStart(d)
        } else if d < anchor {
            anchor = d
        } else if let end = cal.date(byAdding: .day, value: 6, to: anchor), d > end {
            anchor = cal.date(byAdding: .day, value: -6, to: d) ?? d
        }
    }

    private func page(_ dir: Int) {
        guard !typing else { return }
        if monthView {
            let next = cal.date(byAdding: .month, value: dir, to: anchor) ?? anchor
            anchor = max(monthStart(next), monthStart(today))
        } else {
            let next = cal.date(byAdding: .day, value: 7 * dir, to: anchor) ?? anchor
            anchor = max(next, today)
        }
    }

    private func toggleMonth() {
        monthView.toggle()
        if monthView {
            anchor = monthStart(day)
        } else {
            let back = (cal.component(.weekday, from: day) - cal.firstWeekday + 7) % 7
            anchor = max(cal.date(byAdding: .day, value: -back, to: day) ?? day, today)
        }
    }

    private func confirm() {
        let date = chosen
        if let planned {
            model.store.setStartTime(planned, at: date)
        } else {
            model.store.snooze(agentId, until: .date(date))
        }
        dismiss()
    }
}
