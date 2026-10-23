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
}
