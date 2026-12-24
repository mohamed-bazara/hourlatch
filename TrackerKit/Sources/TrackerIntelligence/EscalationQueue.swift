import Foundation

/// Contexts waiting for the local LLM (docs/09, section 6: "one request at a time").
///
/// - Deduplicated by key: enqueueing a key that is already waiting replaces its payload and moves it
///   to the front, so the queue never asks twice for the same context.
/// - Newest first: the context the user is looking at right now is the most useful one to classify.
/// - Bounded: beyond `capacity` the oldest entries are dropped (they can be enqueued again later).
///
/// Pure value type; the recording engine owns it and runs one request at a time.
public struct EscalationQueue<Key: Hashable & Sendable, Payload: Sendable>: Sendable {
    public struct Item: Sendable {
        public var key: Key
        public var payload: Payload
        public var enqueuedAt: Date

        public init(key: Key, payload: Payload, enqueuedAt: Date) {
            self.key = key
            self.payload = payload
            self.enqueuedAt = enqueuedAt
        }
    }

    /// Maximum number of waiting items (at least 1).
    public let capacity: Int
    /// Waiting items, newest first.
    public private(set) var items: [Item] = []

    public init(capacity: Int = 16) {
        self.capacity = max(1, capacity)
    }

    public var isEmpty: Bool { items.isEmpty }
    public var count: Int { items.count }

    public func contains(_ key: Key) -> Bool {
        items.contains { $0.key == key }
    }

    /// Adds `key` at the front (replacing a waiting item with the same key).
    /// - Returns: the keys dropped because the queue was full (oldest first).
    @discardableResult
    public mutating func enqueue(_ key: Key, payload: Payload, at date: Date) -> [Key] {
        items.removeAll { $0.key == key }
        items.insert(Item(key: key, payload: payload, enqueuedAt: date), at: 0)
        guard items.count > capacity else { return [] }
        let dropped = items[capacity...].map(\.key).reversed()
        items.removeSubrange(capacity...)
        return Array(dropped)
    }

    /// Removes and returns the newest item.
    public mutating func popNewest() -> Item? {
        items.isEmpty ? nil : items.removeFirst()
    }

    /// Removes a waiting item, e.g. because its context got a result in another way.
    public mutating func remove(_ key: Key) {
        items.removeAll { $0.key == key }
    }

    /// Removes items enqueued before `date` (their payload is stale).
    public mutating func removeItems(enqueuedBefore date: Date) {
        items.removeAll { $0.enqueuedAt < date }
    }

    public mutating func removeAll() {
        items.removeAll()
    }
}
