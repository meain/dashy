import Foundation
import Testing
@testable import DashyCore

@Suite struct StartTimeTests {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c
    }
    /// Friday 27 Nov 2026, 11:40.
    private var now: Date { cal.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 11, minute: 40))! }
    private func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }

    @Test func relativeTimes() throws {
        #expect(try StartTime.parse("+90m", now: now) == now.addingTimeInterval(5400))
        #expect(try StartTime.parse("+20h", now: now) == now.addingTimeInterval(20 * 3600))
        #expect(try StartTime.parse("in 3 days", now: now) == now.addingTimeInterval(3 * 86400))
        #expect(try StartTime.parse("2 weeks", now: now) == now.addingTimeInterval(14 * 86400))
    }

    @Test func daysAndTimes() throws {
        #expect(try StartTime.parse("tomorrow", now: now) == at(2026, 11, 28, 9))
        #expect(try StartTime.parse("Tomorrow 09:30", now: now) == at(2026, 11, 28, 9, 30))
        #expect(try StartTime.parse("monday", now: now) == at(2026, 11, 30, 9))
        // Today's own weekday means next week.
        #expect(try StartTime.parse("fri 08:00", now: now) == at(2026, 12, 4, 8))
        #expect(try StartTime.parse("2026-12-17", now: now) == at(2026, 12, 17, 9))
        #expect(try StartTime.parse("2026-12-17 14:15", now: now) == at(2026, 12, 17, 14, 15))
        #expect(try StartTime.parse("2026-12-17T14:15", now: now) == at(2026, 12, 17, 14, 15))
    }

    @Test func aBareTimeIsTodayUnlessItHasPassed() throws {
        #expect(try StartTime.parse("18:30", now: now) == at(2026, 11, 27, 18, 30))
        #expect(try StartTime.parse("09:00", now: now) == at(2026, 11, 28, 9))
    }

    @Test func badInputIsRefusedWithAHelpfulMessage() {
        for bad in ["", "soon", "25:00", "2026-12-17 9am", "0m"] {
            #expect(throws: StartTime.Failure.self) { try StartTime.parse(bad, now: now) }
        }
        #expect(throws: StartTime.Failure.self) { try StartTime.parse("2026-11-01", now: now) }
        #expect(throws: StartTime.Failure.self) { try StartTime.parse("today 08:00", now: now) }
    }
}
