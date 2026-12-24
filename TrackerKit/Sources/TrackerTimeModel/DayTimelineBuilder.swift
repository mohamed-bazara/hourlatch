import Foundation
import TrackerCore

/// Turns recorded segments and presence intervals into an honest day (docs/09, section 2).
///
/// The input is clipped to `[day.start, min(day.end, now)]`. All thresholds come from ``TrackerSettings``, so
/// changing a setting changes past days too. The algorithm:
///
/// Before that, short unassigned gaps inside the work on one project get its project (``fillingProjectGaps(_:)``).
///
/// **a) Elementary intervals.** The day is cut at every segment and presence boundary. Each piece gets a raw
/// label, by priority: meeting presence → `meeting`; asleep → `asleep`; locked → `locked`; idle that qualifies
/// as away → `away`; a segment with `stateOverride` → that state (fixed, no thresholds); a segment →
/// `distracting` (category productivity `.distracting`, regardless of scope), `personal` (scope personal, or
/// scope unknown with the "personal" category) or `work` (everything else); nothing → `offline`.
/// Overlapping segments: the one that started last wins.
/// An idle interval without background work is away as a *whole* (from the last input) if it lasts longer than
/// `idleAwayThreshold`. When a background-work interval overlaps it, its first `idleAwayThresholdWithBackgroundWork`
/// stay with the underlying segment (work while the agent runs) and only the rest is away. Otherwise the
/// underlying segment decides. Meeting time interrupts
/// idleness: idle intervals are split at meetings and each part is judged on its own, so a quiet minute right
/// after a call is not "away".
///
/// **b) Runs.** Adjacent pieces with the same raw label are merged (a distracting run may span YouTube and Spotify).
///
/// **c) Short runs.** Distracting runs `<= distractionThreshold` and private runs `<= personalThreshold` are
/// absorbed: they take the label of the previous run if that is an activity (not absence), otherwise the label
/// of the next non-absorbable run if that is an activity, otherwise the previous (or next) run's label. Then runs
/// are merged again. Absorbed time is attributed to the project of the surrounding work.
///
/// **d) Distraction.** A distracting run longer than `distractionToPauseThreshold` becomes `pause`, a shorter one
/// `distraction`.
///
/// **e) Work phase.** Work start = start of the first streak of adjacent work/meeting runs lasting at least
/// `workdayStartMinimumWork` (work interrupted only by absorbed short runs is one streak). Work end = end of the
/// last such streak lasting at least ``workEndMinimumRun``. Outside the work phase everything is `offDuty`
/// (Freizeit) – distraction, away, private time – except "no data" and sleep, which stay `offline`
/// (`TimeState.offline` is defined as "outside of a work phase"). Without qualifying work the whole day is
/// `offDuty` / `offline`.
///
/// **f) Absence inside the work phase.** Adjacent away/locked/asleep/offline runs form one absence group. The
/// group is `pause` if it lasts at least `awayToPauseThreshold`, or if its locked/asleep/offline part lasts at least
/// `lockToPauseThreshold`; otherwise `away`. (So the idle minutes before an auto-lock belong to the same pause.)
/// Private runs stay `personal`.
///
/// **g) Activity types.** Work on project P within `meetingPrepWindow` before a meeting with project P is
/// `meetingPrep`, after it `meetingFollowUp` (the nearer meeting wins). The meeting project is the dominant
/// project of the segments during the meeting; all meeting time counts for it with activity `meeting`.
///
/// **h/i) Output.** Runs with the same final state are merged into ``TimelineBlock``s; the ``DaySummary`` is
/// computed from blocks and pieces.
public struct DayTimelineBuilder: Sendable {
    public var settings: TrackerSettings
    /// Minimum length of the work/meeting streak that marks the end of the work day (a short glance at the
    /// editor late in the evening does not extend the work day).
    public var workEndMinimumRun: TimeInterval = 60
    /// The user's areas by ID (archived ones included): a segment's area decides work/private and
    /// distraction (docs/11); segments without a known area fall back to the category.
    public var areas: [Int64: Area]

