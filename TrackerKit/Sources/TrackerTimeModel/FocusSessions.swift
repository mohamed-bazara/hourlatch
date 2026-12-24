import Foundation
import TrackerCore

// Focus sessions ("Fokusphasen", docs/10 section 5): uninterrupted work of at least 25 minutes.
extension DayTimeline {
    /// Default minimum length of a focus session (25 min).
    public static let defaultFocusMinimum: TimeInterval = 25 * 60

    /// Uninterrupted work stretches of at least `minimum`, in time order.
    ///
    /// A session is a maximal run of adjacent `.work` blocks. Short distractions and private moments that the
    /// builder absorbed into the surrounding work are already part of the work block and do not interrupt it.
    /// Everything else does – distraction, pause, away, private time and also meetings (a meeting is not focus
    /// time). A session that is still running (today) counts with its current length.
    public func focusSessions(minimum: TimeInterval = DayTimeline.defaultFocusMinimum) -> [DateInterval] {
        workRuns().filter { $0.duration >= minimum }
    }

    /// Number of focus sessions of at least ``defaultFocusMinimum``.
    public var focusSessionCount: Int { focusSessions().count }

    /// Maximal runs of adjacent work blocks of any length, in time order.
    func workRuns() -> [DateInterval] {
        var runs: [DateInterval] = []
        var open: (start: Date, end: Date)?
        for block in blocks where block.end > block.start {
            if block.state == .work {
                if let current = open, current.end == block.start {
                    open = (current.start, block.end)
                } else {
                    if let current = open { runs.append(DateInterval(start: current.start, end: current.end)) }
                    open = (block.start, block.end)
                }
            } else if let current = open {
                runs.append(DateInterval(start: current.start, end: current.end))
                open = nil
            }
        }
        if let current = open { runs.append(DateInterval(start: current.start, end: current.end)) }
        return runs
    }
}
