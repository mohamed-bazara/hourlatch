import Foundation
import TrackerCore

/// A change to the recorded activity segments, produced by ``SegmentAccumulator``.
///
/// The app persists these events: insert a row on `.started`, update the end on `.extended` / `.closed`
/// and the classification on `.reclassified`. `localID` identifies a segment before and after it got a
/// database ID; `id` is filled in once the app called ``SegmentAccumulator/assignDatabaseID(_:for:)``.
public enum SegmentEvent: Sendable, Equatable {
    /// A new segment was opened. Its `end` is provisional (`start + sampleInterval`).
    case started(ActivitySegment, localID: UUID)
    /// The open segment continues; persist the new provisional end (`last sample + sampleInterval`).
    case extended(localID: UUID, id: Int64?, end: Date)
    /// The segment is finished; `end` is final.
    case closed(localID: UUID, id: Int64?, end: Date)
    /// The open segment got a new classification. It applies to the whole segment.
    case reclassified(localID: UUID, id: Int64?, Classification)
}

/// Turns the ~5 s samples of the recording engine into ``ActivitySegment``s.
///
/// Rules (docs/09, section 2 – the time model applies thresholds later, this only records facts):
/// - A new segment starts when the ``ContextKey`` changes.
/// - Same context = same segment: a different classification for the same context (the LLM answered later,
///   a rule changed) does **not** split the segment but emits `.reclassified` for the whole open segment.
/// - Gap: if more than `3 × sampleInterval` passed since the last sample (Mac slept, app suspended) the open
///   segment is closed at `last sample + sampleInterval` and a new one starts at the current sample.
/// - Without a gap a segment ends exactly where the next one starts (the current sample time), so the
///   recording has no holes. While a segment stays open its provisional end is `sample + sampleInterval`.
/// - `context == nil` (screen locked, no frontmost window) closes the open segment.
///
/// The struct holds only the open segment, so it is cheap to keep in a long-running engine.
public struct SegmentAccumulator: Sendable {
    /// Recording counts as interrupted when the time since the last sample exceeds this many sample intervals.
    public static let gapFactor: Double = 3

    /// Classification used when a segment starts before anything classified it.
    public static let placeholderClassification = Classification(
        categoryID: BuiltInCategory.other.id,
        scope: .unknown,
        confidence: 0,
        source: .fallback
    )

    /// The open segment (provisional end), if any.
    public private(set) var currentSegment: ActivitySegment?
    /// Local identifier of ``currentSegment``.
    public private(set) var currentLocalID: UUID?

    private var currentContext: ContextKey?
    private var lastSampleAt: Date?
    private var lastSampleInterval: TimeInterval = 5

    public init() {}

    /// Feeds one sample.
    ///
    /// - Parameters:
    ///   - now: Sample time.
    ///   - context: Identity of what is on screen; `nil` when locked or nothing is frontmost.
    ///   - bundleID: Frontmost app; defaults to `context.bundleID`.
    ///   - appName: Display name; defaults to the bundle ID.
    ///   - domain: Registrable domain (long-term field); defaults to `context.domain`.
    ///   - classification: Current classification. `nil` means "not known yet": an open segment keeps its
    ///     classification, a new segment gets ``placeholderClassification``.
    ///   - sampleInterval: Nominal time between samples (usually `TrackerSettings.sampleInterval`).
    /// - Returns: Events to persist, in order.
    public mutating func ingest(
        at now: Date,
        context: ContextKey?,
        bundleID: String?,
        appName: String?,
        domain: String?,
        classification: Classification?,
        sampleInterval: TimeInterval
    ) -> [SegmentEvent] {
        let interval = max(sampleInterval, 0.1)
        defer {
            lastSampleAt = now
            lastSampleInterval = interval
        }
        var events: [SegmentEvent] = []

        guard let context else {
            if let closed = closeCurrent(at: now, interval: interval) { events.append(closed) }
            return events
        }

        if var segment = currentSegment, let localID = currentLocalID,
           currentContext == context, !isInterrupted(at: now, interval: interval) {
            if let classification, classification != segment.classification {
                segment.classification = classification
                events.append(.reclassified(localID: localID, id: segment.id, classification))
            }
            segment.end = max(segment.start, now.addingTimeInterval(interval))
            currentSegment = segment
            events.append(.extended(localID: localID, id: segment.id, end: segment.end))
            return events
        }

        if let closed = closeCurrent(at: now, interval: interval) { events.append(closed) }

        let bundle = bundleID ?? context.bundleID
        let segment = ActivitySegment(
            start: now,
            end: now.addingTimeInterval(interval),
            bundleID: bundle,
            appName: appName ?? bundle,
            domain: domain ?? context.domain,
            classification: classification ?? Self.placeholderClassification
        )
        let localID = UUID()
        currentSegment = segment
        currentLocalID = localID
        currentContext = context
        events.append(.started(segment, localID: localID))
        return events
    }

    /// Closes the open segment, e.g. on shutdown. The end follows the same rule as for a context change.
    public mutating func close(at date: Date) -> [SegmentEvent] {
        let event = closeCurrent(at: date, interval: lastSampleInterval)
        lastSampleAt = nil
        return event.map { [$0] } ?? []
    }

    /// Stores the database ID of a segment so that later events carry it.
    /// IDs for segments that are no longer open are ignored (the app keeps its own mapping for those).
    public mutating func assignDatabaseID(_ id: Int64, for localID: UUID) {
        guard currentLocalID == localID else { return }
        currentSegment?.id = id
    }

    // MARK: - Private

    private func isInterrupted(at now: Date, interval: TimeInterval) -> Bool {
        guard let lastSampleAt else { return false }
        let elapsed = now.timeIntervalSince(lastSampleAt)
        return elapsed > Self.gapFactor * interval || elapsed < 0
    }

    /// End of the open segment if it is closed by a sample at `now`.
    private func closingEnd(for segment: ActivitySegment, at now: Date, interval: TimeInterval) -> Date {
        var end = now
        if let lastSampleAt, now.timeIntervalSince(lastSampleAt) > Self.gapFactor * interval {
            // Interrupted (sleep / suspension): assume the context lasted one more sample interval.
            end = lastSampleAt.addingTimeInterval(interval)
        }
        // A clock that went backwards must not produce a negative segment.
        return max(segment.start, end)
    }

    private mutating func closeCurrent(at now: Date, interval: TimeInterval) -> SegmentEvent? {
        guard let segment = currentSegment, let localID = currentLocalID else { return nil }
        let end = closingEnd(for: segment, at: now, interval: interval)
        currentSegment = nil
        currentLocalID = nil
        currentContext = nil
        return .closed(localID: localID, id: segment.id, end: end)
    }
}
