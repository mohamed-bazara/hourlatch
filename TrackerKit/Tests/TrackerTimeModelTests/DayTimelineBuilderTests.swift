import Foundation
import Testing
import TrackerCore
@testable import TrackerTimeModel

/// Focused tests of single rules (docs/09, section 2). Each scenario is embedded in an ordinary work morning.
@Suite("DayTimelineBuilder rules")
struct DayTimelineBuilderTests {
    typealias F = Fixture
    let code = F.work(project: "Client A")

    /// VS Code work before and after the segments under test, so a work phase exists.
    func workMorning(_ middle: [ActivitySegment], from: String = "10:00", to: String = "10:30") -> [ActivitySegment] {
        [F.segment("09:00", from, F.vsCode, code)] + middle + [F.segment(to, "11:00", F.vsCode, code)]
    }

    func states(_ timeline: DayTimeline) -> [TimeState] { timeline.blocks.map(\.state) }

    @Test("A day without data is offline")
    func emptyDay() {
        let timeline = F.build([])
        #expect(timeline.blocks.count == 1)
        #expect(timeline.blocks.first?.state == .offline)
        #expect(timeline.blocks.first?.start == F.day.start)
        #expect(timeline.blocks.first?.end == F.day.end)
        #expect(timeline.summary.workStart == nil)
        #expect(timeline.summary.computerFirstActive == nil)
        #expect(timeline.isComplete)
    }

    @Test("Nothing is evaluated before the day started")
    func future() {
        let timeline = F.build([], now: F.day.start.addingTimeInterval(-60))
        #expect(timeline.blocks.isEmpty)
        #expect(timeline.summary == .empty)
    }

    @Test("Blocks cover the evaluated range without gaps")
    func contiguous() {
        let timeline = F.build(workMorning([F.segment("10:00", "10:30", F.youTube, F.entertainment)]))
        #expect(timeline.blocks.first?.start == F.day.start)
        #expect(timeline.blocks.last?.end == F.day.end)
        for (previous, next) in zip(timeline.blocks, timeline.blocks.dropFirst()) {
            #expect(previous.end == next.start)
            #expect(previous.state != next.state)
        }
    }

    @Test("Distraction up to 60 s is absorbed into the surrounding work and its project")
    func shortDistractionAbsorbed() {
        let timeline = F.build(workMorning([F.segment("10:00", "10:01", F.spotify, F.entertainment)], to: "10:01"))
        #expect(states(timeline) == [.offline, .work, .offline])
        #expect(timeline.summary.distractionCount == 0)
        #expect(timeline.summary.projectTotals.first?.projectName == "Client A")
        #expect(timeline.summary.projectTotals.first?.total == .minutes(120))
        #expect(timeline.summary.contextSwitches == 2)
        // The app statistics still show Spotify's foreground minute.
        #expect(timeline.summary.categoryTotals["entertainment"] == 60)
    }

    @Test("Distraction over 60 s is a distraction, over 5 min a pause")
    func distractionThresholds() {
        let timeline = F.build([
            F.segment("09:00", "10:00", F.vsCode, code),
            F.segment("10:00", "10:01:01", F.youTube, F.entertainment),
            F.segment("10:01:01", "10:30", F.vsCode, code),
            F.segment("10:30", "10:35", F.spotify, F.entertainment),
            F.segment("10:35", "11:00", F.vsCode, code),
            F.segment("11:00", "11:05:01", F.spotify, F.entertainment),
            F.segment("11:05:01", "12:00", F.vsCode, code),
        ])
        #expect(states(timeline) == [.offline, .work, .distraction, .work, .distraction, .work, .pause, .work, .offline])
        #expect(timeline.summary.distractionCount == 2)
        #expect(timeline.summary.distractionTime == 61 + 300)
        #expect(timeline.summary.pauseCount == 1)
    }

    @Test("A distraction run spans several apps (YouTube then Spotify)")
    func distractionAcrossApps() {
        let timeline = F.build(workMorning([
            F.segment("10:00", "10:03", F.youTube, F.entertainment),
            F.segment("10:03", "10:06", F.spotify, F.entertainment),
        ], to: "10:06"))
        #expect(states(timeline) == [.offline, .work, .pause, .work, .offline])
        #expect(timeline.block(at: F.t("10:01"))?.domain == "youtube.com")
    }

