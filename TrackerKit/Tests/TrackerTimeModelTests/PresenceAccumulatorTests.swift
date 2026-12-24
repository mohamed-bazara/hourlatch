import Foundation
import Testing
import TrackerCore
@testable import TrackerTimeModel

@Suite("PresenceAccumulator")
struct PresenceAccumulatorTests {
    let base = Fixture.t("06:00")
    let settings = TrackerSettings() // idleRecordingThreshold 30 s

    func at(_ seconds: TimeInterval) -> Date { base.addingTimeInterval(seconds) }

    func opened(_ events: [PresenceEvent], _ kind: PresenceKind) -> (PresenceInterval, UUID)? {
        for event in events {
            if case let .opened(interval, localID) = event, interval.kind == kind { return (interval, localID) }
        }
        return nil
    }

    func closedEnd(_ events: [PresenceEvent], _ localID: UUID) -> Date? {
        for event in events {
            if case let .closed(id, _, end) = event, id == localID { return end }
        }
        return nil
    }

    @Test("Idle below the recording threshold records nothing")
    func idleBelowThreshold() {
        var accumulator = PresenceAccumulator()
        #expect(accumulator.ingest(at: at(0), system: SystemSnapshot(idleSeconds: 2), settings: settings).isEmpty)
        #expect(accumulator.ingest(at: at(5), system: SystemSnapshot(idleSeconds: 7), settings: settings).isEmpty)
        #expect(accumulator.openIntervals.isEmpty)
    }

    @Test("Idle opens at the last input, extends, and closes at the moment of the new input")
    func idleLifecycle() throws {
        var accumulator = PresenceAccumulator()
        _ = accumulator.ingest(at: at(0), system: SystemSnapshot(idleSeconds: 0), settings: settings)
        _ = accumulator.ingest(at: at(25), system: SystemSnapshot(idleSeconds: 25), settings: settings)

        let opening = accumulator.ingest(at: at(30), system: SystemSnapshot(idleSeconds: 30), settings: settings)
        let (interval, localID) = try #require(opened(opening, .idle))
        #expect(interval.start == at(0)) // time of the last input
        #expect(interval.end == at(30))

        #expect(accumulator.ingest(at: at(35), system: SystemSnapshot(idleSeconds: 35), settings: settings)
            == [.updated(localID: localID, id: nil, end: at(35))])
        _ = accumulator.ingest(at: at(900), system: SystemSnapshot(idleSeconds: 900), settings: settings)

