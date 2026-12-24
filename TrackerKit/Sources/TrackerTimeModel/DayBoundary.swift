import Foundation

/// Tracking days that start at `boundaryHour` (default 03:00, docs/09 section 2) instead of midnight,
/// so late-night work counts towards the previous day.
///
/// A tracking day is named after the calendar date on which it starts: "19 Oct" runs from
/// 19.10. 03:00 to 20.10. 03:00. All calculations use the given calendar and are DST-safe:
/// days around a clock change are 23 or 25 hours long, and a boundary hour that does not exist on a
/// DST day is moved to the next existing time.
public enum DayBoundary {
    /// The tracking day that contains `date`.
    public static func interval(containing date: Date, boundaryHour: Int, calendar: Calendar = .current) -> DateInterval {
        let hour = min(max(boundaryHour, 0), 23)
        var start = boundary(onCalendarDayOf: date, hour: hour, calendar: calendar)
        if date < start {
            start = boundary(onCalendarDayOf: calendarDay(of: date, offset: -1, calendar: calendar), hour: hour, calendar: calendar)
        }
        let end = boundary(onCalendarDayOf: calendarDay(of: start, offset: 1, calendar: calendar), hour: hour, calendar: calendar)
        return DateInterval(start: start, end: max(start, end))
    }

    /// The tracking day that starts on the calendar date of `date` (ignoring the time of day).
    public static func interval(forCalendarDayOf date: Date, boundaryHour: Int, calendar: Calendar = .current) -> DateInterval {
        let hour = min(max(boundaryHour, 0), 23)
        return interval(containing: boundary(onCalendarDayOf: date, hour: hour, calendar: calendar), boundaryHour: hour, calendar: calendar)
    }

    /// All tracking days that overlap `range`, in order.
    public static func days(overlapping range: DateInterval, boundaryHour: Int, calendar: Calendar = .current) -> [DateInterval] {
        var result: [DateInterval] = []
        var day = interval(containing: range.start, boundaryHour: boundaryHour, calendar: calendar)
        while day.start < range.end || (range.duration == 0 && result.isEmpty) {
            result.append(day)
            guard day.end > day.start else { break }
            day = interval(containing: day.end, boundaryHour: boundaryHour, calendar: calendar)
        }
        return result
    }

    /// The calendar week (per `calendar.firstWeekday`) of the tracking day that contains `date`,
    /// from the first day's boundary to the boundary of the first day of the next week.
    public static func week(containing date: Date, boundaryHour: Int, calendar: Calendar = .current) -> DateInterval {
        period(.weekOfYear, containing: date, boundaryHour: boundaryHour, calendar: calendar)
    }

    /// The calendar month of the tracking day that contains `date`, boundary to boundary.
    public static func month(containing date: Date, boundaryHour: Int, calendar: Calendar = .current) -> DateInterval {
        period(.month, containing: date, boundaryHour: boundaryHour, calendar: calendar)
    }

    // MARK: - Private

    private static func period(_ component: Calendar.Component, containing date: Date, boundaryHour: Int, calendar: Calendar) -> DateInterval {
        let hour = min(max(boundaryHour, 0), 23)
        let day = interval(containing: date, boundaryHour: hour, calendar: calendar)
        guard let period = calendar.dateInterval(of: component, for: day.start) else { return day }
        let start = boundary(onCalendarDayOf: period.start, hour: hour, calendar: calendar)
        let end = boundary(onCalendarDayOf: period.end, hour: hour, calendar: calendar)
        return DateInterval(start: start, end: max(start, end))
    }

    /// `hour`:00 on the calendar day of `date`; a non-existent local time (DST gap) moves forward.
    static func boundary(onCalendarDayOf date: Date, hour: Int, calendar: Calendar) -> Date {
        let dayStart = calendar.startOfDay(for: date)
        guard hour > 0 else { return dayStart }
        return calendar.nextDate(
            after: dayStart,
            matching: DateComponents(hour: hour, minute: 0, second: 0),
            matchingPolicy: .nextTime,
            repeatedTimePolicy: .first,
            direction: .forward
        ) ?? dayStart.addingTimeInterval(TimeInterval(hour) * 3600)
    }

    /// A moment around noon on the calendar day `offset` days away from the day of `date`.
    private static func calendarDay(of date: Date, offset: Int, calendar: Calendar) -> Date {
        let noon = calendar.date(byAdding: .hour, value: 12, to: calendar.startOfDay(for: date)) ?? date
        return calendar.date(byAdding: .day, value: offset, to: noon) ?? noon.addingTimeInterval(TimeInterval(offset) * 86_400)
    }
}
