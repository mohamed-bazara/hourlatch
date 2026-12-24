import Foundation
import Testing
@testable import TrackerIntelligence

@Suite("EscalationQueue")
struct EscalationQueueTests {
    private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("Newest first, one entry per key")
    func newestFirstAndDedupe() {
        var queue = EscalationQueue<String, Int>(capacity: 5)
        queue.enqueue("a", payload: 1, at: Self.t0)
        queue.enqueue("b", payload: 2, at: Self.t0.addingTimeInterval(1))
        queue.enqueue("a", payload: 3, at: Self.t0.addingTimeInterval(2))
        #expect(queue.count == 2)
        #expect(queue.contains("a"))

        let first = queue.popNewest()
        #expect(first?.key == "a")
        #expect(first?.payload == 3)
        #expect(queue.popNewest()?.key == "b")
        #expect(queue.popNewest() == nil)
        #expect(queue.isEmpty)
    }

    @Test("The oldest entries are dropped beyond capacity")
    func bounded() {
        var queue = EscalationQueue<Int, Int>(capacity: 2)
        #expect(queue.enqueue(1, payload: 1, at: Self.t0).isEmpty)
        #expect(queue.enqueue(2, payload: 2, at: Self.t0).isEmpty)
        #expect(queue.enqueue(3, payload: 3, at: Self.t0) == [1])
        #expect(queue.items.map(\.key) == [3, 2])
        #expect(EscalationQueue<Int, Int>(capacity: 0).capacity == 1)
    }

    @Test("Removing by key and by age")
    func removal() {
        var queue = EscalationQueue<String, Int>()
        queue.enqueue("old", payload: 0, at: Self.t0)
        queue.enqueue("new", payload: 0, at: Self.t0.addingTimeInterval(60))
        queue.enqueue("x", payload: 0, at: Self.t0.addingTimeInterval(61))
        queue.remove("x")
        #expect(!queue.contains("x"))
        queue.removeItems(enqueuedBefore: Self.t0.addingTimeInterval(30))
        #expect(queue.items.map(\.key) == ["new"])
        queue.removeAll()
        #expect(queue.isEmpty)
    }
}