        // Input 3 s before the sample: the idle interval ends exactly then.
        let closing = accumulator.ingest(at: at(905), system: SystemSnapshot(idleSeconds: 3), settings: settings)
        #expect(closing == [.closed(localID: localID, id: nil, end: at(902))])
        #expect(accumulator.openInterval(of: .idle) == nil)
    }

    @Test("Input between samples that leaves idle above the threshold starts a new idle interval")
    func idleRestart() throws {
        var accumulator = PresenceAccumulator()
        _ = accumulator.ingest(at: at(0), system: SystemSnapshot(idleSeconds: 0), settings: settings)
        let first = try #require(opened(accumulator.ingest(at: at(100), system: SystemSnapshot(idleSeconds: 100), settings: settings), .idle))
        // A long gap: input at 400, then idle again for 200 s.
        let events = accumulator.ingest(at: at(600), system: SystemSnapshot(idleSeconds: 200), settings: settings)
        #expect(closedEnd(events, first.1) == at(400))
        let second = try #require(opened(events, .idle))
        #expect(second.0.start == at(400))
    }

    @Test("Idle never starts before the first sample")
    func idleClampedToFirstSample() throws {
        var accumulator = PresenceAccumulator()
        let events = accumulator.ingest(at: at(0), system: SystemSnapshot(idleSeconds: 7200), settings: settings)
        let (interval, _) = try #require(opened(events, .idle))
        #expect(interval.start == at(0))
    }

    @Test("Lock and unlock events open and close a locked interval at their exact times")
    func lockEvents() throws {
        var accumulator = PresenceAccumulator()
        _ = accumulator.ingest(at: at(0), system: SystemSnapshot(), settings: settings)
        let lockEvents = accumulator.handle(.screenLocked, at: at(2))
        let (interval, localID) = try #require(opened(lockEvents, .locked))
        #expect(interval.start == at(2))

        // A stale snapshot (taken before the event) must not end the lock.
        #expect(accumulator.ingest(at: at(1), system: SystemSnapshot(screenLocked: false), settings: settings).isEmpty)
        #expect(accumulator.openInterval(of: .locked) != nil)
        // While locked it keeps being extended, even if the snapshot cannot see the lock.
        #expect(accumulator.ingest(at: at(7), system: SystemSnapshot(screenLocked: false), settings: settings)
            == [.updated(localID: localID, id: nil, end: at(7))])

        #expect(accumulator.handle(.screenUnlocked, at: at(1800)) == [.closed(localID: localID, id: nil, end: at(1800))])
        #expect(accumulator.openInterval(of: .locked) == nil)
    }

    @Test("A locked snapshot without event opens and closes the locked interval")
    func lockSnapshot() throws {
        var accumulator = PresenceAccumulator()
        let events = accumulator.ingest(at: at(0), system: SystemSnapshot(screenLocked: true), settings: settings)
        let (_, localID) = try #require(opened(events, .locked))
        #expect(accumulator.ingest(at: at(5), system: SystemSnapshot(screenLocked: false), settings: settings)
            == [.closed(localID: localID, id: nil, end: at(5))])
    }

    @Test("Sleep closes idle, meeting and background work; wake ends the asleep interval")
    func sleepAndWake() throws {
        var accumulator = PresenceAccumulator()
        let busy = SystemSnapshot(
            idleSeconds: 0, microphoneInUse: true, meetingAppActive: true,
            backgroundWork: [BackgroundWorkSignal(kind: .claudeCode, label: "Claude Code")]
        )
        _ = accumulator.ingest(at: at(0), system: busy, settings: settings)
        var quiet = busy
        quiet.idleSeconds = 60
        _ = accumulator.ingest(at: at(60), system: quiet, settings: settings)
        #expect(accumulator.openIntervals.map(\.kind) == [.idle, .meeting, .backgroundWork])

        let sleepEvents = accumulator.handle(.willSleep, at: at(100))
        let closedCount = sleepEvents.filter { if case .closed = $0 { true } else { false } }.count
        #expect(closedCount == 3)
        let (asleep, asleepID) = try #require(opened(sleepEvents, .asleep))
        #expect(asleep.start == at(100))
        #expect(accumulator.openIntervals.map(\.kind) == [.asleep])

        #expect(accumulator.handle(.didWake, at: at(8 * 3600)) == [.closed(localID: asleepID, id: nil, end: at(8 * 3600))])

        // Idle after wake never reaches back into the night.
        let after = accumulator.ingest(at: at(8 * 3600 + 40), system: SystemSnapshot(idleSeconds: 30_000), settings: settings)
        let (idle, _) = try #require(opened(after, .idle))
        #expect(idle.start == at(8 * 3600))
    }

    @Test("A missed wake notification is repaired by the first input after sleep")
    func missedWake() throws {
        var accumulator = PresenceAccumulator()
        _ = accumulator.ingest(at: at(0), system: SystemSnapshot(idleSeconds: 0), settings: settings)
        let (_, asleepID) = try #require(opened(accumulator.handle(.willSleep, at: at(10)), .asleep))
        // Sample racing the sleep notification: no input since, stays asleep.
        #expect(accumulator.ingest(at: at(12), system: SystemSnapshot(idleSeconds: 12), settings: settings)
            == [.updated(localID: asleepID, id: nil, end: at(12))])
        // Next morning, user typed 5 s ago.
        let events = accumulator.ingest(at: at(30_000), system: SystemSnapshot(idleSeconds: 5), settings: settings)
        #expect(closedEnd(events, asleepID) == at(29_995))
    }

    @Test("Meeting while mic and meeting app are active")
    func meeting() throws {
        var accumulator = PresenceAccumulator()
        #expect(opened(accumulator.ingest(at: at(0), system: SystemSnapshot(microphoneInUse: true), settings: settings), .meeting) == nil)
        let inCall = SystemSnapshot(cameraInUse: true, meetingAppActive: true)
        let (interval, localID) = try #require(opened(accumulator.ingest(at: at(5), system: inCall, settings: settings), .meeting))
        #expect(interval.start == at(5))
        #expect(interval.label == nil)
        #expect(accumulator.ingest(at: at(10), system: inCall, settings: settings) == [.updated(localID: localID, id: nil, end: at(10))])
        #expect(accumulator.ingest(at: at(15), system: SystemSnapshot(meetingAppActive: true), settings: settings)
            == [.closed(localID: localID, id: nil, end: at(15))])
    }

    @Test("Background work label joins unique labels; a new set starts a new interval")
    func backgroundWork() throws {
        var accumulator = PresenceAccumulator()
        let claude = BackgroundWorkSignal(kind: .claudeCode, label: "Claude Code", projectHint: "client-a")
        let claude2 = BackgroundWorkSignal(kind: .claudeCode, label: "Claude Code", projectHint: "client-b")
        let whisper = BackgroundWorkSignal(kind: .transcription, label: "Whisper")

        let first = accumulator.ingest(at: at(0), system: SystemSnapshot(backgroundWork: [claude, whisper, claude2]), settings: settings)
        let (interval, localID) = try #require(opened(first, .backgroundWork))
        #expect(interval.label == "Claude Code, Whisper")

        // Same set in another order: just extended.
        #expect(accumulator.ingest(at: at(5), system: SystemSnapshot(backgroundWork: [whisper, claude]), settings: settings)
            == [.updated(localID: localID, id: nil, end: at(5))])

        let changed = accumulator.ingest(at: at(10), system: SystemSnapshot(backgroundWork: [claude]), settings: settings)
        #expect(closedEnd(changed, localID) == at(10))
        #expect(opened(changed, .backgroundWork)?.0.label == "Claude Code")

        let ended = accumulator.ingest(at: at(15), system: SystemSnapshot(), settings: settings)
        #expect(ended.count == 1)
        #expect(accumulator.openInterval(of: .backgroundWork) == nil)
    }

    @Test("Database IDs are carried by later events; close(at:) ends everything")
    func databaseIDsAndShutdown() throws {
        var accumulator = PresenceAccumulator()
        let (_, localID) = try #require(opened(accumulator.ingest(at: at(0), system: SystemSnapshot(screenLocked: true), settings: settings), .locked))
        accumulator.assignDatabaseID(7, for: localID)
        #expect(accumulator.ingest(at: at(5), system: SystemSnapshot(screenLocked: true), settings: settings)
            == [.updated(localID: localID, id: 7, end: at(5))])
        #expect(accumulator.close(at: at(6)) == [.closed(localID: localID, id: 7, end: at(6))])
        #expect(accumulator.openIntervals.isEmpty)
    }
}