    /// Names of the areas' catch-all projects ("Other"). They collect unrelated time, so they never mark
    /// meeting preparation or follow-up, and a real project beats them as the project of a meeting.
    var catchAllProjects: Set<String>

    public init(settings: TrackerSettings, areas: [Area] = [], projects: [Project] = []) {
        self.settings = settings
        catchAllProjects = Set(projects.filter(\.isCatchAll).map(\.name))
        var byID: [Int64: Area] = [:]
        for area in areas {
            if let id = area.id { byID[id] = area }
        }
        self.areas = byID
    }

    /// Evaluates one tracking day.
    ///
    /// - Parameters:
    ///   - day: The tracking day, usually from ``DayBoundary/interval(containing:boundaryHour:calendar:)``.
    ///   - segments: Segments overlapping the day (details are ignored).
    ///   - presence: Presence intervals overlapping the day. Idle intervals are judged by their full length,
    ///     so pass them unclipped.
    ///   - now: Current time; nothing after it is evaluated.
    public func build(day: DateInterval, segments: [ActivitySegment], presence: [PresenceInterval], now: Date) -> DayTimeline {
        let evaluatedUntil = max(day.start, min(day.end, now))
        guard evaluatedUntil > day.start else {
            return DayTimeline(day: day, evaluatedUntil: evaluatedUntil, blocks: [], summary: .empty)
        }
        let window = Span(start: day.start, end: evaluatedUntil)
        let segments = fillingProjectGaps(clippedSegments(segments, to: window))

        let pieces = elementaryPieces(window: window, segments: segments, presence: presence)   // a
        var absorbed = [Bool](repeating: false, count: pieces.count)
        let runs = absorbShortRuns(mergeRuns(pieces), absorbed: &absorbed)                     // b, c
        let phase = workPhase(runs)                                                             // e
        let states = finalStates(runs, phase: phase)                                            // d, e, f

        let evaluation = Evaluation(
            segments: segments, pieces: pieces, absorbed: absorbed, runs: runs, runStates: states, phase: phase
        )
        let (blocks, summary, areaSpans) = assemble(evaluation)                                 // g, h, i
        return DayTimeline(day: day, evaluatedUntil: evaluatedUntil, blocks: blocks, summary: summary, areaSpans: areaSpans)
    }

    /// Intermediate result of steps a–f.
    struct Evaluation {
        var segments: [ActivitySegment]
        var pieces: [Piece]
        var absorbed: [Bool]
        var runs: [Run]
        var runStates: [TimeState]
        /// Indices of the first and last run of the work phase.
        var phase: ClosedRange<Int>?
    }

    // MARK: - Input

    /// Segments clipped to the window, sorted by start (input order breaks ties), without details.
    func clippedSegments(_ segments: [ActivitySegment], to window: Span) -> [ActivitySegment] {
        segments.enumerated()
            .compactMap { index, segment -> (Int, ActivitySegment)? in
                guard let span = Span(start: segment.start, end: segment.end).clipped(to: window) else { return nil }
                var clipped = segment
                clipped.start = span.start
                clipped.end = span.end
                clipped.detail = nil
                return (index, clipped)
            }
            .sorted { lhs, rhs in
                lhs.1.start != rhs.1.start ? lhs.1.start < rhs.1.start : lhs.0 < rhs.0
            }
            .map(\.1)
    }

    // MARK: - a) Elementary intervals

