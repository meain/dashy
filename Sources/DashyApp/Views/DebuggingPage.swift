import AppKit
import DashyCore
import SwiftUI

/// Settings → Debugging: the freeze watchdog's switch, its newest recording, and a way to hand the logs to an agent.
struct DebuggingPage: View {
    @Environment(AppModel.self) private var model
    /// A recording to show instead of reading `hangs.log` (snapshot scenes).
    var fixedFreeze: HangWatchdog.Freeze?
    @ViewState private var freeze: HangWatchdog.Freeze? = nil
    @ViewState private var copied = false

    private var on: Bool { model.store.settings.catchesFreezes }

    var body: some View {
        Form {
            Section("Freeze watchdog") {
                Toggle("Catch freezes", isOn: Binding(get: { on }, set: { set($0) }))
                    .toggleStyle(DashyCheckboxStyle())
                    .disabled(HangWatchdog.forcedOff)
                Text(HangWatchdog.forcedOff
                     ? "Turned off by DASHY_HANG_WATCHDOG=0 for this run."
                     : "When the window stops responding for over 0.75 s, the main thread's call stack is recorded every quarter second. Costs a tiny check four times a second; nothing is sent anywhere.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline) {
                    Text("Last freeze")
                    Spacer()
                    Text(lastText).font(Typo.mono(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                if let f = fixedFreeze ?? freeze {
                    Text("Mostly in \(f.top)")
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                HStack {
                    Button(copied ? "Copied" : "Copy agent instructions") { copyInstructions() }
                        .buttonStyle(.dashy)
                    Button("Open logs folder") { openLogs() }.buttonStyle(.dashy)
                    Spacer()
                }
                Text("Paste the instructions into an agent after a freeze. They say where the recordings are and how to read them, and that nothing should change until you approve.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { freeze = HangWatchdog.lastFreeze() }
        .onReceive(NotificationCenter.default.publisher(for: HangWatchdog.didRecord)) { _ in freeze = HangWatchdog.lastFreeze() }
    }

    private var lastText: String {
        guard let f = fixedFreeze ?? freeze else { return "none yet" }
        return "\(f.date.formatted(date: .abbreviated, time: .standard)) · \(String(format: "%.1f", f.seconds)) s"
    }

    private func set(_ value: Bool) {
        model.store.settings.hangWatchdog = value
        HangWatchdog.shared.setEnabled(value)
    }

    private func copyInstructions() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(HangWatchdog.agentInstructions(), forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    private func openLogs() {
        let dir = HangWatchdog.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }
}
