import Foundation
import Testing
import TrackerCore
@testable import TrackerTimeModel

@Suite("SegmentAccumulator")
struct SegmentAccumulatorTests {
    let base = Fixture.t("09:00")
    let codeKey = ContextKey(bundleID: "com.microsoft.VSCode", domain: nil, projectHint: "client-a", browserProfile: nil, title: "main.swift")
    let otherFileKey = ContextKey(bundleID: "com.microsoft.VSCode", domain: nil, projectHint: "client-a", browserProfile: nil, title: "app.swift")
    let youTubeKey = ContextKey(bundleID: "com.apple.Safari", domain: "youtube.com", projectHint: nil, browserProfile: "Alex", title: nil)
    let code = Fixture.work(project: "Client A")

    func at(_ seconds: TimeInterval) -> Date { base.addingTimeInterval(seconds) }

    func feed(
        _ accumulator: inout SegmentAccumulator, _ seconds: TimeInterval, _ key: ContextKey?, _ classification: Classification?
    ) -> [SegmentEvent] {
        accumulator.ingest(
            at: at(seconds), context: key, bundleID: key?.bundleID, appName: key.map { _ in "App" },
            domain: key?.domain, classification: classification, sampleInterval: 5
        )
    }

    @Test("Same context extends one segment; end = last sample + interval")
    func extendsSegment() throws {
        var accumulator = SegmentAccumulator()
        let first = feed(&accumulator, 0, codeKey, code)
        guard case let .started(segment, localID)? = first.first else {
            Issue.record("expected .started, got \(first)")
            return
        }
        #expect(first.count == 1)
        #expect(segment.start == at(0))
        #expect(segment.end == at(5))
        #expect(segment.bundleID == "com.microsoft.VSCode")
        #expect(segment.classification == code)

        #expect(feed(&accumulator, 5, codeKey, code) == [.extended(localID: localID, id: nil, end: at(10))])
        #expect(feed(&accumulator, 10, codeKey, code) == [.extended(localID: localID, id: nil, end: at(15))])
        #expect(accumulator.currentSegment?.end == at(15))
        #expect(accumulator.currentLocalID == localID)
    }

    @Test("Context change closes at the new sample and starts a new segment there")
    func contextChange() {
        var accumulator = SegmentAccumulator()
        _ = feed(&accumulator, 0, codeKey, code)
        let firstID = accumulator.currentLocalID!
        _ = feed(&accumulator, 5, codeKey, code)
        let events = feed(&accumulator, 10, otherFileKey, code)

        #expect(events.count == 2)
        #expect(events.first == .closed(localID: firstID, id: nil, end: at(10)))
        guard case let .started(segment, localID)? = events.last else {
            Issue.record("expected .started")
            return
        }
        #expect(segment.start == at(10))
        #expect(localID != firstID)
    }

    @Test("A late sample (jitter) keeps the recording gap-free")
    func jitter() {
        var accumulator = SegmentAccumulator()
        _ = feed(&accumulator, 0, codeKey, code)
        let firstID = accumulator.currentLocalID!
        let events = feed(&accumulator, 12, youTubeKey, Fixture.entertainment) // 12 s <= 3 × 5 s
        #expect(events.first == .closed(localID: firstID, id: nil, end: at(12)))
    }

    @Test("Gap > 3 × interval (sleep) closes at last sample + interval and starts anew")
    func gap() {
        var accumulator = SegmentAccumulator()
        _ = feed(&accumulator, 0, codeKey, code)
        _ = feed(&accumulator, 5, codeKey, code)
        let firstID = accumulator.currentLocalID!
        let events = feed(&accumulator, 3600, codeKey, code)

        #expect(events.count == 2)
        #expect(events.first == .closed(localID: firstID, id: nil, end: at(10)))
        guard case let .started(segment, _)? = events.last else {
            Issue.record("expected .started")
            return
        }
        #expect(segment.start == at(3600))
        #expect(segment.end == at(3605))
    }

    @Test("Exactly 3 × interval is not a gap")
    func noGapAtLimit() {
        var accumulator = SegmentAccumulator()
        _ = feed(&accumulator, 0, codeKey, code)
        let localID = accumulator.currentLocalID!
        #expect(feed(&accumulator, 15, codeKey, code) == [.extended(localID: localID, id: nil, end: at(20))])
    }