    func elementaryPieces(window: Span, segments: [ActivitySegment], presence: [PresenceInterval]) -> [Piece] {
        func spans(_ kind: PresenceKind) -> [Span] {
            presence
                .filter { $0.kind == kind && $0.end > $0.start }
                .map { Span(start: $0.start, end: $0.end) }
                .sorted { $0.start < $1.start }
        }
        let meetings = spans(.meeting)
        let away = awaySpans(idle: spans(.idle), meetings: meetings, background: spans(.backgroundWork))
        // Presence layers in priority order.
        let layers = [meetings, spans(.asleep), spans(.locked), away].map { layer in
            layer.compactMap { $0.clipped(to: window) }
        }

        var cutSet: Set<Date> = [window.start, window.end]
        for segment in segments {
            cutSet.insert(segment.start)
            cutSet.insert(segment.end)
        }
        for span in layers.joined() {
            cutSet.insert(span.start)
            cutSet.insert(span.end)
        }
        let cuts = cutSet.sorted()
        let count = cuts.count - 1

        var segmentAt = [Int?](repeating: nil, count: count)
        for (index, segment) in segments.enumerated() {
            // Sorted by start, so a later (overlapping) segment overwrites an earlier one.
            for piece in Self.index(of: segment.start, in: cuts)..<Self.index(of: segment.end, in: cuts) {
                segmentAt[piece] = index
            }
        }
        let coverage: [[Bool]] = layers.map { layer in
            var delta = [Int](repeating: 0, count: count + 1)
            for span in layer {
                delta[Self.index(of: span.start, in: cuts)] += 1
                delta[Self.index(of: span.end, in: cuts)] -= 1
            }
            var active = 0
            var covered = [Bool](repeating: false, count: count)
            for piece in 0..<count {
                active += delta[piece]
                covered[piece] = active > 0
            }
            return covered
        }

        return (0..<count).map { piece in
            let label: RawLabel
            if coverage[0][piece] {
                label = .meeting
            } else if coverage[1][piece] {
                label = .asleep
            } else if coverage[2][piece] {
                label = .locked
            } else if coverage[3][piece] {
                label = .away
            } else if let segment = segmentAt[piece] {
                label = Self.label(for: segments[segment].classification, areas: areas)
            } else {
                label = .offline
            }
            return Piece(span: Span(start: cuts[piece], end: cuts[piece + 1]), label: label, segment: segmentAt[piece])
        }
    }

    /// Idle parts that count as away (see type documentation, step a). Without background work the whole
    /// part is away once it exceeds `idleAwayThreshold`; with background work the first
    /// `idleAwayThresholdWithBackgroundWork` stay work and only the rest is away (docs/09: "erst ab 7 min
    /// away, work before").
    func awaySpans(idle: [Span], meetings: [Span], background: [Span]) -> [Span] {
        var result: [Span] = []
        for interval in idle {
            for part in interval.subtracting(meetings) {
                if background.contains(where: { $0.overlaps(part) }) {
                    let threshold = settings.idleAwayThresholdWithBackgroundWork
                    if part.duration > threshold {
                        result.append(Span(start: part.start.addingTimeInterval(threshold), end: part.end))
                    }
                } else if part.duration > settings.idleAwayThreshold {
                    result.append(part)
                }
            }
        }
        return result
    }

    /// State of a classification on its own (no presence, no thresholds) – the same area-first rule as the
    /// timeline, for the live status in the menu bar.
    public static func state(for classification: Classification, areas: [Int64: Area]) -> TimeState {
        switch label(for: classification, areas: areas) {
        case .fixed(let state): state
        case .distracting: .distraction
        case .personal: .personal
        default: .work
        }
    }

    /// Raw label of a segment without presence information: from its area (kind and productivity) if known,
    /// else from the category and scope.
    static func label(for classification: Classification, areas: [Int64: Area] = [:]) -> RawLabel {
        if let override = classification.stateOverride { return .fixed(override) }
        if let area = classification.areaID.flatMap({ areas[$0] }) {
            if area.productivity == .distracting { return .distracting }
            return area.kind == .work ? .work : .personal
        }
        if classification.productivity == .distracting { return .distracting }
        switch classification.scope {
        case .work:
            return .work
        case .personal:
            return .personal
        case .unknown:
            return classification.categoryID == BuiltInCategory.personal.id ? .personal : .work
        }
    }

    /// Index of an exact cut in the sorted array.
    private static func index(of date: Date, in cuts: [Date]) -> Int {
        var low = 0
        var high = cuts.count - 1
        while low < high {
            let mid = (low + high) / 2
            if cuts[mid] < date { low = mid + 1 } else { high = mid }
        }
        return low
    }

    // MARK: - b) Runs

