import Foundation
import Testing
import TrackerCore
@testable import TrackerTimeModel

/// The example day from docs/05-time-model.md, evaluated with the final thresholds from docs/09 (section 2).
@Suite("Example day (docs/05)")
struct ExampleDayTests {
    typealias F = Fixture

    static let projectA = F.work(project: "Client A")
    static let projectB = F.work(project: "Client B")

    static var segments: [ActivitySegment] {
        var tutorial = F.entertainment
        tutorial.stateOverride = .work // reviewed in the evening: "that was work"
        tutorial.projectName = "Client B"
        tutorial.organization = "Agency"

        return [
            // 04:00 Mac opened: private mail, a short look at the editor, YouTube, idle Finder.
            F.segment("04:00", "04:20", F.gmail, F.privateUse),
            F.segment("04:20", "04:23", F.vsCode, projectA),
            F.segment("04:23", "04:40", F.youTube, F.entertainment),
            F.segment("04:40", "04:52", F.finder, F.work(BuiltInCategory.system, project: nil)),
            // 04:52 real work on Client A, with a 40-s Spotify skip.
            F.segment("04:52", "05:10", F.vsCode, projectA, id: 1),
            F.segment("05:10", "05:10:40", F.spotify, F.entertainment, id: 2),
            F.segment("05:10:40", "06:00", F.vsCode, projectA, id: 3),
            // 06:12–06:27 VS Code in front without input.
            F.segment("06:00", "06:40", F.vsCode, projectA, id: 4),
            F.segment("06:40", "07:00", F.vsCode, projectA),
            F.segment("07:00", "07:03", F.youTube, F.entertainment),
            // 07:10–07:15 no input, Claude Code working.
            F.segment("07:03", "07:30", F.vsCode, projectA),
            // 07:30–07:38 no input for 8 min, Claude Code working: 7 min work, then away.
            F.segment("07:30", "07:38", F.terminal, projectA),
            F.segment("07:38", "08:00", F.vsCode, projectA),
            // 08:00–08:30 screen locked (no segment).
            F.segment("08:30", "09:30", F.vsCode, projectA),
            F.segment("09:30", "09:37", F.spotify, F.entertainment),
            F.segment("09:37", "10:00", F.notion, F.work(BuiltInCategory.planning, project: "Client A", activity: .planning)),
            F.segment("10:00", "10:45", F.zoom, F.work(BuiltInCategory.meetings, project: "Client A", activity: .meeting)),
            F.segment("10:45", "11:30", F.vsCode, projectA),
            F.segment("11:30", "12:00", F.mail, F.work(BuiltInCategory.communication, project: nil, activity: .communication)),
            F.segment("12:00", "12:20", F.whatsApp, F.privateUse),
            F.segment("12:20", "13:00", F.vsCode, projectB),
            F.segment("13:00", "13:10", F.youTube, tutorial),
            // 14:00–14:04 idle 4 min, 15:00–15:02 idle 2 min.
            F.segment("13:10", "19:00", F.vsCode, projectB),
            // 19:00 last VS Code activity, then YouTube until 21:30, then the Mac sleeps.
            F.segment("19:00", "21:30", F.youTube, F.entertainment),
        ]
    }

    static let presence: [PresenceInterval] = [
        F.presence(.idle, "04:40", "04:52"),
        F.presence(.idle, "06:12", "06:27"),
        F.presence(.idle, "07:10", "07:15"),
        F.presence(.backgroundWork, "07:08", "07:16", label: "Claude Code"),
        F.presence(.idle, "07:30", "07:38"),
        F.presence(.backgroundWork, "07:29", "07:39", label: "Claude Code"),
        F.presence(.idle, "07:58", "08:30"),
        F.presence(.locked, "08:00", "08:30"),
        F.presence(.meeting, "10:00", "10:45"),
        F.presence(.idle, "10:05", "10:46"),
        F.presence(.idle, "14:00", "14:04"),
        F.presence(.idle, "15:00", "15:02"),
        F.presence(.asleep, "21:30", "22:00"),
    ]

    let timeline = F.build(ExampleDayTests.segments, ExampleDayTests.presence)

