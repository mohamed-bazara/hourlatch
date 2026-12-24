import EventKit
import Foundation

/// A calendar event reduced to what the tracker needs. Kept in RAM only.
struct CalendarEventCandidate: Sendable, Equatable {
    enum Participation: Sendable, Equatable {
        case accepted
        case tentative
        case declined
        case pending
        /// No attendees, or we are the organizer.
        case ownEvent
        /// Attendees exist but none of them is us (e.g. a shared colleague's calendar).
        case notInvited
    }

    var title: String?
    var start: Date
    var end: Date
    var isAllDay: Bool
    var isCanceled: Bool
    var participation: Participation
}

/// Chooses the event happening right now. Pure, unit-tested.
enum CalendarEventPicker {
    /// The current non-all-day, not cancelled event that we accepted (or tentatively accepted, or own).
    /// Accepted beats tentative; then the most recently started; then the shortest.
    static func current(in candidates: [CalendarEventCandidate], at now: Date) -> CalendarEventCandidate? {
        let eligible = candidates.filter { event in
            !event.isAllDay && !event.isCanceled
                && event.start <= now && now < event.end
                && [.accepted, .tentative, .ownEvent].contains(event.participation)
        }
        return eligible.min { lhs, rhs in
            let lhsTentative = lhs.participation == .tentative
            let rhsTentative = rhs.participation == .tentative
            if lhsTentative != rhsTentative { return !lhsTentative }
            if lhs.start != rhs.start { return lhs.start > rhs.start }
            return lhs.end.timeIntervalSince(lhs.start) < rhs.end.timeIntervalSince(rhs.start)
        }
    }

    /// Title of the current event, trimmed, nil if empty.
    static func currentTitle(in candidates: [CalendarEventCandidate], at now: Date) -> String? {
        guard let title = current(in: candidates, at: now)?.title?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty
        else { return nil }
        return title
    }
}

/// Reads events around "now" from EventKit. Only used when calendar tracking is enabled and full
/// access was granted; never requests access itself. Not thread-safe: use it from one serial queue.
final class CalendarReader: @unchecked Sendable {
    private var store: EKEventStore?

    /// Events overlapping [now − 1 min, now + horizon]. Empty without full access.
    func candidates(around now: Date, horizon: TimeInterval = 120) -> [CalendarEventCandidate] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
            store = nil
            return []
        }
        let store = self.store ?? EKEventStore()
        self.store = store
        let predicate = store.predicateForEvents(
            withStart: now.addingTimeInterval(-60),
            end: now.addingTimeInterval(horizon),
            calendars: nil
        )
        return store.events(matching: predicate).map(Self.candidate(from:))
    }

    /// Drops the event store (frees memory when the calendar is disabled).
    func reset() {
        store = nil
    }

    private static func candidate(from event: EKEvent) -> CalendarEventCandidate {
        CalendarEventCandidate(
            title: event.title,
            start: event.startDate,
            end: event.endDate,
            isAllDay: event.isAllDay,
            isCanceled: event.status == .canceled,
            participation: participation(of: event)
        )
    }

    private static func participation(of event: EKEvent) -> CalendarEventCandidate.Participation {
        guard let attendees = event.attendees, !attendees.isEmpty else { return .ownEvent }
        if event.organizer?.isCurrentUser == true { return .ownEvent }
        guard let me = attendees.first(where: { $0.isCurrentUser }) else { return .notInvited }
        switch me.participantStatus {
        case .accepted, .delegated, .completed, .inProcess: return .accepted
        case .tentative: return .tentative
        case .declined: return .declined
        case .pending, .unknown: return .pending
        @unknown default: return .pending
        }
    }
}
