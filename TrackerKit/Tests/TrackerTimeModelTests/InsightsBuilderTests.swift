import Foundation
import Testing
import TrackerCore
@testable import TrackerTimeModel

@Suite("InsightsBuilder")
struct InsightsBuilderTests {
    typealias F = Fixture
    typealias S = Synth

    // MARK: - Fixture week

    /// Current week (Mon 19 Oct – Sun 25 Oct): starts 5:00, 5:10, 5:12, 5:14, 5:24 (avg. 5:12), a YouTube
    /// distraction every day, the longest focus (2:15 h) on Tuesday, meetings with preparation Mon + Wed.
    static var currentWeek: [DayTimeline] {
        func day(_ offset: Int, start: String, distraction: String, distractionEnd: String, meeting: Bool) -> DayTimeline {
            var blocks = [
                S.work(start, distraction),
                S.distraction(distraction, distractionEnd),
            ]
            if meeting {
                blocks += [
                    S.work(distractionEnd, "08:30"),
                    S.work("08:30", "09:00", project: "Client B", organization: "Products", activity: .meetingPrep),
                    S.meeting("09:00", "10:00"),
                ]
            } else {
                blocks.append(S.work(distractionEnd, "09:00"))
            }
            return S.timeline(offset, blocks, contextSwitches: 3)
        }
        return [
            day(0, start: "05:00", distraction: "07:00", distractionEnd: "07:04", meeting: true),
            day(1, start: "05:10", distraction: "07:25", distractionEnd: "07:29", meeting: false),
            day(2, start: "05:12", distraction: "07:00", distractionEnd: "07:04", meeting: true),
            day(3, start: "05:14", distraction: "07:00", distractionEnd: "07:04", meeting: false),
            day(4, start: "05:24", distraction: "07:00", distractionEnd: "07:04", meeting: false),
            S.freeDay(5),
            S.freeDay(6),
        ]
    }

    /// Previous week: Mon–Fri 5:26–9:00 without interruptions.
    static var previousWeek: [DayTimeline] {
        (-7 ... -3).map { S.simpleDay($0, "05:26", "09:00") } + [S.freeDay(-2), S.freeDay(-1)]
    }

    let builder = InsightsBuilder(calendar: F.calendar, period: .week)

    // MARK: - Aggregation

    @Test("Days, totals and averages of a week")
    func aggregation() {
        let insights = builder.build(current: Self.currentWeek, previous: Self.previousWeek)
        #expect(insights.days.count == 7)
        #expect(insights.range == DateInterval(start: S.day(0).start, end: S.day(6).end))
        #expect(insights.workDayCount == 5)
        #expect(insights.averagedWorkDayCount == 5)
        #expect(insights.days.map(\.isWorkDay) == [true, true, true, true, true, false, false])
        #expect(insights.days.map { $0.totalWork / 60 } == [296, 226, 284, 222, 212, 0, 0])
        #expect(insights.totals.totalWork == 1240 * 60)
        #expect(insights.totals.meeting == 120 * 60)
        #expect(insights.totals.work == 1120 * 60)
        #expect(insights.totals.distraction == 20 * 60)
        #expect(insights.totals.distractionCount == 5)
        #expect(insights.totals.meetingCount == 2)
        #expect(insights.totals.contextSwitches == 15)
        #expect(insights.totals.focusSessionCount == 10)
        #expect(insights.averageWorkPerWorkDay == 248 * 60)
        #expect(insights.averageDistractionPerWorkDay == 4 * 60)
        #expect(insights.averageWorkStart == 312)
        #expect(insights.averageWorkEnd == 540) // median of 600, 540, 600, 540, 540
        #expect(!insights.isEmpty)
    }