    @Test("Timeline blocks match the honest day")
    func blocks() {
        let expected: [(String, String, TimeState)] = [
            ("03:00", "04:00", .offline),
            ("04:00", "04:52", .offDuty),
            ("04:52", "06:12", .work),
            ("06:12", "06:27", .away),
            ("06:27", "07:00", .work),
            ("07:00", "07:03", .distraction),
            ("07:03", "07:37", .work),
            ("07:37", "07:38", .away),
            ("07:38", "07:58", .work),
            ("07:58", "08:30", .pause),
            ("08:30", "09:30", .work),
            ("09:30", "09:37", .pause),
            ("09:37", "10:00", .work),
            ("10:00", "10:45", .meeting),
            ("10:45", "12:00", .work),
            ("12:00", "12:20", .personal),
            ("12:20", "14:00", .work),
            ("14:00", "14:04", .away),
            ("14:04", "19:00", .work),
            ("19:00", "21:30", .offDuty),
            ("21:30", "03:00", .offline),
        ]
        #expect(timeline.blocks.count == expected.count, "\(timeline.outline)")
        for (block, (start, end, state)) in zip(timeline.blocks, expected) {
            #expect(block.start == F.t(start), "\(timeline.outline)")
            #expect(block.end == (end == "03:00" ? F.day.end : F.t(end)), "\(timeline.outline)")
            #expect(block.state == state, "\(start)–\(end): \(block.state) instead of \(state)")
        }
    }

    @Test("Mac opened 04:00, work 04:52–19:00")
    func workDay() {
        let summary = timeline.summary
        #expect(summary.computerFirstActive == F.t("04:00"))
        #expect(summary.computerLastActive == F.t("21:30"))
        #expect(summary.workStart == F.t("04:52"))
        #expect(summary.workEnd == F.t("19:00"))
    }

    @Test("Counts and durations")
    func counts() {
        let summary = timeline.summary
        #expect(summary.distractionCount == 1)
        #expect(summary.distractionTime == .minutes(3))
        #expect(summary.pauseCount == 2)
        #expect(summary.pauseTime == .minutes(32 + 7))
        #expect(summary.awayCount == 3)
        #expect(summary.awayTime == .minutes(15 + 1 + 4))
        #expect(summary.meetingCount == 1)
        #expect(summary.duration(of: .meeting) == .minutes(45))
        #expect(summary.duration(of: .personal) == .minutes(20))
        #expect(summary.duration(of: .offDuty) == .minutes(52 + 150))
        #expect(summary.duration(of: .offline) == .minutes(60 + 330))
        #expect(summary.totalWork == .minutes(766))
        #expect(summary.duration(of: .work) == .minutes(721))
        #expect(summary.durations.values.reduce(0, +) == 24 * 3600)
        #expect(summary.longestFocus == .minutes(296))
        // VS Code→Spotify→VS Code, VS Code→Terminal (Claude Code), VS Code→Mail, VS Code→Safari→VS Code.
        #expect(summary.contextSwitches == 6)
    }

    @Test("Project totals with meeting preparation and follow-up")
    func projects() throws {
        let totals = timeline.summary.projectTotals
        #expect(totals.map(\.projectName) == ["Client B", "Client A", nil])
        #expect(totals.map(\.total) == [.minutes(396), .minutes(340), .minutes(30)])
        #expect(totals.first?.organization == "Agency")

        let projectA = try #require(totals.first { $0.projectName == "Client A" })
        #expect(projectA.time(for: .meetingPrep) == .minutes(23))
        #expect(projectA.time(for: .meeting) == .minutes(45))
        #expect(projectA.time(for: .meetingFollowUp) == .minutes(30))
        #expect(projectA.time(for: .implementation) == .minutes(242))
        #expect(projectA.time(for: .planning) == 0)

        let unassigned = try #require(totals.last)
        #expect(unassigned.time(for: .communication) == .minutes(30))
    }

    @Test("Block details come from the dominant segments")
    func blockDetails() throws {
        let morning = try #require(timeline.block(at: F.t("05:00")))
        #expect(morning.appName == "Code")
        #expect(morning.bundleID == "com.microsoft.VSCode")
        #expect(morning.projectName == "Client A")
        #expect(morning.organization == "Agency")
        #expect(morning.categoryID == "coding")
        #expect(morning.activityType == .implementation)
        #expect(morning.segmentIDs == [1, 2, 3, 4])

        let away = try #require(timeline.block(at: F.t("06:20")))
        #expect(away.appName == "Code")
        #expect(away.segmentIDs == [4])

        #expect(timeline.block(at: F.t("09:45"))?.activityType == .meetingPrep)

        let meeting = try #require(timeline.block(at: F.t("10:30")))
        #expect(meeting.bundleID == "us.zoom.xos")
        #expect(meeting.projectName == "Client A")
        #expect(meeting.activityType == .meeting)

        let evening = try #require(timeline.block(at: F.t("20:00")))
        #expect(evening.domain == "youtube.com")
        #expect(evening.categoryID == "entertainment")

        let night = try #require(timeline.blocks.last)
        #expect(night.bundleID == nil)
        #expect(night.segmentIDs.isEmpty)
    }

