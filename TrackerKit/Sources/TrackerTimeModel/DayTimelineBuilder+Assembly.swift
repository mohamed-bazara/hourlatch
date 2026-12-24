import Foundation
import TrackerCore

// Steps g–i of the algorithm: activity types, blocks and the day summary.
extension DayTimelineBuilder {
    /// A meeting block with its project (for preparation / follow-up).
    private struct MeetingInfo {
        var span: Span
        var projectName: String?
        var organization: String?
        var areaID: Int64?
    }

    func assemble(_ evaluation: Evaluation) -> ([TimelineBlock], DaySummary, [AreaSpan]) {
        let pieces = evaluation.pieces
        var pieceStates = [TimeState](repeating: .offline, count: pieces.count)
        for (index, run) in evaluation.runs.enumerated() {
            for piece in run.pieces { pieceStates[piece] = evaluation.runStates[index] }
        }

        // h) Blocks = maximal ranges of pieces with the same final state.
        var blockRanges: [Range<Int>] = []
        for index in pieces.indices {
            if let last = blockRanges.last, pieceStates[last.lowerBound] == pieceStates[index] {
                blockRanges[blockRanges.count - 1] = last.lowerBound..<(index + 1)
            } else {
                blockRanges.append(index..<(index + 1))
            }
        }

        // g) Meetings and their projects.
        var meetings: [Int: MeetingInfo] = [:]
        for (block, range) in blockRanges.enumerated() where pieceStates[range.lowerBound] == .meeting {
            meetings[block] = meetingInfo(range: range, pieces: pieces, segments: evaluation.segments)
        }

        let cuts = activityCuts(meetings: meetings.values.sorted { $0.span.start < $1.span.start }, pieces: pieces)
        var slices = makeSlices(
            pieces: pieces, states: pieceStates, absorbed: evaluation.absorbed, blockRanges: blockRanges, cuts: cuts
        )
        attribute(&slices, segments: evaluation.segments, meetings: meetings)

        var blockSlices: [[Int]] = Array(repeating: [], count: blockRanges.count)
        for index in slices.indices { blockSlices[slices[index].block].append(index) }
        let blocks = blockSlices.enumerated().map { block, members in
            makeBlock(members.map { slices[$0] }, state: pieceStates[blockRanges[block].lowerBound], segments: evaluation.segments)
        }

        let runs = evaluation.runs
        let summary = makeSummary(
            blocks: blocks,
            slices: slices,
            segments: evaluation.segments,
            workStart: evaluation.phase.map { runs[$0.lowerBound].span.start },
            workEnd: evaluation.phase.map { runs[$0.upperBound].span.end }
        )
        return (blocks, summary, areaSpans(slices))
    }

    /// The area lane: active foreground and meeting slices, adjacent ones of the same area merged.
    private func areaSpans(_ slices: [Slice]) -> [AreaSpan] {
        struct Open {
            var span: AreaSpan
            var projects = Tally<String>()
            var activities = Tally<ActivityType>()
            var states = Tally<TimeState>()
        }
        var result: [AreaSpan] = []
        var current: Open?
        func close() {
            guard var open = current else { return }
            open.span.projectName = open.projects.dominant
            open.span.activity = open.activities.dominant
            open.span.state = open.states.dominant ?? open.span.state
            result.append(open.span)
            current = nil
        }
        for slice in slices {
            let duration = slice.span.duration
            guard duration > 0, slice.isActiveForeground || slice.state == .meeting else {
                close()
                continue
            }
            if let open = current, open.span.areaID == slice.areaID, open.span.end == slice.span.start {
                current?.span.end = slice.span.end
            } else {
                close()
                current = Open(span: AreaSpan(start: slice.span.start, end: slice.span.end, areaID: slice.areaID, state: slice.state))
            }
            if let project = slice.projectName { current?.projects.add(project, duration) }
            if let activity = slice.activityType { current?.activities.add(activity, duration) }
            current?.states.add(slice.state, duration)
        }
        close()
        return result
    }

    // MARK: - g) Activity types

