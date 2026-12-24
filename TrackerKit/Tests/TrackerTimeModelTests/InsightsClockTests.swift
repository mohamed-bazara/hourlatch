import Foundation
import Testing
import TrackerCore
@testable import TrackerTimeModel

@Suite("Insights clock math and Formatting")
struct InsightsClockTests {
    typealias F = Fixture
    typealias S = Synth

    // MARK: - Hourly split

    @Test("Blocks are split exactly at hour boundaries")
    func hourlySplit() {
        var hours = [Double](repeating: 0, count: 24)
        InsightsClock.addHourly(from: S.time(0, "05:40"), to: S.time(0, "07:10"), into: &hours, calendar: F.calendar)
        #expect(hours[5] == 20)
        #expect(hours[6] == 60)
        #expect(hours[7] == 10)
        #expect(hours.reduce(0, +) == 90)
    }

    @Test("Hourly split across midnight and the 03:00 day boundary")
    func hourlyAcrossMidnight() {
        var hours = [Double](repeating: 0, count: 24)
        InsightsClock.addHourly(from: S.time(0, "23:30"), to: S.time(0, "00:30"), into: &hours, calendar: F.calendar)
        InsightsClock.addHourly(from: S.time(0, "01:30"), to: S.time(0, "02:59"), into: &hours, calendar: F.calendar)
        #expect(hours[23] == 30)
        #expect(hours[0] == 30)
        #expect(hours[1] == 30)
        #expect(hours[2] == 59)
        #expect(hours.reduce(0, +) == 149)
    }

    @Test("DST end: the repeated hour 2 gets both of its occurrences")
    func hourlyOnDSTDay() throws {
        let formatter = ISO8601DateFormatter()
        // 25 Oct 2026, Europe/Berlin: 01:30 CEST … 02:30 CET = two hours elapsed.
        let start = try #require(formatter.date(from: "2026-10-24T23:30:00Z"))
        let end = try #require(formatter.date(from: "2026-10-25T01:30:00Z"))
        var hours = [Double](repeating: 0, count: 24)
        InsightsClock.addHourly(from: start, to: end, into: &hours, calendar: F.calendar)
        #expect(hours[1] == 30)
        #expect(hours[2] == 90)
        #expect(hours.reduce(0, +) == 120)
    }

    @Test("Hourly profile of a period: averaged over work days, the 03:00 boundary maps to clock hours")
    func hourlyProfile() {
        let days = [
            S.timeline(0, [S.work("05:00", "06:30"), S.meeting("06:30", "07:00")]),
            S.timeline(1, [S.work("05:30", "06:00"), S.work("23:00", "01:00")]),
            S.freeDay(2),
        ]
        let insights = InsightsBuilder(calendar: F.calendar).build(current: days)
        #expect(insights.averagedWorkDayCount == 2)
        #expect(insights.hourlyWork.count == 24)
        #expect(insights.hourlyWork[5] == 45)      // (60 + 30) / 2
        #expect(insights.hourlyWork[6] == 30)      // (30 work + 30 meeting) / 2
        #expect(insights.hourlyWork[23] == 30)
        #expect(insights.hourlyWork[0] == 30)
        #expect(insights.hourlyWork[1] == 0)
    }

    // MARK: - Minutes of the day

    @Test("Day-scale minutes run on past midnight up to the next boundary")
    func dayScaleMinutes() {
        let day = S.day(0)
        #expect(InsightsClock.minute(of: S.time(0, "05:12"), dayStart: day.start, calendar: F.calendar) == 312)
        #expect(InsightsClock.minute(of: S.time(0, "23:59"), dayStart: day.start, calendar: F.calendar) == 1439)
        #expect(InsightsClock.minute(of: S.time(0, "01:30"), dayStart: day.start, calendar: F.calendar) == 1530)
        #expect(InsightsClock.minute(of: day.end, dayStart: day.start, calendar: F.calendar) == 1620)
        #expect(InsightsClock.minute(of: day.start, dayStart: day.start, calendar: F.calendar) == 180)
    }

    @Test("Wall-clock minutes on the DST day are not shifted by the extra hour")
    func dayScaleOnDSTDay() {
        let sunday = S.day(6) // 25 Oct 2026, clocks go back at 03:00
        let five = F.date(2026, 10, 25, 5)
        #expect(InsightsClock.minute(of: five, dayStart: sunday.start, calendar: F.calendar) == 300)
        let stats = DayStats(timeline: S.timeline(6, [S.work("05:00", "06:00")]), calendar: F.calendar)
        #expect(stats.workStartMinute == 300)
        #expect(stats.workEndMinute == 360)
    }

    @Test("Clock averages are robust across midnight and the day boundary")
    func clockAverage() {
        #expect(InsightsClock.average([]) == nil)
        #expect(InsightsClock.average([312]) == 312)
        // 02:30 (next morning, 1590 on the day scale) and 05:00 → 03:45, not midday.
        #expect(InsightsClock.average([1590, 300]) == 225)
        #expect(InsightsClock.average([150, 300]) == 225)
        // 23:00 and 01:00 → midnight.
        #expect(InsightsClock.average([1380, 1500]) == 0)
        #expect(InsightsClock.average([1380, 60]) == 0)
        // Ordinary values average linearly.
        #expect(InsightsClock.average([300, 310, 312, 314, 324]) == 312)
        // Widely spread ends: the clock is cut at the largest gap (01:00 … 17:00).
        #expect(InsightsClock.average([1020, 1080, 1380, 1500]) == 1245)
    }