    @Test("Per-day stats for cards and charts")
    func dayStats() throws {
        let insights = builder.build(current: Self.currentWeek)
        let tuesday = try #require(insights.days.first { $0.day == S.day(1) })
        #expect(tuesday.workStart == S.time(1, "05:10"))
        #expect(tuesday.workEnd == S.time(1, "09:00"))
        #expect(tuesday.workStartMinute == 310)
        #expect(tuesday.workEndMinute == 540)
        #expect(tuesday.longestFocus == 135 * 60)
        #expect(tuesday.longestFocusInterval == DateInterval(start: S.time(1, "05:10"), end: S.time(1, "07:25")))
        #expect(tuesday.focusSessionCount == 2)
        #expect(tuesday.focusTime == 226 * 60)
        #expect(tuesday.distractionCount == 1)
        #expect(tuesday.distraction == 4 * 60)
        #expect(tuesday.contextSwitches == 3)
        #expect(tuesday.isComplete)
        #expect(tuesday.id == S.day(1).start)
    }

    @Test("Hourly profile and the strongest time")
    func hourly() {
        let insights = builder.build(current: Self.currentWeek)
        let hours = insights.hourlyWork
        #expect(hours[4] == 0)
        #expect(hours[5] == 48)   // (60 + 50 + 48 + 46 + 36) / 5
        #expect(hours[6] == 60)
        #expect(hours[7] == 56)   // 4 min YouTube every day
        #expect(hours[8] == 60)
        #expect(hours[9] == 24)   // two 1-h meetings / 5 days
        #expect(hours[10] == 0)
        #expect(insights.bestHours?.startHour == 6)
        #expect(insights.bestHours?.hourCount == 3)
    }

    @Test("Focus figures over the period")
    func focus() {
        let focus = builder.build(current: Self.currentWeek).focus
        #expect(focus.longest == 135 * 60)
        #expect(focus.longestDay == S.day(1))
        #expect(focus.longestInterval == DateInterval(start: S.time(1, "05:10"), end: S.time(1, "07:25")))
        #expect(focus.sessionCount == 10)
        #expect(focus.averageSessionsPerWorkDay == 2)
        #expect(focus.sessionTime == 1120 * 60)
    }

    @Test("Average start and end follow the order of the tracking day across the 03:00 boundary")
    func averagesAcrossBoundary() {
        let days = [
            // Only a late-night session: starts 02:30 the next morning, ends at the day boundary.
            S.simpleDay(0, "02:30", "27:00"),
            S.simpleDay(1, "05:00", "23:30"),
            S.simpleDay(2, "03:45", "00:30"),
        ]
        let insights = builder.build(current: days)
        #expect(insights.days.map(\.workStartMinute) == [1590, 300, 225])
        #expect(insights.days.map(\.workEndMinute) == [1620, 1410, 1470])
        // The late-night start is the latest start of the tracking day, not an early one: typical start 05:00.
        #expect(insights.averageWorkStart == 300)
        // 23:30, 00:30 and 03:00 → 00:30, after midnight on the day scale.
        #expect(insights.averageWorkEnd == 1470)
        #expect(insights.insights.first { $0.id == "workStart" }?.text == "Avg. work start 5:00")
    }

    @Test("A late-evening start does not become an early-morning average")
    func lateEveningStart() throws {
        // Starts 04:00, 23:00 (a Sunday-evening session), 04:00 – the clock-circular mean gave 02:20.
        let insights = builder.build(current: [
            S.simpleDay(0, "04:00", "08:00"), S.simpleDay(1, "23:00", "23:30"), S.simpleDay(2, "04:00", "08:00"),
        ])
        let start = try #require(insights.averageWorkStart)
        #expect(start == 240)
        let starts = insights.days.compactMap(\.workStartMinute)
        #expect(start >= starts.min()! && start <= starts.max()!)

        // Mon–Fri at 05:00 plus a Sunday session at 21:00: the typical start stays 05:00.
        let week = builder.build(current: (0...4).map { S.simpleDay($0, "05:00", "09:00") } + [S.simpleDay(6, "21:00", "22:00")])
        #expect(week.averageWorkStart == 300)
    }

