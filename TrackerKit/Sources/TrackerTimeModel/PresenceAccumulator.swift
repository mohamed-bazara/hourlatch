import Foundation
import TrackerCore

/// System notifications that change presence immediately (forwarded by the app from NSWorkspace /
/// distributed notifications).
public enum PresenceSystemEvent: String, Sendable, Equatable, CaseIterable {
    case screenLocked
    case screenUnlocked
    case willSleep
    case didWake
}

/// A change to the recorded presence intervals, produced by ``PresenceAccumulator``.
public enum PresenceEvent: Sendable, Equatable {
    /// A new interval started. `end` is provisional.
    case opened(PresenceInterval, localID: UUID)
    /// The open interval continues until `end` (sent on every sample, so a crash loses at most one sample).
    case updated(localID: UUID, id: Int64?, end: Date)
    /// The interval is finished; `end` is final.
    case closed(localID: UUID, id: Int64?, end: Date)
}

/// Records presence facts (idle, locked, asleep, meeting, background work) as ``PresenceInterval``s.
///
/// Only facts are recorded; all thresholds except `idleRecordingThreshold` are applied later by the
/// ``DayTimelineBuilder``, so changed settings apply retroactively.
///
/// - **idle**: opens when `idleSeconds >= idleRecordingThreshold`, with `start` = time of the last input
///   (`sample - idleSeconds`). It is extended while no new input happens and closed at the moment of the
///   next input (`sample - newIdleSeconds`). "New input" means the implied last-input time moved forward,
///   which covers the case "idleSeconds dropped below the previous value" and also gaps between samples.
///   An idle interval never starts before the first sample, the last wake or the end of the previous idle interval.
/// - **locked**: from ``PresenceSystemEvent/screenLocked`` (or `SystemSnapshot.screenLocked`) until unlocked.
///   Snapshots older than the last lock event are ignored, so a stale sample cannot undo an event.
/// - **asleep**: ``PresenceSystemEvent/willSleep`` → ``PresenceSystemEvent/didWake`` (end = wake time).
///   Sleep closes idle, meeting and background work. If the wake notification is missed, the first sample that
///   shows user input after the sleep began closes the interval at that input.
/// - **meeting**: while `SystemSnapshot.isInMeeting`.
/// - **backgroundWork**: while `SystemSnapshot.backgroundWork` is non-empty; the label is the unique signal
///   labels joined with ", ". A different set of labels closes the interval and opens a new one.
///
/// The app should not call ``ingest(at:system:settings:)`` between `willSleep` and `didWake`.
public struct PresenceAccumulator: Sendable {
    private struct OpenInterval: Sendable {
        var interval: PresenceInterval
        let localID: UUID
    }

    /// Order in which kinds are processed and events are emitted.
    private static let kindOrder: [PresenceKind] = [.idle, .locked, .asleep, .meeting, .backgroundWork]
    /// Movement of the implied last-input time that counts as new input (absorbs timing jitter).
    private static let inputTolerance: TimeInterval = 1

    private var open: [PresenceKind: OpenInterval] = [:]
    private var lastInputAt: Date?
    private var idleFloor: Date?
    private var lockedByEvent = false
    private var lockedBySnapshot = false
    private var lastLockEventAt: Date?
    private var backgroundLabels: Set<String> = []

    public init() {}

    /// Currently open intervals (provisional ends), in a stable order.
    public var openIntervals: [PresenceInterval] {
        Self.kindOrder.compactMap { open[$0]?.interval }
    }

    /// The open interval of one kind, if any.
    public func openInterval(of kind: PresenceKind) -> PresenceInterval? {
        open[kind]?.interval
    }

    /// Local identifier of the open interval of one kind, if any.
    public func localID(of kind: PresenceKind) -> UUID? {
        open[kind]?.localID
    }

    /// Feeds one sample of the machine state.
    public mutating func ingest(at now: Date, system: SystemSnapshot, settings: TrackerSettings) -> [PresenceEvent] {
        if idleFloor == nil { idleFloor = now }
        var events: [PresenceEvent] = []
        var touched: Set<PresenceKind> = []
        let inputAt = now.addingTimeInterval(-max(0, system.idleSeconds))

        // Missed wake notification: input after the sleep began proves the Mac is awake again.
        if let asleep = open[.asleep], inputAt.timeIntervalSince(asleep.interval.start) > Self.inputTolerance {
            appendClose(.asleep, at: inputAt, to: &events, touched: &touched)
            idleFloor = inputAt
            lastInputAt = nil
        }

        updateLock(at: now, system: system, events: &events, touched: &touched)
        // While asleep (e.g. a sample racing the sleep notification) nothing else is recorded.
        if open[.asleep] == nil {
            updateIdle(at: now, inputAt: inputAt, settings: settings, events: &events, touched: &touched)
            updateMeeting(at: now, system: system, events: &events, touched: &touched)
            updateBackgroundWork(at: now, system: system, events: &events, touched: &touched)
        }

        extendOpenIntervals(to: now, except: touched, events: &events)
        return events
    }