    func mergeRuns(_ pieces: [Piece]) -> [Run] {
        var runs: [Run] = []
        for (index, piece) in pieces.enumerated() {
            if let last = runs.last, last.label == piece.label {
                runs[runs.count - 1].span.end = piece.span.end
                runs[runs.count - 1].pieces = last.pieces.lowerBound..<(index + 1)
            } else {
                runs.append(Run(label: piece.label, span: piece.span, pieces: index..<(index + 1)))
            }
        }
        return runs
    }

    // MARK: - c) Short runs

    func absorbShortRuns(_ runs: [Run], absorbed: inout [Bool]) -> [Run] {
        let absorbable = runs.map(isAbsorbable)
        var output: [Run] = []
        for (index, original) in runs.enumerated() {
            var run = original
            if absorbable[index],
               let target = absorptionTarget(at: index, runs: runs, absorbable: absorbable, output: output),
               target != run.label {
                run.label = target
                for piece in run.pieces { absorbed[piece] = true }
            }
            if let last = output.last, last.label == run.label {
                output[output.count - 1].span.end = run.span.end
                output[output.count - 1].pieces = last.pieces.lowerBound..<run.pieces.upperBound
            } else {
                output.append(run)
            }
        }
        return output
    }

    private func isAbsorbable(_ run: Run) -> Bool {
        switch run.label {
        case .distracting: run.span.duration <= settings.distractionThreshold
        case .personal: run.span.duration <= settings.personalThreshold
        default: false
        }
    }

    private func absorptionTarget(at index: Int, runs: [Run], absorbable: [Bool], output: [Run]) -> RawLabel? {
        if let previous = output.last, previous.label.isActivity { return previous.label }
        var next = index + 1
        while next < runs.count, absorbable[next] { next += 1 }
        if next < runs.count, runs[next].label.isActivity { return runs[next].label }
        if let previous = output.last { return previous.label }
        return next < runs.count ? runs[next].label : nil
    }

    // MARK: - e) Work phase

    func workPhase(_ runs: [Run]) -> ClosedRange<Int>? {
        var streaks: [(runs: ClosedRange<Int>, duration: TimeInterval)] = []
        var index = 0
        while index < runs.count {
            guard runs[index].label.isWorkLike else {
                index += 1
                continue
            }
            var end = index
            var duration: TimeInterval = 0
            while end < runs.count, runs[end].label.isWorkLike {
                duration += runs[end].span.duration
                end += 1
            }
            streaks.append((index...(end - 1), duration))
            index = end
        }
        guard let first = streaks.firstIndex(where: { $0.duration >= settings.workdayStartMinimumWork }) else {
            return nil
        }
        let last = streaks[first...].lastIndex { $0.duration >= workEndMinimumRun } ?? first
        return streaks[first].runs.lowerBound...streaks[last].runs.upperBound
    }

    // MARK: - d, e, f) Final states

    func finalStates(_ runs: [Run], phase: ClosedRange<Int>?) -> [TimeState] {
        var states = [TimeState](repeating: .offDuty, count: runs.count)
        var index = 0
        while index < runs.count {
            let run = runs[index]
            guard let phase, phase.contains(index) else {
                states[index] = run.label.isOfflineOutsideWork ? .offline : .offDuty
                index += 1
                continue
            }
            switch run.label {
            case .work:
                states[index] = .work
            case .meeting:
                states[index] = .meeting
            case .personal:
                states[index] = .personal
            case .distracting:
                states[index] = run.span.duration > settings.distractionToPauseThreshold ? .pause : .distraction
            case .fixed(let state):
                states[index] = state
            case .away, .locked, .asleep, .offline:
                var end = index
                var total: TimeInterval = 0
                var lockLike: TimeInterval = 0
                while end <= phase.upperBound, runs[end].label.isAbsence {
                    total += runs[end].span.duration
                    if runs[end].label.isLockLike { lockLike += runs[end].span.duration }
                    end += 1
                }
                let isPause = total >= settings.awayToPauseThreshold || lockLike >= settings.lockToPauseThreshold
                for member in index..<end { states[member] = isPause ? .pause : .away }
                index = end
                continue
            }
            index += 1
        }
        return states
    }
}
