import Foundation
import Testing
@testable import TrackerTimeModel

@Suite("DayBoundary")
struct DayBoundaryTests {
    let calendar = Fixture.calendar
    func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date { Fixture.date(y, m, d, h, min) }

    @Test("A tracking day runs from 03:00 to 03:00")
    func boundaryHour() {
        let day = DayBoundary.interval(containing: date(2026, 10, 19, 12), boundaryHour: 3, calendar: calendar)
        #expect(day.start == date(2026, 10, 19, 3))
        #expect(day.end == date(2026, 10, 20, 3))
        #expect(day.duration == 24 * 3600)
    }

    @Test("Late-night work belongs to the previous day; 03:00 starts the new one")
    func lateNight() {
        let night = DayBoundary.interval(containing: date(2026, 10, 20, 2, 59), boundaryHour: 3, calendar: calendar)
        #expect(night.start == date(2026, 10, 19, 3))
        let morning = DayBoundary.interval(containing: date(2026, 10, 20, 3), boundaryHour: 3, calendar: calendar)
        #expect(morning.start == date(2026, 10, 20, 3))
    }

    @Test("Spring forward: the day containing the switch is 23 h long")
    func springForward() {
        // 29 Mar 2026: 02:00 CET → 03:00 CEST.
        let day = DayBoundary.interval(containing: date(2026, 3, 29, 1), boundaryHour: 3, calendar: calendar)
        #expect(day.start == date(2026, 3, 28, 3))
        #expect(day.end == date(2026, 3, 29, 3))
        #expect(day.duration == 23 * 3600)

        let next = DayBoundary.interval(containing: date(2026, 3, 29, 10), boundaryHour: 3, calendar: calendar)
        #expect(next.start == date(2026, 3, 29, 3))
        #expect(next.duration == 24 * 3600)
    }

    @Test("Fall back: the day containing the switch is 25 h long")
    func fallBack() {
        // 25 Oct 2026: 03:00 CEST → 02:00 CET.
        let day = DayBoundary.interval(containing: date(2026, 10, 25, 1), boundaryHour: 3, calendar: calendar)
        #expect(day.start == date(2026, 10, 24, 3))
        #expect(day.end == date(2026, 10, 25, 3))
        #expect(day.duration == 25 * 3600)
    }

    @Test("A boundary hour inside the DST gap moves to the next existing time")
    func boundaryInGap() {
        let day = DayBoundary.interval(containing: date(2026, 3, 29, 12), boundaryHour: 2, calendar: calendar)
        #expect(day.start == date(2026, 3, 29, 3))
        #expect(day.end == date(2026, 3, 30, 2))
    }

    @Test("Midnight boundary")
    func midnight() {
        let day = DayBoundary.interval(containing: date(2026, 10, 19, 0, 30), boundaryHour: 0, calendar: calendar)
        #expect(day.start == date(2026, 10, 19, 0))
        #expect(day.end == date(2026, 10, 20, 0))
    }

    @Test("Days, weeks and months use the boundary hour")
    func ranges() {
        let week = DayBoundary.week(containing: date(2026, 10, 21, 12), boundaryHour: 3, calendar: calendar)
        #expect(week.start == date(2026, 10, 19, 3)) // Monday
        #expect(week.end == date(2026, 10, 26, 3))
        #expect(week.duration == 7 * 24 * 3600 + 3600) // contains the switch to winter time

        let days = DayBoundary.days(overlapping: week, boundaryHour: 3, calendar: calendar)
        #expect(days.count == 7)
        #expect(days.first?.start == week.start)
        #expect(days.last?.end == week.end)

        let month = DayBoundary.month(containing: date(2026, 11, 1, 1), boundaryHour: 3, calendar: calendar)
        #expect(month.start == date(2026, 10, 1, 3)) // 1 Nov 01:00 still belongs to 31 Oct
        #expect(month.end == date(2026, 11, 1, 3))

        let named = DayBoundary.interval(forCalendarDayOf: date(2026, 10, 19, 1), boundaryHour: 3, calendar: calendar)
        #expect(named.start == date(2026, 10, 19, 3))
    }
}