    @Test("Idle over 3 min is away for the whole idle time, 2 min is still work")
    func idleThresholds() {
        let segments = [F.segment("09:00", "12:00", F.vsCode, code)]
        let timeline = F.build(segments, [
            F.presence(.idle, "09:30", "09:32"),
            F.presence(.idle, "10:00", "10:03:01"),
        ])
        #expect(states(timeline) == [.offline, .work, .away, .work, .offline])
        #expect(timeline.block(at: F.t("10:00"))?.start == F.t("10:00"))
        #expect(timeline.block(at: F.t("10:00"))?.duration == 181)
        #expect(timeline.block(at: F.t("10:00"))?.appName == "Code")
    }

    @Test("Away for 20 min or more between work phases is a pause")
    func longAwayIsPause() {
        let segments = [F.segment("09:00", "12:00", F.vsCode, code)]
        let timeline = F.build(segments, [F.presence(.idle, "10:00", "10:20"), F.presence(.idle, "11:00", "11:19")])
        #expect(states(timeline) == [.offline, .work, .pause, .work, .away, .work, .offline])
    }

    @Test("Background work keeps idle time as work up to 7 min")
    func backgroundWork() {
        let segments = [F.segment("09:00", "12:00", F.terminal, code)]
        let timeline = F.build(segments, [
            F.presence(.idle, "10:00", "10:06"),
            F.presence(.backgroundWork, "09:58", "10:06", label: "Claude Code"),
            F.presence(.idle, "11:00", "11:08"),
            F.presence(.backgroundWork, "11:00", "11:03", label: "Claude Code"),
        ])
        #expect(timeline.block(at: F.t("10:03"))?.state == .work)
        // 8 min without input while the agent ran: the first 7 min are work, only the rest is away.
        #expect(timeline.block(at: F.t("11:04"))?.state == .work)
        #expect(timeline.block(at: F.t("11:07:30"))?.state == .away)
        #expect(timeline.block(at: F.t("11:07:30"))?.start == F.t("11:07"))
        #expect(timeline.summary.awayTime == .minutes(1))
    }

    @Test("Long idle time with background work: work up to 7 min, then away (not the whole idle time)")
    func backgroundWorkLongIdle() {
        let segments = [F.segment("09:00", "12:00", F.terminal, code)]
        let timeline = F.build(segments, [
            F.presence(.idle, "10:00", "10:10"),
            F.presence(.backgroundWork, "09:50", "10:20", label: "Claude Code"),
            F.presence(.idle, "11:00", "11:10"),
        ])
        #expect(timeline.block(at: F.t("10:06"))?.state == .work)
        #expect(timeline.block(at: F.t("10:08"))?.state == .away)
        #expect(timeline.block(at: F.t("10:08"))?.start == F.t("10:07"))
        #expect(timeline.block(at: F.t("10:08"))?.end == F.t("10:10"))
        // Without background work the whole idle time from the last input is away.
        #expect(timeline.block(at: F.t("11:01"))?.state == .away)
        #expect(timeline.block(at: F.t("11:01"))?.start == F.t("11:00"))
        #expect(timeline.summary.awayTime == .minutes(3 + 10))
    }

    @Test("Locked screen: under 5 min away, from 5 min a pause; the idle lead-in belongs to the pause")
    func lockedScreen() {
        let timeline = F.build([
            F.segment("09:00", "10:00", F.vsCode, code),
            F.segment("10:04", "11:00", F.vsCode, code),
            F.segment("11:10", "12:00", F.vsCode, code),
        ], [
            F.presence(.locked, "10:00", "10:04"),
            F.presence(.idle, "10:57", "11:10"),
            F.presence(.locked, "11:00", "11:10"),
        ])
        #expect(states(timeline) == [.offline, .work, .away, .work, .pause, .work, .offline])
        #expect(timeline.block(at: F.t("11:05"))?.start == F.t("10:57"))
    }

