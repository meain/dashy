import DashyCore
import SwiftUI

/// Snooze one agent until a date and time the presets don't cover.
struct SnoozeSheet: View {
    let agentId: UUID
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @ViewState private var date = SnoozeUntil.tomorrow()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Snooze until").font(Typo.ui(size: 14, weight: .semibold))
            DatePicker("", selection: $date, in: Date()...).labelsHidden()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.dashy).keyboardShortcut(.cancelAction)
                Button("Snooze") {
                    model.store.snooze(agentId, until: .date(date))
                    dismiss()
                }
                .buttonStyle(.dashyProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 340)
    }
}
