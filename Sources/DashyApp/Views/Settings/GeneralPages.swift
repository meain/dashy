import AppKit
import DashyCore
import SwiftUI

// MARK: General

struct GeneralPage: View {
    @Environment(AppModel.self) private var model
    @Binding var target: String?

    var body: some View {
        let store = model.store
        SettingsScroll(page: .general, target: $target) {
            SettingsGroup("Menu bar") {
                SettingRow("hotkey") {
                    if let bar = AppDelegate.shared?.menuBar {
                        VStack(alignment: .trailing, spacing: 3) {
                            HotKeyRecorder(keyCode: bar.hotKeyCode, modifiers: bar.hotKeyModifiers) { bar.setHotKey(code: $0, modifiers: $1) }
                                .frame(width: 210)
                            if bar.hotKeyFailed {
                                Text("\(HotKeyFormatter.string(keyCode: bar.hotKeyCode, modifiers: bar.hotKeyModifiers)) didn't register: another app probably owns it.")
                                    .font(Typo.ui(size: 11)).foregroundStyle(Palette.error)
                            }
                        }
                    }
                }
            }
            SettingsGroup("Power") {
                SettingToggle("awake", isOn: Binding(get: { store.settings.keepAwakeWhileWorking ?? false },
                                                     set: { store.settings.keepAwakeWhileWorking = $0; AppDelegate.shared?.awake.update() }),
                              default: false)
                SettingToggle("screen", isOn: Binding(get: { store.settings.keepScreenOnWhileWorking ?? true },
                                                      set: { store.settings.keepScreenOnWhileWorking = $0; AppDelegate.shared?.awake.update() }),
                              default: true, enabled: store.settings.keepAwakeWhileWorking == true)
            }
            SettingsGroup("Notes") {
                SettingToggle("vim", isOn: Binding(get: { store.settings.vimNotes != false }, set: { store.settings.vimNotes = $0 }), default: true)
            }
        }
    }
}

// MARK: Appearance

struct AppearancePage: View {
    @Environment(AppModel.self) private var model
    @Binding var target: String?

    var body: some View {
        let store = model.store
        let fs = FontSettings.shared
        SettingsScroll(page: .appearance, target: $target) {
            SettingsGroup("Fonts") {
                SettingMenu("uiFont",
                            selection: Binding(get: { fs.uiFamily ?? "" }, set: { model.setFonts(ui: .some($0.isEmpty ? nil : $0)) }),
                            options: [("", "System (SF Pro)")] + Self.withCurrent(fs.uiFamilies, fs.uiFamily).map { ($0, $0) }, default: "", width: 190)
                SettingToggle("monoFollows", isOn: Binding(get: { fs.monoFollowsUI }, set: { model.setFonts(follow: $0) }), default: false)
                SettingMenu("codeFont",
                            selection: Binding(get: { fs.monoFamily ?? "" }, set: { model.setFonts(mono: .some($0.isEmpty ? nil : $0)) }),
                            options: [("", "System (SF Mono)")] + Self.withCurrent(fs.monoFamilies, fs.monoFamily).map { ($0, $0) },
                            default: "", enabled: !fs.monoFollowsUI, width: 190)
                SettingMenu("uiWeight", selection: Binding(get: { fs.uiWeight }, set: { model.setFontWeights(ui: $0) }),
                            options: FontWeightChoice.allCases.map { ($0, $0.title) }, default: .regular)
                SettingMenu("codeWeight", selection: Binding(get: { fs.monoWeight }, set: { model.setFontWeights(mono: $0) }),
                            options: FontWeightChoice.allCases.map { ($0, $0.title) }, default: .regular, enabled: !fs.monoFollowsUI)
                SettingRow("scale", changed: fs.scale != 1, onReset: { model.setFonts(scale: 1) }) {
                    HStack(spacing: 8) {
                        Slider(value: Binding(get: { fs.scale }, set: { model.setFonts(scale: ($0 * 20).rounded() / 20) }),
                               in: FontSettings.scaleRange).frame(width: 130)
                        Text("\(Int((fs.scale * 100).rounded()))%").font(Typo.mono(size: 12)).frame(width: 40, alignment: .trailing)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Preview").font(Typo.ui(size: 10.5, weight: .semibold)).foregroundStyle(.tertiary)
                    Text("Two goroutines can both see the token as expired.").font(Typo.ui(size: 13))
                    Text("if tok.ExpiresWithin(m.skew) { … }").font(Typo.mono(size: 12))
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10).padding(.horizontal, 12)
            }
            SettingsGroup("Chat") {
                SettingToggle("chatRail", isOn: Binding(get: { store.settings.showsChatRail }, set: { store.settings.chatRail = $0 ? nil : false }), default: true)
            }
        }
        .onAppear { fs.loadFamilies() }
    }

    /// Until the font list has loaded, still offer the chosen family so the picker shows it.
    private static func withCurrent(_ families: [String], _ current: String?) -> [String] {
        guard let current, !families.contains(current) else { return families }
        return [current] + families
    }
}

// MARK: Notifications

struct NotificationsPage: View {
    @Environment(AppModel.self) private var model
    @Binding var target: String?

    var body: some View {
        let store = model.store
        let sound = store.settings.notificationSound ?? ""
        SettingsScroll(page: .notifications, target: $target) {
            SettingsGroup("Alerts") {
                SettingToggle("notify", isOn: Binding(get: { store.settings.notifications }, set: { store.settings.notifications = $0 }), default: true)
                SettingToggle("doneFocused", isOn: Binding(get: { store.settings.notifiesDoneWhileFocused }, set: { store.settings.doneWhileFocused = $0 }),
                              default: false, enabled: store.settings.notifications)
                SettingRow("sound", changed: !sound.isEmpty, onReset: { store.settings.notificationSound = nil },
                           enabled: store.settings.notifications,
                           detail: NotificationSound.isPath(sound)
                               ? (FileManager.default.isReadableFile(atPath: sound) ? Format.tildify(sound) : "\(Format.tildify(sound)) not found, using the default sound") : nil,
                           detailIsError: NotificationSound.isPath(sound) && !FileManager.default.isReadableFile(atPath: sound)) {
                    HStack(spacing: 6) {
                        Picker("", selection: Binding(get: { sound }, set: { store.settings.notificationSound = $0.isEmpty ? nil : $0 })) {
                            Text("Default").tag("")
                            Text("Silent").tag(NotificationSound.silent)
                            Divider()
                            ForEach(NotificationSound.systemNames, id: \.self) { Text($0).tag($0) }
                            if NotificationSound.isPath(sound) {
                                Divider()
                                Text(URL(fileURLWithPath: sound).lastPathComponent).tag(sound)
                            }
                        }
                        .labelsHidden().frame(width: 150)
                        Button("Choose…") { chooseSound() }.controlSize(.small)
                        Button("Test") { NotificationSound.play(store.settings.notificationSound) }
                            .controlSize(.small).disabled(NotificationSound.usesDefault(store.settings.notificationSound))
                    }
                }
            }
        }
    }

    private func chooseSound() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio]
        panel.directoryURL = URL(fileURLWithPath: "/System/Library/Sounds")
        panel.message = "Choose a notification sound"
        if panel.runModal() == .OK, let url = panel.url {
            model.store.settings.notificationSound = url.path
            NotificationSound.play(url.path)
        }
    }
}