    private func meetingInfo(range: Range<Int>, pieces: [Piece], segments: [ActivitySegment]) -> MeetingInfo {
        var projects = Tally<String>()
        var organizations: [String: Tally<String>] = [:]
        var areas: [String?: Tally<Int64>] = [:]
        var allAreas = Tally<Int64>()
        for piece in pieces[range] {
            guard let index = piece.segment else { continue }
            let name = segments[index].classification.projectName
            if let area = segments[index].classification.areaID {
                areas[name, default: Tally()].add(area, piece.span.duration)
                allAreas.add(area, piece.span.duration)
            }
            guard let name else { continue }
            projects.add(name, piece.span.duration)
            if let organization = segments[index].classification.organization {
                organizations[name, default: Tally()].add(organization, piece.span.duration)
            }
        }
        let project = projects.dominant(excluding: catchAllProjects) ?? projects.dominant
        return MeetingInfo(
            span: Span(start: pieces[range.lowerBound].span.start, end: pieces[range.upperBound - 1].span.end),
            projectName: project,
            organization: project.flatMap { organizations[$0]?.dominant },
            // The area of the meeting's project time, else of any meeting time.
            areaID: areas[project]?.dominant ?? allAreas.dominant
        )
    }

    /// Times at which pieces are split so that each slice lies entirely inside or outside every
    /// preparation / follow-up zone, and on one side of the midpoint between two meetings of a project.
    private func activityCuts(meetings: [MeetingInfo], pieces: [Piece]) -> [Date] {
        guard let first = pieces.first, let last = pieces.last else { return [] }
        let window = Span(start: first.span.start, end: last.span.end)
        let zone = settings.meetingPrepWindow
        var cuts: Set<Date> = []
        var previousEnd: [String: Date] = [:]
        for meeting in meetings {
            guard let project = meeting.projectName, !catchAllProjects.contains(project) else { continue }
            cuts.insert(meeting.span.start.addingTimeInterval(-zone))
            cuts.insert(meeting.span.end.addingTimeInterval(zone))
            if let end = previousEnd[project], meeting.span.start.timeIntervalSince(end) < 2 * zone {
                cuts.insert(end.addingTimeInterval(meeting.span.start.timeIntervalSince(end) / 2))
            }
            previousEnd[project] = meeting.span.end
        }
        return cuts.filter { $0 > window.start && $0 < window.end }.sorted()
    }

    private func makeSlices(
        pieces: [Piece], states: [TimeState], absorbed: [Bool], blockRanges: [Range<Int>], cuts: [Date]
    ) -> [Slice] {
        var slices: [Slice] = []
        slices.reserveCapacity(pieces.count + cuts.count)
        var nextCut = 0
        for (block, range) in blockRanges.enumerated() {
            for index in range {
                let piece = pieces[index]
                var start = piece.span.start
                while nextCut < cuts.count, cuts[nextCut] <= start { nextCut += 1 }
                var boundaries: [Date] = []
                var cut = nextCut
                while cut < cuts.count, cuts[cut] < piece.span.end {
                    boundaries.append(cuts[cut])
                    cut += 1
                }
                boundaries.append(piece.span.end)
                for end in boundaries {
                    slices.append(Slice(
                        span: Span(start: start, end: end),
                        state: states[index],
                        rawLabel: piece.label,
                        segment: piece.segment,
                        absorbed: absorbed[index],
                        block: block
                    ))
                    start = end
                }
            }
        }
        return slices
    }