    @Test("Offline gaps inside the work phase: short ones are away, long ones a pause")
    func offlineInsideWork() {
        let timeline = F.build([
            F.segment("09:00", "10:00", F.vsCode, code),
            F.segment("10:02", "11:00", F.vsCode, code),
            F.segment("12:00", "13:00", F.vsCode, code),
        ])
        #expect(states(timeline) == [.offline, .work, .away, .work, .pause, .work, .offline])
    }

    @Test("Sleep inside the work phase is a pause, outside it offline")
    func sleep() {
        let timeline = F.build([
            F.segment("09:00", "10:00", F.vsCode, code),
            F.segment("11:00", "12:00", F.vsCode, code),
            F.segment("12:00", "13:00", F.youTube, F.entertainment),
        ], [
            F.presence(.asleep, "10:00", "11:00"),
            F.presence(.locked, "10:00", "11:00"),
            F.presence(.asleep, "13:00", "14:00"),
            F.presence(.locked, "14:00", "14:30"),
        ])
        #expect(states(timeline) == [.offline, .work, .pause, .work, .offDuty, .offline, .offDuty, .offline])
    }

    @Test("Meeting with mic and Zoom while idle is a meeting, not away; a quiet minute afterwards is work")
    func meetingWhileIdle() {
        let zoom = F.work(BuiltInCategory.meetings, project: "Client A", activity: .meeting)
        let timeline = F.build([
            F.segment("09:00", "10:00", F.vsCode, code),
            F.segment("10:00", "11:00", F.zoom, zoom),
            F.segment("11:00", "12:00", F.vsCode, code),
        ], [
            F.presence(.meeting, "10:00", "11:00"),
            F.presence(.idle, "09:58", "11:01"),
        ])
        #expect(states(timeline) == [.offline, .work, .meeting, .work, .offline])
        let meeting = timeline.block(at: F.t("10:30"))
        #expect(meeting?.start == F.t("10:00"))
        #expect(meeting?.end == F.t("11:00"))
        #expect(meeting?.activityType == .meeting)
        #expect(timeline.summary.awayCount == 0)
        #expect(timeline.summary.meetingCount == 1)
    }

    @Test("Meeting time counts as presence even while the screen is locked")
    func meetingBeatsLock() {
        let timeline = F.build([F.segment("09:00", "10:00", F.vsCode, code), F.segment("10:30", "11:00", F.vsCode, code)], [
            F.presence(.meeting, "10:00", "10:30"),
            F.presence(.locked, "10:00", "10:30"),
        ])
        #expect(states(timeline) == [.offline, .work, .meeting, .work, .offline])
    }

    @Test("Private use over 60 s is personal, shorter is absorbed")
    func personal() {
        let timeline = F.build(workMorning([
            F.segment("10:00", "10:00:50", F.whatsApp, F.privateUse),
            F.segment("10:00:50", "10:10", F.vsCode, code),
            F.segment("10:10", "10:20", F.gmail, F.privateUse),
        ], to: "10:20"))
        #expect(states(timeline) == [.offline, .work, .personal, .work, .offline])
        #expect(timeline.block(at: F.t("10:15"))?.start == F.t("10:10"))
        #expect(timeline.summary.duration(of: .personal) == .minutes(10))
    }

    @Test("Unknown scope: productive/neutral counts as work, distracting categories as distraction")
    func unknownScope() {
        let finder = Classification(categoryID: BuiltInCategory.system.id, scope: .unknown, confidence: 0.5, source: .builtInRule)
        let social = Classification(categoryID: BuiltInCategory.social.id, scope: .work, confidence: 0.5, source: .builtInRule)
        let timeline = F.build([
            F.segment("09:00", "09:10", F.finder, finder),
            F.segment("09:10", "09:13", F.youTube, social),
            F.segment("09:13", "09:30", F.finder, finder),
        ])
        #expect(states(timeline) == [.offline, .work, .distraction, .work, .offline])
    }

