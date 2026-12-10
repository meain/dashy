import Foundation

/// Parsing and slot rules for the custom snooze picker (week strip, time chips and a typed time).
public enum SnoozeTime {
    /// The chips offered under the calendar.
    public static let presets: [(hour: Int, minute: Int)] = [(8, 0), (9, 0), (12, 0), (14, 0), (17, 0)]

    /// "9", "930", "9:30", "0930", "3pm", "3:15 pm" → hour and minute; nil when it isn't a time.
    public static func parse(_ text: String) -> (hour: Int, minute: Int)? {
        let s = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !s.isEmpty else { return nil }
        var body = s
        var meridiem: String?
        for suffix in ["am", "pm"] where body.hasSuffix(suffix) {
            meridiem = suffix
            body = String(body.dropLast(2)).trimmingCharacters(in: .whitespaces)
        }
        let digits: String
        let parts = body.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2 {
            guard parts[0].count <= 2, parts[1].count == 2 else { return nil }
            digits = String(parts[0]) + String(parts[1])
        } else if parts.count == 1 {
            digits = String(parts[0])
        } else {
            return nil
        }
        guard digits.allSatisfy(\.isNumber), (1...4).contains(digits.count) else { return nil }
        var hour: Int
        var minute = 0
        if parts.count == 2 {
            hour = Int(parts[0])!
            minute = Int(parts[1])!
        } else if digits.count <= 2 {
            hour = Int(digits)!
        } else {
            hour = Int(digits.dropLast(2))!
            minute = Int(digits.suffix(2))!
        }
        if let meridiem {
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (meridiem == "pm" ? 12 : 0)
        }
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        return (hour, minute)
    }

    /// `day` at the given time.
    public static func date(_ day: Date, hour: Int, minute: Int, calendar: Calendar = .current) -> Date {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
    }

    /// "in 25 min", "in 3 h", "tomorrow", "in 4 days".
    public static func relative(_ date: Date, from now: Date = Date(), calendar: Calendar = .current) -> String {
        let minutes = Int((date.timeIntervalSince(now) / 60).rounded())
        if minutes < 60 { return "in \(max(minutes, 1)) min" }
        if minutes < 24 * 60 { return "in \(Int((Double(minutes) / 60).rounded())) h" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        return days == 1 ? "tomorrow" : "in \(days) days"
    }
}
