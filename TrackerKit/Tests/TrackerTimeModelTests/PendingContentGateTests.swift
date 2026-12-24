import Foundation
import Testing
import TrackerCore
@testable import TrackerTimeModel

@Suite("PendingContentGate")
struct PendingContentGateTests {
    private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private static func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    private static func safari(pending: Bool, pid: Int32 = 10) -> WindowSnapshot {
        WindowSnapshot(
            bundleID: "com.apple.Safari", appName: "Safari", pid: pid,
            windowTitle: pending ? nil : "Seite", url: pending ? nil : "https://example.com", contentPending: pending
        )
    }

    private static let code = WindowSnapshot(bundleID: "com.microsoft.VSCode", appName: "Code", pid: 20, windowTitle: "main.swift — acme")

    @Test("Resolved samples are used directly")
    func resolved() {
        var gate = PendingContentGate()
        #expect(gate.evaluate(window: Self.code, at: Self.t0, openSegmentBundleID: nil) == .use(replayFrom: nil))
        #expect(gate.evaluate(window: Self.safari(pending: false), at: Self.at(5), openSegmentBundleID: "com.microsoft.VSCode")
            == .use(replayFrom: nil))
    }

    @Test("A newly activated browser is held and replayed from the first pending sample")
    func holdAndReplay() {
        var gate = PendingContentGate()
        #expect(gate.evaluate(window: Self.safari(pending: true), at: Self.at(5), openSegmentBundleID: "com.microsoft.VSCode") == .hold)
        #expect(gate.evaluate(window: Self.safari(pending: true), at: Self.at(10), openSegmentBundleID: "com.microsoft.VSCode") == .hold)
        #expect(gate.evaluate(window: Self.safari(pending: false), at: Self.at(15), openSegmentBundleID: "com.microsoft.VSCode")
            == .use(replayFrom: Self.at(5)))
        // The hold is consumed.
        #expect(gate.evaluate(window: Self.safari(pending: false), at: Self.at(20), openSegmentBundleID: "com.apple.Safari")
            == .use(replayFrom: nil))
    }

    @Test("A held sample is dropped when another app comes first")
    func droppedOnAppSwitch() {
        var gate = PendingContentGate()
        #expect(gate.evaluate(window: Self.safari(pending: true), at: Self.at(5), openSegmentBundleID: "com.microsoft.VSCode") == .hold)
        #expect(gate.evaluate(window: Self.code, at: Self.at(10), openSegmentBundleID: "com.microsoft.VSCode") == .use(replayFrom: nil))
        // Another browser process is a different window: no replay either.
        #expect(gate.evaluate(window: Self.safari(pending: true, pid: 10), at: Self.at(15), openSegmentBundleID: "com.microsoft.VSCode") == .hold)
        #expect(gate.evaluate(window: Self.safari(pending: false, pid: 11), at: Self.at(20), openSegmentBundleID: "com.microsoft.VSCode")
            == .use(replayFrom: nil))
    }

    @Test("Dropping held samples reports the last held sample time, once")
    func droppedHoldTime() {
        var gate = PendingContentGate()
        _ = gate.evaluate(window: Self.safari(pending: true), at: Self.at(5), openSegmentBundleID: "com.microsoft.VSCode")
        #expect(gate.droppedHoldAt == nil)
        _ = gate.evaluate(window: Self.safari(pending: true), at: Self.at(10), openSegmentBundleID: "com.microsoft.VSCode")
        #expect(gate.droppedHoldAt == nil)
        #expect(gate.evaluate(window: Self.code, at: Self.at(15), openSegmentBundleID: "com.microsoft.VSCode") == .use(replayFrom: nil))
        #expect(gate.droppedHoldAt == Self.at(10))
        #expect(gate.evaluate(window: Self.code, at: Self.at(20), openSegmentBundleID: "com.microsoft.VSCode") == .use(replayFrom: nil))
        #expect(gate.droppedHoldAt == nil)

        // Another pending window replaces the held one: the old hold is dropped, the new one is held.
        _ = gate.evaluate(window: Self.safari(pending: true, pid: 10), at: Self.at(25), openSegmentBundleID: "com.microsoft.VSCode")
        #expect(gate.evaluate(window: Self.safari(pending: true, pid: 11), at: Self.at(30), openSegmentBundleID: "com.microsoft.VSCode") == .hold)
        #expect(gate.droppedHoldAt == Self.at(25))

        // A replayed hold is not dropped.
        #expect(gate.evaluate(window: Self.safari(pending: false, pid: 11), at: Self.at(35), openSegmentBundleID: "com.microsoft.VSCode")
            == .use(replayFrom: Self.at(30)))
        #expect(gate.droppedHoldAt == nil)
    }

    @Test("With the dropped seconds given to the open segment, no gap appears before the next app")
    func droppedHoldLeavesNoGap() {
        // Samples drift to ~5.9 s (timer tolerance); the browser's quick tick was skipped.
        var gate = PendingContentGate()
        var accumulator = SegmentAccumulator()
        var events: [SegmentEvent] = []
        let codeKey = ContextKey(bundleID: Self.code.bundleID, domain: nil, projectHint: "acme", browserProfile: nil, title: nil)
        let otherKey = ContextKey(bundleID: "com.example.mystery", domain: nil, projectHint: nil, browserProfile: nil, title: "x")

        func feed(_ key: ContextKey, _ bundleID: String, at time: TimeInterval) {
            events += accumulator.ingest(at: Self.at(time), context: key, bundleID: bundleID, appName: nil, domain: nil,
                                         classification: nil, sampleInterval: 5)
        }
        feed(codeKey, Self.code.bundleID, at: 0)
        _ = gate.evaluate(window: Self.code, at: Self.at(0), openSegmentBundleID: nil)
        #expect(gate.evaluate(window: Self.safari(pending: true), at: Self.at(5.9), openSegmentBundleID: Self.code.bundleID) == .hold)
        #expect(gate.evaluate(window: Self.safari(pending: true), at: Self.at(11.8), openSegmentBundleID: Self.code.bundleID) == .hold)
        let mystery = WindowSnapshot(bundleID: "com.example.mystery", appName: "Mystery", pid: 30, windowTitle: "x")
        #expect(gate.evaluate(window: mystery, at: Self.at(17.7), openSegmentBundleID: Self.code.bundleID) == .use(replayFrom: nil))
        // What the engine does with `droppedHoldAt`: extend the open segment first, then record the new app.
        if let dropped = gate.droppedHoldAt { feed(codeKey, Self.code.bundleID, at: dropped.timeIntervalSince(Self.t0)) }
        feed(otherKey, mystery.bundleID, at: 17.7)

        let closed = events.compactMap { event -> Date? in
            if case .closed(_, _, let end) = event { return end }
            return nil
        }
        let started = events.compactMap { event -> Date? in
            if case .started(let segment, _) = event { return segment.start }
            return nil
        }
        #expect(closed == [Self.at(17.7)], "the code segment must end where the next app starts")
        #expect(started == [Self.at(0), Self.at(17.7)])
    }

    @Test("A long pending phase is finally recorded as it is")
    func holdLimit() {
        var gate = PendingContentGate()
        var time: TimeInterval = 0
        for _ in 0..<PendingContentGate.maxHoldSamples {
            time += 5
            #expect(gate.evaluate(window: Self.safari(pending: true), at: Self.at(time), openSegmentBundleID: nil) == .hold)
        }
        time += 5
        #expect(gate.evaluate(window: Self.safari(pending: true), at: Self.at(time), openSegmentBundleID: nil) == .use(replayFrom: Self.at(5)))
    }

    @Test("The open segment of the same app continues while its URL is fetched, within a limit")
    func continueSameApp() {
        var gate = PendingContentGate()
        for index in 1...PendingContentGate.maxContinueSamples {
            #expect(gate.evaluate(window: Self.safari(pending: true), at: Self.at(Double(index) * 5), openSegmentBundleID: "com.apple.Safari")
                == .continueOpenSegment)
        }
        #expect(gate.evaluate(window: Self.safari(pending: true), at: Self.at(100), openSegmentBundleID: "com.apple.Safari")
            == .use(replayFrom: nil))
        // A resolved sample resets the counter.
        #expect(gate.evaluate(window: Self.safari(pending: false), at: Self.at(105), openSegmentBundleID: "com.apple.Safari")
            == .use(replayFrom: nil))
        #expect(gate.evaluate(window: Self.safari(pending: true), at: Self.at(110), openSegmentBundleID: "com.apple.Safari")
            == .continueOpenSegment)
    }

    @Test("Reset forgets a held sample")
    func resetForgets() {
        var gate = PendingContentGate()
        #expect(gate.evaluate(window: Self.safari(pending: true), at: Self.at(5), openSegmentBundleID: nil) == .hold)
        gate.reset()
        #expect(gate.evaluate(window: Self.safari(pending: false), at: Self.at(10), openSegmentBundleID: nil) == .use(replayFrom: nil))
    }
}