    @Test("Work start needs 5 min of work; a short glance earlier is free time")
    func workStart() {
        let timeline = F.build([
            F.segment("04:00", "04:03", F.vsCode, code),
            F.segment("04:03", "04:30", F.youTube, F.entertainment),
            F.segment("04:30", "04:34:59", F.vsCode, code),
            F.segment("04:34:59", "05:00", F.gmail, F.privateUse),
            F.segment("05:00", "05:05", F.vsCode, code),
            F.segment("05:05", "05:10", F.zoom, F.work(BuiltInCategory.meetings)),
        ], [F.presence(.meeting, "05:05", "05:10")])
        #expect(timeline.summary.computerFirstActive == F.t("04:00"))
        #expect(timeline.summary.workStart == F.t("05:00"))
        #expect(timeline.summary.workEnd == F.t("05:10"))
        #expect(states(timeline) == [.offline, .offDuty, .work, .meeting, .offline])
    }

    @Test("Work end is the end of the last work streak of at least 60 s; afterwards free time, not distraction")
    func workEnd() {
        let timeline = F.build([
            F.segment("09:00", "19:00", F.vsCode, code),
            F.segment("19:00", "20:00", F.youTube, F.entertainment),
            F.segment("20:00", "20:00:30", F.vsCode, code),
            F.segment("20:00:30", "21:30", F.youTube, F.entertainment),
        ])
        #expect(timeline.summary.workEnd == F.t("19:00"))
        #expect(states(timeline) == [.offline, .work, .offDuty, .offline])
        #expect(timeline.summary.distractionCount == 0)
        #expect(timeline.summary.pauseCount == 0)
    }

    @Test("Without qualifying work the day is free time and offline")
    func noWork() {
        let timeline = F.build([
            F.segment("10:00", "12:00", F.youTube, F.entertainment),
            F.segment("12:00", "12:04", F.vsCode, code),
            F.segment("13:00", "14:00", F.gmail, F.privateUse),
        ], [F.presence(.idle, "13:10", "13:40"), F.presence(.locked, "13:40", "14:00")])
        #expect(timeline.summary.workStart == nil)
        #expect(timeline.summary.workEnd == nil)
        #expect(timeline.summary.totalWork == 0)
        #expect(states(timeline) == [.offline, .offDuty, .offline, .offDuty, .offline])
    }

    @Test("Manual state overrides are used as-is, without thresholds")
    func stateOverride() {
        var tutorial = F.entertainment
        tutorial.stateOverride = .work
        tutorial.projectName = "Client B"
        var shortPause = F.work(project: "Client A")
        shortPause.stateOverride = .pause
        var longDistraction = F.entertainment
        longDistraction.stateOverride = .distraction

        let timeline = F.build([
            F.segment("09:00", "10:00", F.vsCode, code),
            F.segment("10:00", "10:30", F.youTube, tutorial),
            F.segment("10:30", "10:30:30", F.vsCode, shortPause),
            F.segment("10:30:30", "11:00", F.vsCode, code),
            F.segment("11:00", "11:20", F.youTube, longDistraction),
            F.segment("11:20", "12:00", F.vsCode, code),
        ])
        #expect(states(timeline) == [.offline, .work, .pause, .work, .distraction, .work, .offline])
        #expect(timeline.block(at: F.t("09:30"))?.end == F.t("10:30"))
        #expect(timeline.summary.projectTotals.first { $0.projectName == "Client B" }?.total == .minutes(30))
    }

    @Test("Override pause inside the work phase stays, but free time wins outside it")
    func overrideOutsideWorkPhase() {
        var pause = F.entertainment
        pause.stateOverride = .pause
        let timeline = F.build([
            F.segment("09:00", "10:00", F.vsCode, code),
            F.segment("20:00", "21:00", F.youTube, pause),
        ])
        #expect(timeline.block(at: F.t("20:30"))?.state == .offDuty)
    }