    /// Sets project, organization and activity type of every slice.
    private func attribute(_ slices: inout [Slice], segments: [ActivitySegment], meetings: [Int: MeetingInfo]) {
        // Own segment, or the meeting's project for meeting time.
        for index in slices.indices {
            if slices[index].state == .meeting {
                let meeting = meetings[slices[index].block]
                slices[index].projectName = meeting?.projectName
                slices[index].organization = meeting?.organization
                slices[index].activityType = .meeting
                slices[index].areaID = meeting?.areaID ?? slices[index].segment.flatMap { segments[$0].classification.areaID }
            } else if let segment = slices[index].segment {
                let classification = segments[segment].classification
                slices[index].projectName = classification.projectName
                slices[index].organization = classification.organization
                slices[index].activityType = classification.activityType
                slices[index].areaID = classification.areaID
            }
        }

        // Absorbed short runs count for the surrounding work: nearest earlier source in the block, else later.
        func isSource(_ slice: Slice) -> Bool { !slice.absorbed && slice.segment != nil }
        var previousSource = [Int?](repeating: nil, count: slices.count)
        var nextSource = [Int?](repeating: nil, count: slices.count)
        var current: Int?
        for index in slices.indices {
            if index > 0, slices[index].block != slices[index - 1].block { current = nil }
            previousSource[index] = current
            if isSource(slices[index]) { current = index }
        }
        current = nil
        for index in slices.indices.reversed() {
            if index < slices.count - 1, slices[index].block != slices[index + 1].block { current = nil }
            nextSource[index] = current
            if isSource(slices[index]) { current = index }
        }
        for index in slices.indices where slices[index].absorbed && slices[index].state != .meeting {
            guard let source = previousSource[index] ?? nextSource[index] else { continue }
            slices[index].projectName = slices[source].projectName
            slices[index].organization = slices[source].organization
            slices[index].activityType = slices[source].activityType
            slices[index].areaID = slices[source].areaID
        }

        // Preparation / follow-up: work on the meeting's project close to the meeting.
        var meetingsByProject: [String: [Span]] = [:]
        for meeting in meetings.values {
            if let project = meeting.projectName, !catchAllProjects.contains(project) { meetingsByProject[project, default: []].append(meeting.span) }
        }
        guard !meetingsByProject.isEmpty else { return }
        let zone = settings.meetingPrepWindow
        for index in slices.indices where slices[index].state == .work {
            guard let project = slices[index].projectName, let spans = meetingsByProject[project] else { continue }
            let midpoint = slices[index].span.start.addingTimeInterval(slices[index].span.duration / 2)
            var best: (distance: TimeInterval, type: ActivityType)?
            for meeting in spans {
                let untilMeeting = meeting.start.timeIntervalSince(midpoint)
                if untilMeeting > 0, untilMeeting <= zone, untilMeeting < (best?.distance ?? .infinity) {
                    best = (untilMeeting, .meetingPrep)
                }
                let sinceMeeting = midpoint.timeIntervalSince(meeting.end)
                if sinceMeeting > 0, sinceMeeting <= zone, sinceMeeting < (best?.distance ?? .infinity) {
                    best = (sinceMeeting, .meetingFollowUp)
                }
            }
            if let best { slices[index].activityType = best.type }
        }
    }

    // MARK: - h) Blocks

    private func makeBlock(_ slices: [Slice], state: TimeState, segments: [ActivitySegment]) -> TimelineBlock {
        var apps = Tally<String>()
        var appNames: [String: String] = [:]
        var categories = Tally<String>()
        var projects = Tally<String>()
        var activities = Tally<ActivityType>()
        var areas = Tally<Int64?>()
        var segmentIDs: [Int64] = []
        var seenIDs: Set<Int64> = []
        var sources: [SourceKey: TimeInterval] = [:]
        var sourceOrder: [SourceKey] = []

        for slice in slices {
            let duration = slice.span.duration
            if let index = slice.segment {
                let segment = segments[index]
                let key = SourceKey(bundleID: segment.bundleID, domain: segment.domain)
                if sources[key] == nil { sourceOrder.append(key) }
                sources[key, default: 0] += duration
                apps.add(segment.bundleID, duration)
                if appNames[segment.bundleID] == nil { appNames[segment.bundleID] = segment.appName }
                categories.add(segment.classification.categoryID, duration)
                if let id = segment.id, seenIDs.insert(id).inserted { segmentIDs.append(id) }
            }
            if let project = slice.projectName { projects.add(project, duration) }
            if let activity = slice.activityType { activities.add(activity, duration) }
            if slice.isActiveForeground || slice.state == .meeting { areas.add(slice.areaID, duration) }
        }

        let bundleID = apps.dominant
        var domains = Tally<String>()
        var organizations = Tally<String>()
        let projectName = projects.dominant
        for slice in slices {
            if let index = slice.segment, segments[index].bundleID == bundleID, let domain = segments[index].domain {
                domains.add(domain, slice.span.duration)
            }
            if let organization = slice.organization, projectName == nil || slice.projectName == projectName {
                organizations.add(organization, slice.span.duration)
            }
        }

        return TimelineBlock(
            start: slices.first?.span.start ?? .distantPast,
            end: slices.last?.span.end ?? .distantPast,
            state: state,
            appName: bundleID.flatMap { appNames[$0] },
            bundleID: bundleID,
            domain: domains.dominant,
            categoryID: categories.dominant,
            projectName: projectName,
            organization: organizations.dominant,
            activityType: state == .meeting ? .meeting : activities.dominant,
            areaID: areas.dominant ?? nil,
            segmentIDs: segmentIDs,
            sources: sourceOrder
                .enumerated()
                .sorted { lhs, rhs in
                    let left = sources[lhs.element] ?? 0
                    let right = sources[rhs.element] ?? 0
                    return left != right ? left > right : lhs.offset < rhs.offset
                }
                .map { _, key in
                    BlockSource(
                        bundleID: key.bundleID, appName: appNames[key.bundleID] ?? key.bundleID,
                        domain: key.domain, time: sources[key] ?? 0
                    )
                }
        )
    }

