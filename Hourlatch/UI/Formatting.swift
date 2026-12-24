import SwiftUI
import TrackerCore
import TrackerTimeModel

/// Formatting for the views – fixed to English, independent of the system language, so the app reads
/// the same everywhere ("Tue 20 Oct", "8:28", "3:25 h").
enum Format {
    /// Gregorian, British English, weeks from Monday (ISO), current time zone.
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_GB")
        calendar.timeZone = .autoupdatingCurrent
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }()

    private static let monthNames = [
        "January", "February", "March", "April", "May", "June",
        "July", "August", "September", "October", "November", "December",
    ]

    // MARK: Durations

    /// "3:25 h", "12 min", "40 s"; nothing at all is "0 min". From one minute on rounded to the nearest minute,
    /// exactly like the insight sentences (``InsightsFormat/duration(_:)``), so a value reads the same everywhere.
    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        if total <= 0 { return "0 min" }
        if total < 60 { return "\(total) s" }
        return InsightsFormat.duration(seconds)
    }

    /// The zero style of key figures: "–" for no time at all, else ``duration(_:)``.
    /// "42%" (whole percent; "<1%" for tiny non-zero shares).
    static func percent(_ fraction: Double) -> String {
        let value = fraction * 100
        if value > 0, value < 1 { return "<1%" }
        return "\(Int(value.rounded()))%"
    }

    static func durationOrDash(_ seconds: TimeInterval) -> String {
        seconds.rounded() <= 0 ? "–" : duration(seconds)
    }

    /// "3:25" (hours:minutes, for the menu bar), rounded like ``duration(_:)``.
    static func hoursMinutes(_ seconds: TimeInterval) -> String {
        let minutes = max(0, Int((seconds / 60).rounded()))
        return String(format: "%d:%02d", minutes / 60, minutes % 60)
    }

    /// Hours as a number for chart values.
    static func hours(_ seconds: TimeInterval) -> Double { seconds / 3600 }

    /// Axis label for a value in hours, one style for every duration axis: "0 h", "30 min", "1 h", "1:30 h".
    static func axisDuration(_ hours: Double) -> String {
        if hours <= 0 { return "0 h" }
        let minutes = Int((hours * 60).rounded())
        if minutes % 60 == 0 { return "\(minutes / 60) h" }
        return InsightsFormat.duration(Double(minutes) * 60)
    }

    // MARK: Clock times

    /// "8:28" or "–".
    static func time(_ date: Date?) -> String {
        guard let date else { return "–" }
        return InsightsFormat.clock(date, calendar: calendar)
    }

    /// "8:28–9:05".
    static func timeRange(_ start: Date, _ end: Date) -> String {
        "\(time(start))–\(time(end))"
    }

    /// Minutes after midnight on the insights day scale → "5:12" (values ≥ 1440 wrap).
    static func clock(minutes: Double) -> String {
        InsightsFormat.clock(minutes: minutes)
    }

    // MARK: Dates

    /// "Tue 20 Oct" (with year if it is not the current one).
    static func day(_ date: Date) -> String {
        "\(InsightsFormat.shortWeekdayName(of: date, calendar: calendar)) \(dayMonth(date))"
    }

    /// "20 Oct" (with year if it is not the current one: "20 Oct 2025").
    static func dayMonth(_ date: Date) -> String {
        let text = InsightsFormat.dayMonth(date, calendar: calendar)
        let year = calendar.component(.year, from: date)
        return year == calendar.component(.year, from: Date()) ? text : "\(text) \(year)"
    }

    /// "Tuesday".
    static func weekday(_ date: Date) -> String {
        InsightsFormat.weekdayName(of: date, calendar: calendar)
    }

    /// "Tue".
    static func weekdayShort(_ date: Date) -> String {
        InsightsFormat.shortWeekdayName(of: date, calendar: calendar)
    }

    /// "October 2026".
    static func month(_ date: Date) -> String {
        let parts = calendar.dateComponents([.month, .year], from: date)
        return "\(monthNames[((parts.month ?? 1) - 1) % 12]) \(parts.year ?? 0)"
    }

    /// "13–19 Oct" / "28 Sep–4 Oct" for the tracking days of a range (end exclusive).
    static func dayRange(_ range: DateInterval) -> String {
        // The last tracking day starts about a day before the range ends (at the day boundary).
        dayRange(first: range.start, last: max(range.start, range.end.addingTimeInterval(-86_399)))
    }

    /// "13–19 Oct" / "28 Sep–4 Oct" / "20 Oct" from the first to the last day (both included).
    static func dayRange(first: Date, last: Date) -> String {
        let start = calendar.dateComponents([.day, .month, .year], from: first)
        let end = calendar.dateComponents([.day, .month, .year], from: last)
        if start == end { return dayMonth(first) }
        if start.month == end.month, start.year == end.year {
            return "\(start.day ?? 0)–\(dayMonth(last))"
        }
        return "\(dayMonth(first))–\(dayMonth(last))"
    }

    /// "20 Oct, 8:28" or "–".
    static func dateTime(_ date: Date?) -> String {
        guard let date else { return "–" }
        return "\(dayMonth(date)), \(time(date))"
    }

    // MARK: Counts

    /// "1 break", "3 breaks", "no breaks".
    static func count(_ value: Int, _ singular: String, _ plural: String, none: String? = nil) -> String {
        if value == 0, let none { return none }
        return "\(value) \(value == 1 ? singular : plural)"
    }

    // MARK: Names

    static func stateName(_ state: TimeState) -> String {
        TimeModelLabels.name(of: state)
    }

    static func categoryName(_ id: String?) -> String {
        guard let id else { return "–" }
        return TimeModelLabels.categoryName(id)
    }

    static func projectName(_ name: String?) -> String {
        name ?? TimeModelLabels.noProject
    }
}

/// Registers a visible view with the engine (timeline refresh while visible).
struct EngineVisibility: ViewModifier {
    let engine: TrackerEngine

    func body(content: Content) -> some View {
        content
            .onAppear { engine.viewAppeared() }
            .onDisappear { engine.viewDisappeared() }
    }
}

extension View {
    func tracksVisibility(of engine: TrackerEngine) -> some View {
        modifier(EngineVisibility(engine: engine))
    }
}
