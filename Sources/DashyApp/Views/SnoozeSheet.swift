import DashyCore
import SwiftUI

/// Snooze one agent until a date and time the presets don't cover. For a planned agent the same sheet picks its
/// start time instead (`AgentStore.setStartTime`).
struct SnoozeSheet: View {
    let agentId: UUID
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @ViewState private var date = SnoozeUntil.tomorrow()

    private var planned: AgentSession? {
        model.store.agent(agentId).flatMap { $0.record.plannedPrompt != nil && $0.status != .ready ? $0 : nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(planned == nil ? "Snooze until" : "Start at").font(Typo.ui(size: 14, weight: .semibold))
            DatePicker("", selection: $date, in: Date()...).labelsHidden()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.dashy).keyboardShortcut(.cancelAction)
                Button(planned == nil ? "Snooze" : "Start at this time") {
                    if let planned {
                        model.store.setStartTime(planned, at: date)
                    } else {
                        model.store.snooze(agentId, until: .date(date))
                    }
                    dismiss()
                }
                .buttonStyle(.dashyProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 340)
    }
}