    private struct SourceKey: Hashable {
        var bundleID: String
        var domain: String?
    }

    // MARK: - i) Summary

    private func makeSummary(
        blocks: [TimelineBlock], slices: [Slice], segments: [ActivitySegment], workStart: Date?, workEnd: Date?
    ) -> DaySummary {
        var summary = DaySummary(
            computerFirstActive: segments.first?.start,
            computerLastActive: segments.map(\.end).max(),
            workStart: workStart,
            workEnd: workEnd
        )

        for block in blocks {
            summary.durations[block.state, default: 0] += block.duration
            switch block.state {
            case .distraction:
                summary.distractionCount += 1
                summary.distractionTime += block.duration
            case .pause:
                summary.pauseCount += 1
                summary.pauseTime += block.duration
            case .away:
                summary.awayCount += 1
                summary.awayTime += block.duration
            case .meeting:
                summary.meetingCount += 1
            case .work:
                summary.longestFocus = max(summary.longestFocus, block.duration)
            case .personal, .offDuty, .offline:
                break
            }
        }
        summary.totalWork = summary.duration(of: .work) + summary.duration(of: .meeting)

        var totals = TotalsAccumulator()
        var previousWorkApp: String?
        for slice in slices {
            let duration = slice.span.duration
            let segment = slice.segment.map { segments[$0] }

            if slice.state == .work, let bundleID = segment?.bundleID {
                if let previousWorkApp, previousWorkApp != bundleID { summary.contextSwitches += 1 }
                previousWorkApp = bundleID
            } else if slice.state != .work {
                previousWorkApp = nil
            }

            if slice.state == .work || slice.state == .meeting {
                totals.addProjectTime(
                    project: slice.projectName,
                    organization: slice.organization,
                    activity: slice.activityType ?? (slice.state == .meeting ? .meeting : .other),
                    duration: duration
                )
            }
            if slice.isActiveForeground || slice.state == .meeting {
                let classification = segment?.classification
                // Absorbed into unassigned time: "Other" of the segment's own area must not pull it back there.
                let ownProject = classification?.projectName.flatMap { catchAllProjects.contains($0) ? nil : $0 }
                totals.addAllocation(TimeAllocation(
                    // The slice's area: absorbed time counts for its neighbour, meeting time for the meeting.
                    areaID: slice.areaID,
                    projectName: slice.projectName ?? ownProject,
                    activity: slice.activityType ?? classification?.activityType ?? (slice.state == .meeting ? .meeting : .other),
                    topic: classification?.topic,
                    time: duration
                ))
            }
            if slice.isActiveForeground, let segment {
                totals.addForeground(
                    bundleID: segment.bundleID,
                    appName: segment.appName,
                    domain: segment.domain,
                    categoryID: segment.classification.categoryID,
                    duration: duration
                )
            }
        }
        summary.projectTotals = totals.projectTotals
        summary.categoryTotals = totals.categories
        summary.appTotals = totals.appTotals
        summary.domainTotals = totals.domainTotals
        summary.allocations = totals.allocations
        return summary
    }
}
