import AppKit
import DashyCore
import SwiftUI

/// Settings → Voice: which voice reads agent replies aloud (with a preview on every voice), how fast, and what is
/// highlighted while it reads.
struct VoicePage: View {
    @Environment(AppModel.self) private var model
    @ViewState private var voices: [SpeechVoiceInfo] = []
    @Binding var target: String?

    init(target: Binding<String?> = .constant(nil)) { self._target = target }

    var body: some View {
        let store = model.store
        let speed = store.settings.speechSpeed
        let premium = voices.filter { $0.quality == .premium }.count
        let enhanced = voices.filter { $0.quality == .enhanced }.count
        SettingsScroll(page: .voice, target: $target) {
            SettingsGroup("Voice") {
                SettingRow("voiceList", changed: store.settings.speechVoice != nil, onReset: { store.settings.speechVoice = nil },
                           detail: premium + enhanced == 0
                               ? "No Enhanced or Premium voices installed: System Settings → Accessibility → Spoken Content → System voice → Manage Voices."
                               : "Installed: \(enhanced) Enhanced, \(premium) Premium.",
                           stacked: true) {
                    VStack(alignment: .leading, spacing: 6) {
                        ScrollView {
                            VStack(spacing: 0) {
                                voiceRow(id: nil, name: "System default", detail: "The voice your Mac uses for your language", quality: nil)
                                ForEach(voices) { v in
                                    Divider()
                                    voiceRow(id: v.id, name: v.name, detail: v.language, quality: v.quality)
                                }
                            }
                        }
                        .frame(maxHeight: 200)
                        Button("Open Accessibility settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension")!)
                        }
                        .controlSize(.small)
                    }
                }
            }
            SettingsGroup("Speed") {
                SettingRow("voiceSpeed", changed: speed != 1, onReset: { model.setSpeechSpeed(1) }) {
                    HStack(spacing: 8) {
                        Slider(value: Binding(get: { speed }, set: { model.setSpeechSpeed($0) }), in: 0.5...3).frame(width: 130)
                        Text(ListenPill.speedLabel(speed)).font(Typo.mono(size: 12)).frame(width: 44, alignment: .trailing)
                        previewButton(id: store.settings.speechVoice, label: "Preview")
                    }
                }
            }
            SettingsGroup("While reading", footer: "Press Listen under an agent message, or ⇧⌘L for the last reply. Paths, links and hashes are shortened when read.") {
                SettingMenu("voiceHighlight", selection: Binding(get: { store.settings.speechHighlight ?? "word" },
                                                                 set: { store.settings.speechHighlight = $0 == "word" ? nil : $0 }),
                            options: [("off", "Off"), ("sentence", "Sentence"), ("word", "Sentence and word")], default: "word")
                SettingToggle("voiceFollow", isOn: Binding(get: { store.settings.speechFollows }, set: { store.settings.speechFollow = $0 ? nil : false }), default: true)
                SettingMenu("voiceCode", selection: Binding(get: { store.settings.speechCodeMode },
                                                            set: { store.settings.speechCode = $0 == .skip ? nil : $0.rawValue }),
                            options: [(SpeechCodeMode.skip, "Skip them"), (SpeechCodeMode.announce, "Say “code block”")], default: .skip)
            }
        }
        .onAppear {
            voices = SpeechVoices.available()
            model.warmUpSpeech()
        }
        .onDisappear { if model.narrator.ownerId == AppModel.previewOwner { model.narrator.stop() } }
    }

    private func voiceRow(id: String?, name: String, detail: String, quality: SpeechVoiceInfo.Quality?) -> some View {
        let selected = model.store.settings.speechVoice == id
        return HStack(spacing: 8) {
            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(selected ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(name).font(Typo.ui(size: 12.5))
                    if let quality, quality != .standard {
                        Text(quality.label).font(Typo.ui(size: 10, weight: .semibold))
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                Text(detail).font(Typo.ui(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            previewButton(id: id, label: nil)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .onTapGesture { model.store.settings.speechVoice = id }
    }

    /// Speaks a sample with the voice; again (now a stop button) ends it.
    @ViewBuilder private func previewButton(id: String?, label: String?) -> some View {
        let playing = model.isPreviewing(id)
        Button { model.previewVoice(id) } label: {
            if let label {
                Label(playing ? "Stop" : label, systemImage: playing ? "stop.fill" : "play.fill")
            } else {
                Image(systemName: playing ? "stop.fill" : "play.fill").frame(width: 22, height: 22)
            }
        }
        .buttonStyle(.dashyBorderless)
        .controlSize(.small)
        .foregroundStyle(playing ? Color.accentColor : .secondary)
        .help(playing ? "Stop" : "Hear this voice")
    }
}
