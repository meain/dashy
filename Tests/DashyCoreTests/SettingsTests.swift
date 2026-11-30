import Foundation
import Testing
@testable import DashyCore

@Suite struct SettingsDecoding {
    @Test func oldStateWithoutSoundDecodes() throws {
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"notifications":true}"#.utf8))
        #expect(s.notificationSound == nil)
    }

    @Test func soundRoundTrips() throws {
        var s = AppSettings()
        s.notificationSound = "/tmp/ding.wav"
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        #expect(back.notificationSound == "/tmp/ding.wav")
    }

    @Test func doneWhileFocusedDefaultsOffAndRoundTrips() throws {
        var s = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"notifications":true}"#.utf8))
        #expect(!s.notifiesDoneWhileFocused)
        s.doneWhileFocused = true
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        #expect(back.notifiesDoneWhileFocused)
    }

    @Test func doneNotificationPolicy() {
        #expect(DoneNotifyPolicy.suppress(watching: true, appActive: true, allowFocused: true))
        #expect(DoneNotifyPolicy.suppress(watching: false, appActive: true, allowFocused: false))
        #expect(!DoneNotifyPolicy.suppress(watching: false, appActive: true, allowFocused: true))
        #expect(!DoneNotifyPolicy.suppress(watching: false, appActive: false, allowFocused: false))
    }

    @Test func quickRepliesDefaultAndEdit() throws {
        var s = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"notifications":true}"#.utf8))
        #expect(s.quickReplyChips.count == ChipPrompt.allCases.count)
        #expect(s.quickReplyChips(for: .working).map(\.label) == ["Keep going", "Summarize"])
        s.editQuickReplies { $0.append(QuickReplyChip(label: "Check CI", prompt: "Watch CI.", when: .idle)) }
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        #expect(back.quickReplyChips(for: .idle).last?.label == "Check CI")
        s.editQuickReplies { $0.removeLast() }
        #expect(s.quickReplies == nil)
        // Old per-chip wording still shows until the list is edited.
        s.chipPrompts = ["commit": "Commit it."]
        #expect(s.quickReplyChips.first { $0.id == "commit" }?.prompt == "Commit it.")
        s.resetQuickReplies()
        #expect(s.chipPrompts == nil)
        // Rows with an empty label or message stay off the card.
        s.editQuickReplies { $0[0].prompt = "  " }
        #expect(s.quickReplyChips(for: .working).map(\.label) == ["Summarize"])
    }
}