    @Test("Preparation and follow-up: same-project work within 30 min of a meeting")
    func meetingPrepAndFollowUp() throws {
        let meeting = F.work(BuiltInCategory.meetings, project: nil, activity: .meeting)
        let projectMeeting = F.work(BuiltInCategory.meetings, project: "Client A", activity: .meeting)
        let other = F.work(project: "Client B")
        let timeline = F.build([
            F.segment("09:00", "09:40", F.vsCode, code),
            F.segment("09:40", "09:50", F.vsCode, other),
            F.segment("09:50", "10:00", F.notion, F.work(BuiltInCategory.planning, project: "Client A", activity: .planning)),
            F.segment("10:00", "10:05", F.zoom, meeting),
            F.segment("10:05", "11:00", F.zoom, projectMeeting),
            F.segment("11:00", "12:00", F.vsCode, code),
        ], [F.presence(.meeting, "10:00", "11:00")])

        let projectA = try #require(timeline.summary.projectTotals.first { $0.projectName == "Client A" })
        #expect(projectA.time(for: .meetingPrep) == .minutes(20)) // 09:30–09:40 VS Code + 09:50–10:00 Notion
        #expect(projectA.time(for: .meeting) == .minutes(60)) // the whole meeting belongs to its project
        #expect(projectA.time(for: .meetingFollowUp) == .minutes(30))
        #expect(projectA.time(for: .implementation) == .minutes(30 + 30))
        #expect(projectA.time(for: .planning) == 0)
        let projectB = try #require(timeline.summary.projectTotals.first { $0.projectName == "Client B" })
        #expect(projectB.time(for: .implementation) == .minutes(10))
        #expect(timeline.block(at: F.t("10:30"))?.projectName == "Client A")
    }

    @Test("Between two meetings of a project the nearer meeting decides")
    func nearestMeetingWins() throws {
        let zoom = F.work(BuiltInCategory.meetings, project: "Client A", activity: .meeting)
        let timeline = F.build([
            F.segment("09:00", "10:00", F.zoom, zoom),
            F.segment("10:00", "10:40", F.vsCode, code),
            F.segment("10:40", "11:00", F.zoom, zoom),
        ], [F.presence(.meeting, "09:00", "10:00"), F.presence(.meeting, "10:40", "11:00")])
        let projectA = try #require(timeline.summary.projectTotals.first)
        #expect(projectA.time(for: .meetingFollowUp) == .minutes(20))
        #expect(projectA.time(for: .meetingPrep) == .minutes(20))
        #expect(timeline.summary.meetingCount == 2)
    }

    @Test("Overlapping segments: the later one wins")
    func overlappingSegments() {
        let timeline = F.build([
            F.segment("09:00", "10:00", F.vsCode, code),
            F.segment("09:30", "09:45", F.notion, F.work(BuiltInCategory.planning, project: "Client A")),
        ])
        #expect(timeline.summary.appTotals.first { $0.bundleID == "notion.id" }?.total == .minutes(15))
        #expect(timeline.summary.appTotals.first { $0.bundleID == "com.microsoft.VSCode" }?.total == .minutes(45))
        #expect(timeline.summary.totalWork == .minutes(60))
    }

    @Test("Evaluation stops at now; the day is not complete yet")
    func clipsAtNow() {
        let timeline = F.build([F.segment("09:00", "10:05", F.vsCode, code)], now: F.t("10:00"))
        #expect(timeline.evaluatedUntil == F.t("10:00"))
        #expect(!timeline.isComplete)
        #expect(timeline.blocks.last?.end == F.t("10:00"))
        #expect(timeline.summary.totalWork == .minutes(60))
    }

    @Test("Segments and idle intervals crossing the day boundary are clipped; idle is judged by its full length")
    func dayBoundaryClipping() {
        let timeline = F.build([
            ActivitySegment(
                start: F.date(2026, 10, 19, 2), end: F.date(2026, 10, 19, 3, 10),
                bundleID: F.vsCode.bundleID, appName: F.vsCode.name, domain: nil, classification: code
            ),
            F.segment("03:10", "04:00", F.vsCode, code),
        ], [
            PresenceInterval(kind: .idle, start: F.date(2026, 10, 19, 2, 58), end: F.t("03:02")),
        ])
        #expect(timeline.blocks.first?.start == F.day.start)
        // Idle 02:58–03:02 lasts 4 min in total, so its part inside the day is away.
        #expect(timeline.blocks.first?.state == .offDuty)
        #expect(timeline.summary.workStart == F.t("03:02"))
        #expect(timeline.summary.computerFirstActive == F.day.start)
    }

    @Test("Settings change the result retroactively")
    func settingsApply() {
        var settings = TrackerSettings()
        settings.distractionThreshold = 300
        let timeline = F.build(workMorning([F.segment("10:00", "10:04", F.youTube, F.entertainment)], to: "10:04"), settings: settings)
        #expect(timeline.summary.distractionCount == 0)
    }
}
