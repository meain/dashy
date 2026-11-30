import Foundation

/// A start time typed on the command line (`dashy-cli new --plan --at …`). Relative ("+20h", "in 3 days"),
/// a day with an optional time ("tomorrow 09:30", "monday", "2026-12-17 09:00") or a bare time ("18:30", today
/// or, when it has passed, tomorrow). A day with no time means 09:00. It must be in the future.
public enum StartTime {
    public struct Failure: Error, CustomStringConvertible {
        public let description: String
    }

    static let help = "Use +90m, +20h, +3d, \"in 2 hours\", \"tomorrow 09:30\", \"monday\", \"18:30\" or \"2026-12-17 09:00\"."

    public static func parse(_ input: String, now: Date = Date(), calendar: Calendar = .current) throws -> Date {
        let text = input.trimmingCharacters(in: .whitespaces).lowercased()
        guard !text.isEmpty else { throw Failure(description: "Empty start time. \(help)") }
        let date = try resolve(text, now: now, calendar: calendar)
        guard date > now else { throw Failure(description: "\"\(input)\" is in the past.") }
        return date
    }

    private static func resolve(_ text: String, now: Date, calendar: Calendar) throws -> Date {
        // Relative: "+90m", "in 2 hours", "3d".
        var rel = text
        if rel.hasPrefix("in ") { rel = String(rel.dropFirst(3)) }
        if rel.hasPrefix("+") { rel = String(rel.dropFirst()) }
        if let r = relative(rel) { return now.addingTimeInterval(r) }

        let words = text.split(separator: " ").map(String.init)
        // A date, with an optional time: "2026-12-17", "2026-12-17 09:00", "2026-12-17T09:00".
        let isoParts = text.replacingOccurrences(of: "t", with: " ").split(separator: " ").map(String.init)
        if let first = isoParts.first, let day = isoDay(first, calendar: calendar) {
            return try at(isoParts.dropFirst().first, on: day, calendar: calendar)
        }
        // A day word with an optional time.
        if let first = words.first {
            let timeWord = words.dropFirst().first
            if first == "today" { return try at(timeWord, on: calendar.startOfDay(for: now), calendar: calendar) }
            if first == "tomorrow", let d = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) {
                return try at(timeWord, on: d, calendar: calendar)
            }
            if let wd = weekday(first) {
                let today = calendar.component(.weekday, from: now)
                var ahead = (wd - today + 7) % 7
                if ahead == 0 { ahead = 7 }
                if let d = calendar.date(byAdding: .day, value: ahead, to: calendar.startOfDay(for: now)) {
                    return try at(timeWord, on: d, calendar: calendar)
                }
            }
        }
        // A bare time: today if it is still ahead, else tomorrow.
        if let (h, m) = clock(text) {
            let day = calendar.startOfDay(for: now)
            if let today = calendar.date(bySettingHour: h, minute: m, second: 0, of: day), today > now { return today }
            if let next = calendar.date(byAdding: .day, value: 1, to: day),
               let d = calendar.date(bySettingHour: h, minute: m, second: 0, of: next) { return d }
        }
        throw Failure(description: "Can't read \"\(text)\" as a start time. \(help)")
    }

    private static func relative(_ s: String) -> TimeInterval? {
        let digits = s.prefix { $0.isNumber }
        guard let n = Double(digits), n > 0 else { return nil }
        let unit = s.dropFirst(digits.count).trimmingCharacters(in: .whitespaces)
        switch unit {
        case "m", "min", "mins", "minute", "minutes": return n * 60
        case "h", "hr", "hrs", "hour", "hours": return n * 3600
        case "d", "day", "days": return n * 86400
        case "w", "week", "weeks": return n * 7 * 86400
        default: return nil
        }
    }

    private static func isoDay(_ s: String, calendar: Calendar) -> Date? {
        let p = s.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, s.split(separator: "-").count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }

    private static func clock(_ s: String) -> (Int, Int)? {
        let p = s.split(separator: ":")
        guard p.count == 2, let h = Int(p[0]), let m = Int(p[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return (h, m)
    }

    private static func at(_ time: String?, on day: Date, calendar: Calendar) throws -> Date {
        var h = 9, m = 0
        if let time {
            guard let c = clock(time) else { throw Failure(description: "Can't read \"\(time)\" as a time of day (HH:MM).") }
            (h, m) = c
        }
        guard let d = calendar.date(bySettingHour: h, minute: m, second: 0, of: day) else {
            throw Failure(description: "Can't make a time from that.")
        }
        return d
    }

    /// 1 is Sunday, as `Calendar.component(.weekday)`.
    private static func weekday(_ s: String) -> Int? {
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        guard s.count >= 3, let i = names.firstIndex(where: { $0.hasPrefix(s) }) else { return nil }
        return i + 1
    }
}
