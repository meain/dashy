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
    @ViewState private var confirmReset = false
    @Binding var target: String?

    init(fixedFreeze: HangWatchdog.Freeze? = nil, target: Binding<String?> = .constant(nil)) {
        self.fixedFreeze = fixedFreeze
        self._target = target
    }

    private var on: Bool { model.store.settings.catchesFreezes }

    var body: some View {
        SettingsScroll(page: .debugging, target: $target) {
            SettingsGroup("Freeze watchdog") {
                SettingToggle("watchdog", isOn: Binding(get: { on }, set: { set($0) }), default: false,
                              enabled: !HangWatchdog.forcedOff,
                              detail: HangWatchdog.forcedOff ? "Turned off by DASHY_HANG_WATCHDOG=0 for this run." : nil)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Last freeze").font(Typo.ui(size: 13, weight: .medium))
                        Spacer()
                        Text(lastText).font(Typo.mono(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    if let f = fixedFreeze ?? freeze {
                        Text("Mostly in \(f.top)").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    HStack {
                        Button(copied ? "Copied" : "Copy agent instructions") { copyInstructions() }.buttonStyle(.dashy)
                        Button("Open logs folder") { openLogs() }.buttonStyle(.dashy)
                        Spacer()
                    }
                    Text("Paste the instructions into an agent after a freeze. They say where the recordings are and how to read them, and that nothing should change until you approve.")
                        .font(Typo.ui(size: 11)).foregroundStyle(.secondary)
                }
                .padding(.vertical, 10).padding(.horizontal, 12)
            }
            SettingsGroup("Data") {
                SettingRow("dataFolder") {
                    Button("Open") { NSWorkspace.shared.open(DashyPaths.appSupport) }
                }
                SettingRow("resetAll") {
                    Button("Reset…") { confirmReset = true }
                        .foregroundStyle(Palette.error)
                }
            }
        }
        .alert("Reset all settings?", isPresented: $confirmReset) {
            Button("Reset", role: .destructive) { resetAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every setting goes back to its default, except the phone remote. Agents, notes and schedules are kept.")
        }
        .onAppear { freeze = HangWatchdog.lastFreeze() }
        .onReceive(NotificationCenter.default.publisher(for: HangWatchdog.didRecord)) { _ in freeze = HangWatchdog.lastFreeze() }
    }

    /// Back to a fresh `AppSettings`, keeping what isn't a preference (the sort, the welcome card, the phone remote)
    /// and re-applying what the app reads once at launch.
    private func resetAll() {
        let old = model.store.settings
        var fresh = AppSettings()
        fresh.overviewSort = old.overviewSort
        fresh.welcomeDismissed = old.welcomeDismissed
        fresh.remoteEnabled = old.remoteEnabled
        fresh.remotePort = old.remotePort
        fresh.remoteIroh = old.remoteIroh
        fresh.remoteIrohOnly = old.remoteIrohOnly
        model.store.settings = fresh
        FontSettings.shared.load(fresh)
        HangWatchdog.shared.setEnabled(false)
        AppDelegate.shared.awake.update()
        AppDelegate.shared.menuBar?.setHotKey(code: HotKeyManager.defaultKeyCode, modifiers: HotKeyManager.defaultModifiers)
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