    @Test("No context (locked / no window) closes the segment")
    func nilContext() {
        var accumulator = SegmentAccumulator()
        _ = feed(&accumulator, 0, codeKey, code)
        let localID = accumulator.currentLocalID!
        #expect(feed(&accumulator, 5, nil, nil) == [.closed(localID: localID, id: nil, end: at(5))])
        #expect(accumulator.currentSegment == nil)
        #expect(feed(&accumulator, 10, nil, nil).isEmpty)

        let restarted = feed(&accumulator, 15, codeKey, code)
        guard case let .started(segment, _)? = restarted.first else {
            Issue.record("expected .started")
            return
        }
        #expect(segment.start == at(15))
    }

    @Test("Late classification for the same context reclassifies the open segment")
    func reclassify() {
        var accumulator = SegmentAccumulator()
        let pending = Classification(categoryID: "research", scope: .work, confidence: 0.4, source: .fallback, needsReview: true)
        _ = feed(&accumulator, 0, youTubeKey, pending)
        let localID = accumulator.currentLocalID!

        // Only confidence/source/topic differ.
        var refined = pending
        refined.confidence = 0.8
        refined.source = .llm
        refined.topic = "Research: solar storage"
        let first = feed(&accumulator, 5, youTubeKey, refined)
        #expect(first == [.reclassified(localID: localID, id: nil, refined), .extended(localID: localID, id: nil, end: at(10))])

        // Category and scope change: still the same segment.
        let events = feed(&accumulator, 10, youTubeKey, Fixture.entertainment)
        #expect(events == [
            .reclassified(localID: localID, id: nil, Fixture.entertainment),
            .extended(localID: localID, id: nil, end: at(15)),
        ])
        #expect(accumulator.currentSegment?.classification == Fixture.entertainment)
        #expect(accumulator.currentSegment?.start == at(0))

        // Unchanged or unknown classification: no event besides the extension.
        #expect(feed(&accumulator, 15, youTubeKey, Fixture.entertainment) == [.extended(localID: localID, id: nil, end: at(20))])
        #expect(feed(&accumulator, 20, youTubeKey, nil) == [.extended(localID: localID, id: nil, end: at(25))])
    }

    @Test("Missing classification starts with the placeholder")
    func placeholder() {
        var accumulator = SegmentAccumulator()
        let events = accumulator.ingest(
            at: at(0), context: youTubeKey, bundleID: nil, appName: nil, domain: nil, classification: nil, sampleInterval: 5
        )
        guard case let .started(segment, _)? = events.first else {
            Issue.record("expected .started")
            return
        }
        #expect(segment.classification == SegmentAccumulator.placeholderClassification)
        #expect(segment.bundleID == "com.apple.Safari")
        #expect(segment.appName == "com.apple.Safari")
        #expect(segment.domain == "youtube.com")
    }

    @Test("Database IDs are carried by later events")
    func databaseIDs() {
        var accumulator = SegmentAccumulator()
        _ = feed(&accumulator, 0, codeKey, code)
        let localID = accumulator.currentLocalID!
        accumulator.assignDatabaseID(42, for: localID)
        accumulator.assignDatabaseID(99, for: UUID()) // unknown: ignored
        #expect(feed(&accumulator, 5, codeKey, code) == [.extended(localID: localID, id: 42, end: at(10))])
        #expect(feed(&accumulator, 10, youTubeKey, Fixture.entertainment).first == .closed(localID: localID, id: 42, end: at(10)))
    }

    @Test("close(at:) ends the open segment like a context change")
    func shutdown() {
        var accumulator = SegmentAccumulator()
        _ = feed(&accumulator, 0, codeKey, code)
        let localID = accumulator.currentLocalID!
        #expect(accumulator.close(at: at(3)) == [.closed(localID: localID, id: nil, end: at(3))])
        #expect(accumulator.close(at: at(4)).isEmpty)

        // Long after the last sample: the segment ends one interval after it.
        _ = feed(&accumulator, 100, codeKey, code)
        let second = accumulator.currentLocalID!
        #expect(accumulator.close(at: at(1000)) == [.closed(localID: second, id: nil, end: at(105))])
    }

    @Test("A clock going backwards never produces a negative segment")
    func clockBackwards() {
        var accumulator = SegmentAccumulator()
        _ = feed(&accumulator, 100, codeKey, code)
        let localID = accumulator.currentLocalID!
        let events = feed(&accumulator, 50, codeKey, code)
        #expect(events.first == .closed(localID: localID, id: nil, end: at(100)))
        guard case let .started(segment, _)? = events.last else {
            Issue.record("expected .started")
            return
        }
        #expect(segment.start == at(50))
    }
}