    @Test("Ends at the day boundary and after midnight average on the clock")
    func endsAcrossMidnight() throws {
        let days = [
            S.simpleDay(0, "20:00", "23:30"),
            S.simpleDay(1, "20:00", "00:30"),
            S.simpleDay(2, "20:00", "01:30"),
        ]
        let insights = builder.build(current: days)
        #expect(insights.days.map(\.workEndMinute) == [1410, 1470, 1530])
        #expect(insights.averageWorkEnd == 1470)
        #expect(InsightsFormat.clock(minutes: try #require(insights.averageWorkEnd)) == "0:30")
    }

    @Test("The running day counts in totals but not in averages")
    func runningDay() {
        let days = (0...2).map { S.simpleDay($0, "06:00", "12:00") }
            + [S.timeline(3, [S.work("08:00", "09:00")], until: "09:00")]
        let insights = builder.build(current: days)
        #expect(insights.workDayCount == 4)
        #expect(insights.averagedWorkDayCount == 3)
        #expect(insights.totals.totalWork == 19 * 3600)
        #expect(insights.averageWorkPerWorkDay == 6 * 3600)
        #expect(insights.hourlyWork[8] == 60)   // today's 8–9 is not averaged in
        // Start: all four days (6:00, 6:00, 6:00, 8:00) → 6:00; end: complete days only → 12:00.
        #expect(insights.averageWorkStart == 360)
        #expect(insights.averageWorkEnd == 720)
    }

