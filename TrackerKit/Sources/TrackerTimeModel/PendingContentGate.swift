import Foundation
import TrackerCore

/// Decides how the recording engine treats a sample whose browser content is still being fetched
/// (`WindowSnapshot.contentPending`: the URL is unknown, so the title was withheld).
///
/// Recording such a sample as it is would create a short browser segment without domain (classified
/// as unclear research and flagged for review) right before the real one. Instead:
/// - **Same app as the open segment** (e.g. a tab switch): the open segment simply continues for up to
///   ``maxContinueSamples`` samples; the new context starts with the first sample whose URL is known.
/// - **Newly activated app**: the sample is held for up to ``maxHoldSamples`` samples. When the URL arrives,
///   the engine replays the resolved sample at the time of the first held sample (`replayFrom`), so the
///   new segment starts when the app really came to the front. If another app comes first, the held
///   sample is dropped and the few seconds stay with the previous segment: ``droppedHoldAt`` tells the
///   engine to extend the open segment to the last held sample before recording the new one (held samples
///   never reach the ``SegmentAccumulator``, so without that its gap check would see a hole).
/// - If the content stays pending longer, the sample is used as it is (the URL really cannot be read).
public struct PendingContentGate: Sendable, Equatable {
    public enum Decision: Sendable, Equatable {
        /// Record the sample. If `replayFrom` is set, first record it at that earlier time.
        case use(replayFrom: Date?)
        /// Extend the open segment with its own context; ignore this sample's (withheld) content.
        case continueOpenSegment
        /// Record nothing for this sample yet.
        case hold
    }

    /// Samples a newly activated app may be held while its URL is fetched. Kept small so that the
    /// replayed start and the current sample stay within the accumulator's gap limit (3 × interval).
    public static let maxHoldSamples = 2
    /// Samples the open segment of the same app may be continued while the URL is fetched.
    public static let maxContinueSamples = 6

    private struct Identity: Sendable, Equatable {
        var bundleID: String
        var pid: Int32
    }

    private var identity: Identity?
    private var pendingCount = 0
    private var heldSince: Date?
    private var lastHeldAt: Date?

    /// Set by the last ``evaluate(window:at:openSegmentBundleID:)`` when it dropped held samples because
    /// another app or window came first: the time of the last dropped sample. The engine extends the open
    /// segment to this time before handling the decision. `nil` otherwise.
    public private(set) var droppedHoldAt: Date?

    public init() {}

    /// Classifies one sample.
    /// - Parameters:
    ///   - window: the frontmost window of the sample.
    ///   - now: sample time.
    ///   - openSegmentBundleID: bundle ID of the segment that is currently open, if any.
    public mutating func evaluate(window: WindowSnapshot, at now: Date, openSegmentBundleID: String?) -> Decision {
        let current = Identity(bundleID: window.bundleID, pid: window.pid)
        droppedHoldAt = nil

        guard window.contentPending else {
            let replay = identity == current ? heldSince : nil
            if replay == nil { droppedHoldAt = lastHeldAt }
            reset()
            return .use(replayFrom: replay)
        }

        if identity != current {
            droppedHoldAt = lastHeldAt
            reset()
            identity = current
        }
        pendingCount += 1

        if openSegmentBundleID == window.bundleID {
            return pendingCount <= Self.maxContinueSamples ? .continueOpenSegment : .use(replayFrom: nil)
        }
        if pendingCount <= Self.maxHoldSamples {
            if heldSince == nil { heldSince = now }
            lastHeldAt = now
            return .hold
        }
        let replay = heldSince
        heldSince = nil
        lastHeldAt = nil
        return .use(replayFrom: replay)
    }

    /// Forgets any held sample (e.g. on lock, sleep or pause).
    public mutating func reset() {
        identity = nil
        pendingCount = 0
        heldSince = nil
        lastHeldAt = nil
    }
}
