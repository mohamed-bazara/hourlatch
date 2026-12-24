import Foundation

/// Wall-clock arithmetic for the insights (minutes of the day, averages across midnight, hourly split).
enum InsightsClock {
    static let minutesPerDay = 1440.0

    /// Wall-clock minutes of `date` after midnight of the calendar date on which `dayStart` lies.
    /// A date on a later calendar date adds 1440 per day (01:30 the next morning = 1530).
    /// Uses the clock reading, so DST days do not shift the value by an hour.
    static func minute(of date: Date, dayStart: Date, calendar: Calendar) -> Double {
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        let clock = Double(parts.hour ?? 0) * 60 + Double(parts.minute ?? 0) + Double(parts.second ?? 0) / 60
        let dayOffset = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: dayStart), to: calendar.startOfDay(for: date)
        ).day ?? 0
        return clock + Double(dayOffset) * minutesPerDay
    }

    /// `minutes` wrapped into 0 ..< 1440.
    static func normalized(_ minutes: Double) -> Double {
        let value = minutes.truncatingRemainder(dividingBy: minutesPerDay)
        return value < 0 ? value + minutesPerDay : value
    }

    /// Average time of day (0 ..< 1440) of clock values in any scale.
    ///
    /// The clock is cut at the largest gap between the values and the rest is averaged linearly, so 02:30 and
    /// 05:00 average to 03:45 and 23:00 and 01:00 to 00:00 – no matter on which side of midnight or the day
    /// boundary a value lies. Ties: the gap across midnight wins, then the earliest gap.
    static func average(_ minutes: [Double]) -> Double? {
        guard !minutes.isEmpty else { return nil }
        let values = minutes.map(normalized).sorted()
        var cut = 0
        var largestGap = values[0] + minutesPerDay - values[values.count - 1]
        for index in values.indices.dropFirst() {
            let gap = values[index] - values[index - 1]
            if gap > largestGap {
                largestGap = gap
                cut = index
            }
        }
        var sum = 0.0
        for (index, value) in values.enumerated() {
            sum += index < cut ? value + minutesPerDay : value
        }
        return normalized(sum / Double(values.count))
    }

    /// Typical value (median) of times on the tracking-day scale (minutes after midnight of the day's start
    /// date, so times after midnight are ≥ 1440 – see ``DayStats/workStartMinute``).
    ///
    /// Unlike the clock-circular ``average(_:)`` it keeps the order of the tracking day, so the result always
    /// lies between the earliest and the latest value; and a rare late-evening or after-midnight start does not
    /// drag the typical start away from all the ordinary ones. Even counts: mean of the two middle values.
    static func dayScaleMedian(_ minutes: [Double]) -> Double? {
        guard !minutes.isEmpty else { return nil }
        let sorted = minutes.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    /// A time of day (0 ..< 1440) placed on the tracking-day scale starting at `boundary` (minutes, 0 ..< 1440):
    /// starts land in `boundary ..< boundary + 1440`, ends in `boundary + ε ... boundary + 1440` (an end exactly
    /// at the boundary is the end of the day, not its beginning).
    static func onDayScale(_ timeOfDay: Double, boundary: Double, isEnd: Bool) -> Double {
        let value = normalized(timeOfDay)
        let before = isEnd ? value <= boundary : value < boundary
        return before ? value + minutesPerDay : value
    }

    /// `a - b` on the clock, wrapped to -720 ... 720 (positive = later).
    static func difference(_ a: Double, _ b: Double) -> Double {
        let value = normalized(a - b)
        return value > minutesPerDay / 2 ? value - minutesPerDay : value
    }

    /// Adds the minutes of `start ..< end` to `hours` (24 slots, index = clock hour), split exactly at the
    /// clock-hour boundaries.
    static func addHourly(from start: Date, to end: Date, into hours: inout [Double], calendar: Calendar) {
        var cursor = start
        while cursor < end {
            let hour = calendar.component(.hour, from: cursor)
            var hourEnd = calendar.dateInterval(of: .hour, for: cursor)?.end ?? cursor.addingTimeInterval(3600)
            if hourEnd <= cursor { hourEnd = cursor.addingTimeInterval(3600) }
            let next = min(hourEnd, end)
            if hours.indices.contains(hour) { hours[hour] += next.timeIntervalSince(cursor) / 60 }
            cursor = next
        }
    }

    /// The strongest window of 2 or 3 contiguous hours (circular over midnight).
    ///
    /// The window with the highest average minutes per hour wins (with a minimum length of 2 h, the best window
    /// always has 2 or 3 hours). Ties: the longer, then the earlier one. A 2-h winner is widened to 3 h when the
    /// better neighbour keeps at least 90% of its average – a three-hour block is the more useful pattern.
    static func bestWindow(_ hours: [Double]) -> HourWindow? {
        guard hours.count == 24, hours.contains(where: { $0 > 0 }) else { return nil }
        func average(_ start: Int, _ count: Int) -> Double {
            (0..<count).reduce(0) { $0 + hours[(start + $1) % 24] } / Double(count)
        }
        var best: HourWindow?
        for count in [3, 2] {
            for start in 0..<24 {
                let value = average(start, count)
                if value > (best?.averageMinutesPerHour ?? 0) + 1e-9 {
                    best = HourWindow(startHour: start, hourCount: count, averageMinutesPerHour: value)
                }
            }
        }
        guard var window = best else { return nil }
        if window.hourCount == 2 {
            let before = HourWindow(startHour: (window.startHour + 23) % 24, hourCount: 3, averageMinutesPerHour: average((window.startHour + 23) % 24, 3))
            let after = HourWindow(startHour: window.startHour, hourCount: 3, averageMinutesPerHour: average(window.startHour, 3))
            let wider = after.averageMinutesPerHour >= before.averageMinutesPerHour ? after : before
            if wider.averageMinutesPerHour >= 0.9 * window.averageMinutesPerHour { window = wider }
        }
        return window
    }
}