    @Test("Only a running day: averages use it")
    func onlyRunningDay() {
        let today = S.timeline(0, [S.work("05:10", "07:25"), S.distraction("07:25", "07:31"), S.work("07:31", "08:00")], until: "08:00")
        let insights = InsightsBuilder(calendar: F.calendar, period: .day).build(current: [today])
        #expect(insights.averagedWorkDayCount == 1)
        #expect(insights.averageWorkPerWorkDay == 164 * 60)
        #expect(insights.averageWorkEnd == nil)
        #expect(insights.averageWorkStart == 310)
        #expect(insights.insights.map(\.text) == [
            "Longest focus session: 2:15 h (5:10–7:25)",
            "Top distraction: youtube.com (6 min, 1×)",
        ])
    }

    // MARK: - Distraction sources

    @Test("Distraction sources: domain across browsers, then app; ranked by time, then count")
    func distractionSources() {
        let chromeYouTube = Fixture.App(bundleID: "com.google.Chrome", name: "Google Chrome", domain: "youtube.com")
        let reddit = Fixture.App(bundleID: "com.apple.Safari", name: "Safari", domain: "reddit.com")
        let days = [
            S.timeline(0, [
                S.work("08:00", "09:00"),
                S.distraction("09:00", "09:04"),
                S.work("09:04", "10:00"),
                S.distraction("10:00", "10:05", F.spotify),
                S.work("10:05", "11:00"),
                S.distraction("11:00", "11:04"),
                S.work("11:04", "12:00"),
                S.distraction("12:00", "12:10", reddit),
            ]),
            S.timeline(1, [
                S.work("08:00", "09:00"),
                S.distraction("09:00", "09:04"),
                S.work("09:04", "10:00"),
                S.distraction("10:00", "10:03", chromeYouTube),
                S.work("10:03", "11:00"),
                S.distraction("11:00", "11:05", F.spotify),
            ]),
        ]
        let sources = builder.build(current: days).distractionSources
        #expect(sources.map(\.label) == ["youtube.com", "Spotify", "reddit.com"])
        #expect(sources.map { $0.time / 60 } == [15, 10, 10])
        #expect(sources.map(\.count) == [4, 2, 1])
        #expect(sources[0].domain == "youtube.com")
        #expect(sources[0].appName == "Safari")
        #expect(sources[1].domain == nil)
        #expect(sources[1].bundleID == "com.spotify.client")
        #expect(sources[1].id == "com.spotify.client")
    }

    @Test("Distraction sources: two sites back to back in one block both count (real builder)")
    func distractionSourcesWithinOneBlock() throws {
        let reddit = Fixture.App(bundleID: "com.apple.Safari", name: "Safari", domain: "reddit.com")
        let code = F.work(project: "Client A")
        let timeline = F.build([
            F.segment("09:00", "10:00", F.vsCode, code),
            F.segment("10:00", "10:02:30", F.youTube, F.entertainment),
            F.segment("10:02:30", "10:04:30", reddit, F.entertainment),
            F.segment("10:04:30", "11:00", F.vsCode, code),
        ])
        let block = try #require(timeline.blocks.first { $0.state == .distraction })
        #expect(block.duration == 270)
        #expect(block.sources.map(\.domain) == ["youtube.com", "reddit.com"])

        let sources = InsightsBuilder(calendar: F.calendar, period: .day).build(current: [timeline]).distractionSources
        #expect(sources.map(\.label) == ["youtube.com", "reddit.com"])
        #expect(sources.map(\.time) == [150, 120])
        #expect(sources.map(\.count) == [1, 1])
        #expect(sources.reduce(0) { $0 + $1.time } == timeline.summary.distractionTime)
    }

    // MARK: - Projects

    @Test("Projects with activities, per-day series, meetings and organizations")
    func projects() throws {
        let insights = builder.build(current: Self.currentWeek)
        #expect(insights.projectTotals.map(\.displayName) == ["Client A", "Client B"])
        #expect(insights.organizations == ["Agency", "Products"])

        let kundeA = try #require(insights.projectTotals.first)
        #expect(kundeA.total == 1060 * 60)
        #expect(kundeA.organization == "Agency")
        #expect(kundeA.time(for: .implementation) == 1060 * 60)
        #expect(kundeA.days.count == 7)
        #expect(kundeA.days.map { $0.total / 60 } == [206, 226, 194, 222, 212, 0, 0])
        #expect(kundeA.firstDay == S.day(0))
        #expect(kundeA.lastDay == S.day(4))
        #expect(kundeA.meetingCount == 0)
        #expect(kundeA.activeDayCount == 5)

        let kundeB = try #require(insights.projectTotals.last)
        #expect(kundeB.total == 180 * 60)
        #expect(kundeB.organization == "Products")
        #expect(kundeB.meetingCount == 2)
        #expect(kundeB.activities.map(\.activity) == [.meeting, .meetingPrep])
        #expect(kundeB.activities.map(\.name) == ["Meeting", "Meeting Prep"])
        #expect(kundeB.days.map { $0.total / 60 } == [90, 0, 90, 0, 0, 0, 0])
        #expect(kundeB.days[0].byActivity[.meetingPrep] == TimeInterval.minutes(30))
        #expect(kundeB.firstDay == S.day(0))
        #expect(kundeB.lastDay == S.day(2))

        #expect(insights.projects(organization: "Products").map(\.displayName) == ["Client B"])
        #expect(insights.projects(organization: nil).count == 2)
        #expect(insights.projects(organization: "Unknown").isEmpty)
    }

    @Test("Work without a project is listed as (no project)")
    func noProject() {
        let insights = builder.build(current: [S.timeline(0, [S.work("08:00", "09:00", project: nil, organization: nil)])])
        #expect(insights.projectTotals.map(\.displayName) == ["(no project)"])
        #expect(insights.projectTotals.first?.projectName == nil)
        #expect(insights.organizations.isEmpty)
    }

    // MARK: - Comparison

    @Test("Comparison with the previous week uses averages per work day")
    func comparison() throws {
        let insights = builder.build(current: Self.currentWeek, previous: Self.previousWeek)
        let comparison = try #require(insights.comparison)
        #expect(comparison.isReliable)
        #expect(comparison.previousWorkDayCount == 5)
        #expect(comparison.previousAverageWorkPerWorkDay == 214 * 60)
        #expect(comparison.previousAverageWorkStart == 326)
        #expect(abs(try #require(comparison.workTimeChange) - (248.0 / 214.0 - 1)) < 1e-9)
        #expect(comparison.distractionTimeChange == nil)          // no distraction before
        #expect(comparison.averageStartDeltaMinutes == -14)       // 14 min earlier
        #expect(comparison.averageEndDeltaMinutes == 0)            // typical end 9:00 in both weeks
        #expect(comparison.focusSessionsDelta == 1)
    }

    @Test("A running week compares fairly with a complete one")
    func runningWeekComparison() throws {
        let current = [S.simpleDay(0, "06:00", "12:00"), S.timeline(1, [S.work("06:00", "07:00")], until: "07:00")]
        let previous = (-7 ... -3).map { S.simpleDay($0, "06:00", "12:00") }
        let comparison = try #require(builder.build(current: current, previous: previous).comparison)
        #expect(comparison.workTimeChange == 0)
        #expect(!comparison.isReliable)
    }

    @Test("No comparison without work days on either side")
    func noComparison() {
        #expect(builder.build(current: Self.currentWeek, previous: []).comparison == nil)
        #expect(builder.build(current: Self.currentWeek, previous: [S.freeDay(-2)]).comparison == nil)
        #expect(builder.build(current: [S.freeDay(0)], previous: Self.previousWeek).comparison == nil)
    }

    // MARK: - Sentences

    @Test("A full week gives five data-backed sentences")
    func weekInsights() {
        let insights = builder.build(current: Self.currentWeek, previous: Self.previousWeek).insights
        #expect(insights.map(\.text) == [
            "Your strongest time: 6:00–9:00",
            "Avg. work start 5:12 – 14 min earlier than the previous week",
            "Longest focus session: 2:15 h on Tuesday",
            "Top distraction: youtube.com (20 min, 5×)",
            "Meetings: 2:00 h, plus 1:00 h of prep",
        ])
        #expect(insights.map(\.tone) == [.positive, .neutral, .positive, .distraction, .neutral])
        #expect(insights.map(\.systemImage) == ["sun.max", "sunrise", "target", "exclamationmark.bubble", "person.2"])
        #expect(Set(insights.map(\.id)).count == insights.count)
    }

    @Test("Further sentences when more are allowed")
    func moreInsights() {
        let builder = InsightsBuilder(calendar: F.calendar, period: .week, maximumInsights: 10)
        let texts = builder.build(current: Self.currentWeek, previous: Self.previousWeek).insights.map(\.text)
        #expect(texts.count == 8)
        #expect(texts[5] == "Avg. 4:08 h of work per workday – 16% more than the previous week")
        #expect(texts[6] == "Strongest day: Monday (4:56 h)")
        #expect(texts[7] == "Avg. 2 focus sessions of 25 min or more per workday")
    }

    /// Mon–Fri from `offset`: work 5:00–9:00 with a YouTube break of `minutes` at 7:00.
    static func distractionWeek(_ offset: Int, minutes: Int) -> [DayTimeline] {
        let end = "07:\(minutes < 10 ? "0" : "")\(minutes)"
        return (offset..<(offset + 5)).map { day in
            S.timeline(day, [S.work("05:00", "07:00"), S.distraction("07:00", end), S.work(end, "09:00")])
        }
    }

    @Test("Distraction trend: less is positive, more is shown as distraction")
    func distractionTrend() {
        let builder = InsightsBuilder(calendar: F.calendar, period: .week, maximumInsights: 10)
        let better = builder.build(current: Self.distractionWeek(0, minutes: 4), previous: Self.distractionWeek(-7, minutes: 10))
        #expect(better.comparison.flatMap(\.distractionTimeChange).map { ($0 * 100).rounded() } == -60)
        let insight = better.insights.first { $0.id == "distractionTrend" }
        #expect(insight?.text == "60% less distraction than the previous week")
        #expect(insight?.tone == .positive)
        #expect(insight?.systemImage == "arrow.down.right")

        let worse = builder.build(current: Self.distractionWeek(0, minutes: 10), previous: Self.distractionWeek(-7, minutes: 6))
        let warning = worse.insights.first { $0.id == "distractionTrend" }
        #expect(warning?.text == "67% more distraction than the previous week")
        #expect(warning?.tone == .distraction)
        #expect(warning?.systemImage == "arrow.up.right")

        // Small changes and a tiny base are not worth a sentence.
        let similar = builder.build(current: Self.distractionWeek(0, minutes: 9), previous: Self.distractionWeek(-7, minutes: 10))
        #expect(!similar.insights.contains { $0.id == "distractionTrend" })
        let tinyBase = builder.build(current: Self.distractionWeek(0, minutes: 9), previous: Self.distractionWeek(-7, minutes: 3))
        #expect(!tinyBase.insights.contains { $0.id == "distractionTrend" })
    }

    @Test("Little data: no patterns, no comparisons – only facts")
    func littleData() {
        let twoDays = Array(Self.currentWeek.prefix(2))
        let insights = builder.build(current: twoDays, previous: Self.previousWeek)
        #expect(insights.comparison?.isReliable == false)
        #expect(insights.insights.map(\.text) == [
            "Longest focus session: 2:15 h on Tuesday",
            "Top distraction: youtube.com (8 min, 2×)",
            "Meetings: 1:00 h, plus 30 min of prep",
        ])
        #expect(!insights.insights.contains { ["bestHours", "workStart", "workTrend", "strongestDay", "focusSessions"].contains($0.id) })
    }

    @Test("Comparison sentences need three work days in the previous period too")
    func unreliablePrevious() {
        let previous = (-7 ... -6).map { S.simpleDay($0, "05:26", "09:00") }
        let insights = InsightsBuilder(calendar: F.calendar, period: .week, maximumInsights: 10)
            .build(current: Self.currentWeek, previous: previous)
        #expect(insights.comparison != nil)
        #expect(insights.comparison?.isReliable == false)
        #expect(insights.insights.first { $0.id == "workStart" }?.text == "Avg. work start 5:12")
        #expect(!insights.insights.contains { $0.id == "workTrend" || $0.id == "distractionTrend" })
    }

    @Test("Tiny amounts do not make sentences")
    func thresholds() {
        let days = (0...3).map { offset in
            S.timeline(offset, [
                S.work("09:00", "09:20"),
                S.distraction("09:20", "09:21"),
                S.work("09:21", "09:40"),
                S.meeting("10:00", "10:05"),
            ])
        }
        let insights = InsightsBuilder(calendar: F.calendar, period: .week, maximumInsights: 10).build(current: days)
        let ids = insights.insights.map(\.id)
        #expect(!ids.contains("longestFocus"))     // 20 min < 25 min
        #expect(!ids.contains("topDistraction"))   // 4 min in total
        #expect(!ids.contains("meetings"))         // 20 min in total
        #expect(!ids.contains("focusSessions"))    // no session at all
        #expect(insights.insights.first?.text == "Your strongest time: 9:00–11:00")
        #expect(ids.contains("workStart"))
    }

    @Test("A weak hourly profile is not called a strong time")
    func weakBestHours() {
        let days = (0...3).map { S.timeline($0, [S.work("09:00", "09:30"), S.work("14:00", "14:10")]) }
        let insights = builder.build(current: days)
        #expect(insights.bestHours != nil)
        #expect(!insights.insights.contains { $0.id == "bestHours" })
    }

    @Test("No work, no sentences")
    func empty() {
        #expect(builder.build(current: []) == PeriodInsights())
        let free = builder.build(current: [S.freeDay(0), S.freeDay(1)])
        #expect(free.isEmpty)
        #expect(free.insights.isEmpty)
        #expect(free.averageWorkStart == nil)
        #expect(free.bestHours == nil)
        #expect(free.hourlyWork == Array(repeating: 0, count: 24))
    }

    @Test("Wording follows the period kind")
    func wording() {
        let month = InsightsBuilder(calendar: F.calendar, period: .month)
            .build(current: Self.currentWeek, previous: Self.previousWeek).insights.map(\.text)
        #expect(month.contains("Longest focus session: 2:15 h on Tuesday, 20 Oct"))
        #expect(month.contains("Avg. work start 5:12 – 14 min earlier than the previous month"))

        let custom = InsightsBuilder(calendar: F.calendar, period: .custom)
            .build(current: Self.currentWeek, previous: Self.previousWeek).insights.map(\.text)
        #expect(custom.contains("Avg. work start 5:12 – 14 min earlier than the period before"))

        let same = builder.build(current: Self.currentWeek, previous: Self.currentWeek.map { shifted($0, by: -7) })
        #expect(same.insights.first { $0.id == "workStart" }?.text == "Avg. work start 5:12 – same as the previous week")
    }

    @Test("Several weeks: the strongest weekday by average")
    func strongestWeekday() {
        // Two weeks: Tuesdays 8 h, other days 6 h.
        let days = (-7...4).compactMap { offset -> DayTimeline? in
            let weekday = (offset + 7) % 7
            guard weekday < 5 else { return nil }
            return S.simpleDay(offset, "06:00", weekday == 1 ? "14:00" : "12:00")
        }
        let insights = InsightsBuilder(calendar: F.calendar, period: .month, maximumInsights: 10).build(current: days)
        #expect(insights.insights.first { $0.id == "strongestDay" }?.text == "Strongest weekday: Tuesday (avg. 8:00 h)")
    }

    @Test("A single repeated weekday is not named the strongest weekday")
    func strongestWeekdayNeedsThreeRepeatedWeekdays() {
        // Mon 2 h, Tue 8 h, Wed 8 h, next Mon 2 h: only Monday has two samples.
        let days = [
            S.simpleDay(0, "06:00", "08:00"), S.simpleDay(1, "06:00", "14:00"),
            S.simpleDay(2, "06:00", "14:00"), S.simpleDay(7, "06:00", "08:00"),
        ]
        let insights = InsightsBuilder(calendar: F.calendar, period: .month, maximumInsights: 10).build(current: days)
        let text = insights.insights.first { $0.id == "strongestDay" }?.text
        #expect(text == "Strongest day: Tuesday, 20 Oct (8:00 h)")
    }

    @Test("Today: the example day from docs/05")
    func exampleDay() {
        let timeline = F.build(ExampleDayTests.segments, ExampleDayTests.presence)
        let insights = InsightsBuilder(calendar: F.calendar, period: .day).build(current: [timeline])
        #expect(insights.days.count == 1)
        #expect(insights.days[0].workStartMinute == 292) // 04:52
        #expect(insights.days[0].workEndMinute == 1140)  // 19:00
        #expect(insights.totals.totalWork == timeline.summary.totalWork)
        #expect(insights.totals.distractionCount == 1)
        #expect(insights.totals.pauseCount == 2)
        #expect(insights.distractionSources.map(\.label) == ["youtube.com"])
        #expect(insights.insights.map(\.text) == [
            "Longest focus session: 4:56 h (14:04–19:00)",
            "Meetings: 45 min, plus 53 min of prep and follow-up",
        ])
        #expect(insights.projectTotals.map(\.displayName) == ["Client B", "Client A", "(no project)"])
        #expect(insights.projectTotals[1].meetingCount == 1)
        #expect(insights.organizations == ["Agency"])
    }

    // MARK: - Helpers

    /// The same blocks `days` tracking days later.
    func shifted(_ timeline: DayTimeline, by days: Int) -> DayTimeline {
        func move(_ date: Date) -> Date { F.calendar.date(byAdding: .day, value: days, to: date)! }
        var result = timeline
        result.day = DateInterval(start: move(timeline.day.start), end: move(timeline.day.end))
        result.evaluatedUntil = move(timeline.evaluatedUntil)
        result.blocks = timeline.blocks.map { block in
            var block = block
            block.start = move(block.start)
            block.end = move(block.end)
            return block
        }
        result.summary.workStart = timeline.summary.workStart.map(move)
        result.summary.workEnd = timeline.summary.workEnd.map(move)
        return result
    }
}
