import Foundation

/// Formatting for the insight sentences – independent of the user's locale, so results are
/// deterministic (the time zone still comes from the calendar that is passed in).
public enum InsightsFormat {
    /// Weekday names, index = `Calendar.component(.weekday)` - 1 (Sunday first).
    static let weekdayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    static let shortMonthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    static let shortWeekdayNames = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]

    /// "45 min" below one hour, "1:20 h" from one hour on (rounded to whole minutes, negative values as positive).
    public static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((abs(seconds) / 60).rounded())
        if minutes < 60 { return "\(minutes) min" }
        return "\(minutes / 60):\(twoDigits(minutes % 60)) h"
    }

    /// Clock time "5:12" for minutes after midnight; values outside 0 ..< 1440 wrap (1530 → "1:30").
    public static func clock(minutes: Double) -> String {
        let total = Int(InsightsClock.normalized(minutes.rounded())) % 1440
        return "\(total / 60):\(twoDigits(total % 60))"
    }

    /// Clock time "5:12" of a date in the calendar's time zone.
    public static func clock(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return "\(parts.hour ?? 0):\(twoDigits(parts.minute ?? 0))"
    }

    /// "12%" (absolute value, rounded to whole percent).
    public static func percent(_ fraction: Double) -> String {
        "\(Int((abs(fraction) * 100).rounded()))%"
    }

    /// "2.4" – one decimal with a decimal point, "3" without a fractional part.
    public static func decimal(_ value: Double) -> String {
        let tenths = Int((abs(value) * 10).rounded())
        let sign = value < 0 && tenths > 0 ? "-" : ""
        return tenths % 10 == 0 ? "\(sign)\(tenths / 10)" : "\(sign)\(tenths / 10).\(tenths % 10)"
    }

    /// "Tuesday".
    public static func weekdayName(of date: Date, calendar: Calendar) -> String {
        weekdayNames[(calendar.component(.weekday, from: date) + 6) % 7]
    }

    /// "Tue".
    public static func shortWeekdayName(of date: Date, calendar: Calendar) -> String {
        shortWeekdayNames[(calendar.component(.weekday, from: date) + 6) % 7]
    }

    /// "14 Oct".
    public static func dayMonth(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.day, .month], from: date)
        return "\(parts.day ?? 0) \(shortMonthNames[((parts.month ?? 1) - 1) % 12])"
    }

    /// "5:00–8:00", "23:00–1:00".
    public static func hourRange(_ window: HourWindow) -> String {
        "\(window.startHour):00–\(window.endHour):00"
    }

    /// "9×".
    public static func count(_ value: Int) -> String { "\(value)×" }

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}