    /// Handles a lock/sleep notification at its exact time.
    public mutating func handle(_ event: PresenceSystemEvent, at date: Date) -> [PresenceEvent] {
        if idleFloor == nil { idleFloor = date }
        var events: [PresenceEvent] = []
        var touched: Set<PresenceKind> = []

        switch event {
        case .screenLocked:
            lastLockEventAt = date
            lockedByEvent = true
            if open[.locked] == nil {
                events.append(openInterval(.locked, start: date, end: date))
                touched.insert(.locked)
            }
        case .screenUnlocked:
            lastLockEventAt = date
            lockedByEvent = false
            lockedBySnapshot = false
            appendClose(.locked, at: date, to: &events, touched: &touched)
        case .willSleep:
            for kind in [PresenceKind.idle, .meeting, .backgroundWork] {
                appendClose(kind, at: date, to: &events, touched: &touched)
            }
            backgroundLabels = []
            lastInputAt = nil
            if open[.asleep] == nil {
                events.append(openInterval(.asleep, start: date, end: date))
                touched.insert(.asleep)
            }
        case .didWake:
            appendClose(.asleep, at: date, to: &events, touched: &touched)
            idleFloor = max(idleFloor ?? date, date)
            lastInputAt = nil
        }

        extendOpenIntervals(to: date, except: touched, events: &events)
        return events
    }

    /// Closes every open interval, e.g. on shutdown.
    public mutating func close(at date: Date) -> [PresenceEvent] {
        var events: [PresenceEvent] = []
        var touched: Set<PresenceKind> = []
        for kind in Self.kindOrder {
            appendClose(kind, at: date, to: &events, touched: &touched)
        }
        lockedByEvent = false
        lockedBySnapshot = false
        backgroundLabels = []
        lastInputAt = nil
        idleFloor = date
        return events
    }

    /// Stores the database ID of an open interval so that later events carry it.
    public mutating func assignDatabaseID(_ id: Int64, for localID: UUID) {
        for (kind, entry) in open where entry.localID == localID {
            open[kind]?.interval.id = id
        }
    }

    // MARK: - Kinds

    private mutating func updateLock(
        at now: Date, system: SystemSnapshot, events: inout [PresenceEvent], touched: inout Set<PresenceKind>
    ) {
        // A snapshot taken before the last lock/unlock notification is stale.
        if lastLockEventAt.map({ now >= $0 }) ?? true {
            lockedBySnapshot = system.screenLocked
        }
        let shouldBeLocked = lockedByEvent || lockedBySnapshot
        if shouldBeLocked, open[.locked] == nil {
            events.append(openInterval(.locked, start: now, end: now))
            touched.insert(.locked)
        } else if !shouldBeLocked, open[.locked] != nil {
            appendClose(.locked, at: now, to: &events, touched: &touched)
        }
    }

    private mutating func updateIdle(
        at now: Date, inputAt: Date, settings: TrackerSettings,
        events: inout [PresenceEvent], touched: inout Set<PresenceKind>
    ) {
        defer { lastInputAt = inputAt }
        if open[.idle] != nil, let previous = lastInputAt,
           inputAt.timeIntervalSince(previous) > Self.inputTolerance {
            // New input: the idle stretch ended at the moment of that input.
            let end = min(inputAt, now)
            appendClose(.idle, at: end, to: &events, touched: &touched)
            idleFloor = max(idleFloor ?? end, end)
        }
        let idleSeconds = now.timeIntervalSince(inputAt)
        if open[.idle] == nil, idleSeconds >= settings.idleRecordingThreshold {
            let start = min(max(inputAt, idleFloor ?? inputAt), now)
            events.append(openInterval(.idle, start: start, end: now))
            touched.insert(.idle)
        }
    }

    private mutating func updateMeeting(
        at now: Date, system: SystemSnapshot, events: inout [PresenceEvent], touched: inout Set<PresenceKind>
    ) {
        if system.isInMeeting {
            if open[.meeting] == nil {
                events.append(openInterval(.meeting, start: now, end: now))
                touched.insert(.meeting)
            }
        } else {
            appendClose(.meeting, at: now, to: &events, touched: &touched)
        }
    }

    private mutating func updateBackgroundWork(
        at now: Date, system: SystemSnapshot, events: inout [PresenceEvent], touched: inout Set<PresenceKind>
    ) {
        var labels: [String] = []
        for signal in system.backgroundWork {
            let label = signal.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if !label.isEmpty, !labels.contains(label) { labels.append(label) }
        }
        let labelSet = Set(labels)

        if open[.backgroundWork] != nil, labelSet != backgroundLabels {
            appendClose(.backgroundWork, at: now, to: &events, touched: &touched)
        }
        backgroundLabels = labelSet
        if !labels.isEmpty, open[.backgroundWork] == nil {
            events.append(openInterval(.backgroundWork, start: now, end: now, label: labels.joined(separator: ", ")))
            touched.insert(.backgroundWork)
        }
    }

    // MARK: - Helpers

    private mutating func openInterval(_ kind: PresenceKind, start: Date, end: Date, label: String? = nil) -> PresenceEvent {
        let interval = PresenceInterval(kind: kind, start: start, end: max(start, end), label: label)
        let localID = UUID()
        open[kind] = OpenInterval(interval: interval, localID: localID)
        return .opened(interval, localID: localID)
    }

    private mutating func appendClose(
        _ kind: PresenceKind, at date: Date, to events: inout [PresenceEvent], touched: inout Set<PresenceKind>
    ) {
        guard let entry = open.removeValue(forKey: kind) else { return }
        if kind == .backgroundWork { backgroundLabels = [] }
        let end = max(entry.interval.start, date)
        events.append(.closed(localID: entry.localID, id: entry.interval.id, end: end))
        touched.insert(kind)
    }

    private mutating func extendOpenIntervals(to date: Date, except touched: Set<PresenceKind>, events: inout [PresenceEvent]) {
        for kind in Self.kindOrder where !touched.contains(kind) {
            guard var entry = open[kind], date > entry.interval.end else { continue }
            entry.interval.end = date
            open[kind] = entry
            events.append(.updated(localID: entry.localID, id: entry.interval.id, end: date))
        }
    }
}