    @Test("Foreground statistics count active time of the whole day")
    func foregroundTotals() {
        let summary = timeline.summary
        #expect(summary.appTotals.first?.bundleID == "com.microsoft.VSCode")
        #expect(summary.domainTotals.map(\.domain) == ["youtube.com", "google.com"])
        #expect(summary.domainTotals.first?.total == .minutes(17 + 3 + 10 + 150))
        #expect(summary.categoryTotals["entertainment"] == .minutes(17 + 3 + 10 + 150 + 7) + 40)
        // Idle time without input is not foreground time.
        let code = summary.appTotals.first { $0.bundleID == "com.microsoft.VSCode" }
        #expect(code?.total == .minutes(3 + 80 + 33 + 27 + 20 + 60 + 45 + 40 + 50 + 296) - 40)
    }

    @Test("Evaluating the running day stops at now; the work end is provisional")
    func runningDay() {
        let partial = F.build(Self.segments, Self.presence, now: F.t("12:10"))
        #expect(!partial.isComplete)
        #expect(partial.summary.workEnd == F.t("12:00"))
        #expect(partial.blocks.last?.state == .offDuty)
        #expect(partial.blocks.last?.end == F.t("12:10"))
        #expect(partial.blocks.prefix(15).map(\.state) == timeline.blocks.prefix(15).map(\.state))
    }

    @Test("Recording through the accumulators yields the same kind of day")
    func endToEndThroughAccumulators() {
        // 09:00–09:30 VS Code, 09:30–09:33 YouTube, 09:33–10:00 VS Code, sampled every 5 s; idle 10 min at 09:40.
        var segments = SegmentAccumulator()
        var presence = PresenceAccumulator()
        var storedSegments: [UUID: ActivitySegment] = [:]
        var storedPresence: [UUID: PresenceInterval] = [:]
        let settings = TrackerSettings()
        let code = ContextKey(bundleID: F.vsCode.bundleID, domain: nil, projectHint: "client-a", browserProfile: nil, title: nil)
        let youTube = ContextKey(bundleID: F.youTube.bundleID, domain: "youtube.com", projectHint: nil, browserProfile: nil, title: nil)

        var time = F.t("09:00")
        var lastInput = time
        while time < F.t("10:00") {
            let watching = time >= F.t("09:30") && time < F.t("09:33")
            let quiet = time >= F.t("09:40") && time < F.t("09:50")
            if !quiet { lastInput = time }
            let key = watching ? youTube : code
            for event in segments.ingest(
                at: time, context: key, bundleID: key.bundleID, appName: watching ? "Safari" : "Code", domain: key.domain,
                classification: watching ? F.entertainment : Self.projectA, sampleInterval: 5
            ) {
                switch event {
                case let .started(segment, localID): storedSegments[localID] = segment
                case let .extended(localID, _, end), let .closed(localID, _, end): storedSegments[localID]?.end = end
                case let .reclassified(localID, _, classification): storedSegments[localID]?.classification = classification
                }
            }
            let system = SystemSnapshot(idleSeconds: time.timeIntervalSince(lastInput))
            for event in presence.ingest(at: time, system: system, settings: settings) {
                switch event {
                case let .opened(interval, localID): storedPresence[localID] = interval
                case let .updated(localID, _, end), let .closed(localID, _, end): storedPresence[localID]?.end = end
                }
            }
            time = time.addingTimeInterval(5)
        }
        for event in segments.close(at: time) {
            if case let .closed(localID, _, end) = event { storedSegments[localID]?.end = end }
        }

        let day = F.build(Array(storedSegments.values), Array(storedPresence.values))
        #expect(day.outline == [
            "03:00:00-09:00:00 offline",
            "09:00:00-09:30:00 work",
            "09:30:00-09:33:00 distraction",
            "09:33:00-09:39:55 work",
            "09:39:55-09:50:00 away",
            "09:50:00-10:00:00 work",
            "10:00:00-03:00:00 offline",
        ])
    }
}