    @Test("Placing a time of day on the tracking-day scale")
    func onDayScale() {
        #expect(InsightsClock.onDayScale(225, boundary: 180, isEnd: false) == 225)
        #expect(InsightsClock.onDayScale(150, boundary: 180, isEnd: false) == 1590)
        #expect(InsightsClock.onDayScale(180, boundary: 180, isEnd: false) == 180)
        #expect(InsightsClock.onDayScale(180, boundary: 180, isEnd: true) == 1620)
        #expect(InsightsClock.onDayScale(60, boundary: 180, isEnd: true) == 1500)
        #expect(InsightsClock.onDayScale(1410, boundary: 180, isEnd: true) == 1410)
    }

    @Test("Clock differences wrap around midnight")
    func clockDifference() {
        #expect(InsightsClock.difference(312, 326) == -14)
        #expect(InsightsClock.difference(30, 1410) == 60)
        #expect(InsightsClock.difference(1410, 30) == -60)
        #expect(InsightsClock.difference(1590, 300) == -150) // 02:30 vs 05:00 → 2.5 h earlier
    }

    // MARK: - Best hours

    static func profile(_ values: [Int: Double]) -> [Double] {
        (0..<24).map { values[$0] ?? 0 }
    }

    @Test("Strongest window: three equally strong hours")
    func bestWindowThreeHours() {
        let window = InsightsClock.bestWindow(Self.profile([5: 60, 6: 60, 7: 60, 9: 20]))
        #expect(window == HourWindow(startHour: 5, hourCount: 3, averageMinutesPerHour: 60))
        #expect(window.map(InsightsFormat.hourRange) == "5:00–8:00")
    }

    @Test("Strongest window: two hours stay two when the neighbours are weak")
    func bestWindowTwoHours() {
        let window = InsightsClock.bestWindow(Self.profile([8: 10, 9: 60, 10: 60, 11: 10, 15: 40]))
        #expect(window?.startHour == 9)
        #expect(window?.hourCount == 2)
        #expect(window?.endHour == 11)
    }

    @Test("Strongest window: widened to three hours when the neighbour is almost as strong")
    func bestWindowWidened() {
        let window = InsightsClock.bestWindow(Self.profile([9: 60, 10: 60, 11: 55, 8: 20]))
        #expect(window?.startHour == 9)
        #expect(window?.hourCount == 3)
    }

    @Test("Strongest window can wrap around midnight; none without work")
    func bestWindowWrap() {
        let window = InsightsClock.bestWindow(Self.profile([23: 50, 0: 50, 14: 20]))
        #expect(window?.startHour == 23)
        #expect(window?.hourCount == 2)
        #expect(window.map(InsightsFormat.hourRange) == "23:00–1:00")
        #expect(window?.contains(hour: 0) == true)
        #expect(window?.contains(hour: 1) == false)
        #expect(window?.contains(hour: 22) == false)
        #expect(InsightsClock.bestWindow(Self.profile([:])) == nil)
        #expect(InsightsClock.bestWindow([1, 2]) == nil)
    }

    // MARK: - Formatting

    @Test("Durations: minutes below one hour, h:mm from one hour")
    func durations() {
        #expect(InsightsFormat.duration(0) == "0 min")
        #expect(InsightsFormat.duration(29) == "0 min")
        #expect(InsightsFormat.duration(59) == "1 min")
        #expect(InsightsFormat.duration(45 * 60) == "45 min")
        #expect(InsightsFormat.duration(59 * 60 + 40) == "1:00 h")
        #expect(InsightsFormat.duration(60 * 60) == "1:00 h")
        #expect(InsightsFormat.duration(80 * 60) == "1:20 h")
        #expect(InsightsFormat.duration(135 * 60) == "2:15 h")
        #expect(InsightsFormat.duration(-14 * 60) == "14 min")
        #expect(InsightsFormat.duration(25 * 3600 + 5 * 60) == "25:05 h")
        // Rounded to the nearest minute – the app's `Format.duration` uses this for everything from one minute
        // on, so "Insights" and "Sources of Distraction" show the same value (1:02:59 h → "1:03 h").
        #expect(InsightsFormat.duration(3779) == "1:03 h")
    }

    @Test("Clock times, percent, decimals, counts")
    func numbers() {
        #expect(InsightsFormat.clock(minutes: 312) == "5:12")
        #expect(InsightsFormat.clock(minutes: 225) == "3:45")
        #expect(InsightsFormat.clock(minutes: 1530) == "1:30")
        #expect(InsightsFormat.clock(minutes: 1440) == "0:00")
        #expect(InsightsFormat.clock(minutes: -30) == "23:30")
        #expect(InsightsFormat.clock(minutes: 1439.6) == "0:00")
        #expect(InsightsFormat.clock(S.time(0, "07:05"), calendar: F.calendar) == "7:05")
        #expect(InsightsFormat.percent(0.1589) == "16%")
        #expect(InsightsFormat.percent(-0.35) == "35%")
        #expect(InsightsFormat.decimal(2.44) == "2.4")
        #expect(InsightsFormat.decimal(2.96) == "3")
        #expect(InsightsFormat.decimal(0.5) == "0.5")
        #expect(InsightsFormat.decimal(-1.5) == "-1.5")
        #expect(InsightsFormat.count(9) == "9×")
    }

    @Test("Weekday names and dates")
    func weekdays() {
        let names = (0..<7).map { InsightsFormat.weekdayName(of: S.day($0).start, calendar: F.calendar) }
        #expect(names == ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"])
        #expect(InsightsFormat.shortWeekdayName(of: S.day(1).start, calendar: F.calendar) == "Tue")
        #expect(InsightsFormat.dayMonth(S.day(1).start, calendar: F.calendar) == "20 Oct")
        #expect(InsightsFormat.dayMonth(F.date(2026, 3, 4, 12), calendar: F.calendar) == "4 Mar")
    }
}
