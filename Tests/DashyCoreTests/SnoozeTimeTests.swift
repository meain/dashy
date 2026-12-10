import Foundation
import Testing
@testable import DashyCore

@Suite struct SnoozeTimeTests {
    @Test func parsesCommonForms() {
        let cases: [(String, Int, Int)] = [
            ("9", 9, 0), ("930", 9, 30), ("9:30", 9, 30), ("0930", 9, 30), ("1530", 15, 30),
            ("3pm", 15, 0), ("3:15 pm", 15, 15), ("12am", 0, 0), ("12pm", 12, 0), ("  17:00 ", 17, 0),
        ]
        for (text, h, m) in cases {
            let t = SnoozeTime.parse(text)
            #expect(t?.hour == h && t?.minute == m, "\(text)")
        }
    }

    @Test func rejectsNonsense() {
        for text in ["", "abc", "25", "9:60", "13pm", "0pm", "1:2", "12345", "9:3:0"] {
            #expect(SnoozeTime.parse(text) == nil, "\(text)")
        }
    }

    @Test func relativeWording() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_796_900_400) // Thu 10 Dec 2026 11:00 UTC
        #expect(SnoozeTime.relative(now.addingTimeInterval(25 * 60), from: now, calendar: cal) == "in 25 min")
        #expect(SnoozeTime.relative(now.addingTimeInterval(4 * 3600), from: now, calendar: cal) == "in 4 h")
        #expect(SnoozeTime.relative(now.addingTimeInterval(22 * 3600), from: now, calendar: cal) == "in 22 h")
        #expect(SnoozeTime.relative(now.addingTimeInterval(26 * 3600), from: now, calendar: cal) == "tomorrow")
        #expect(SnoozeTime.relative(now.addingTimeInterval(4 * 86400), from: now, calendar: cal) == "in 4 days")
    }
}
