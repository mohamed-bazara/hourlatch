import Foundation
import TrackerClassification
import TrackerCore
import TrackerIntelligence
import TrackerStorage
import TrackerSystem
import TrackerTimeModel

// MARK: - Accumulator events → database

extension TrackerEngine {
    /// Upper bounds for the RAM maps (a long day has a few hundred segments).
    static let maxSegmentsPerContext = 500
    static let maxRememberedFeatures = 3000
    static let recentLineCount = 5
    /// Upper bound for rows kept for a retry while inserts fail.
    static let maxUnsavedRows = 100

    /// Persists segment events: insert on start (mapping the local ID to the database ID), move the end on
    /// extend/close, store a new classification on reclassify. Every sample updates the open segment, so a
    /// crash loses at most one sample. A failed insert (disk full, I/O error) is retried with the segment's
    /// next event, so the segment is not lost once the error clears.
    func apply(_ events: [SegmentEvent], context: OpenContext?) {
        retryClosedUnsavedSegments()
        for event in events {
            do {
                switch event {
                case .started(let segment, let localID):
                    do {
                        try insertSegment(segment, localID: localID, context: context)
                    } catch {
                        keepUnsaved(UnsavedSegment(segment: segment, context: context), for: localID)
                        throw error
                    }
                case .extended(let localID, let id, let end):
                    if let id = id ?? segmentIDs[localID] {
                        try database.updateSegmentEnd(id: id, end: end)
                    } else {
                        try retryUnsavedSegment(localID) { $0.segment.end = max($0.segment.start, end) }
                    }
                case .closed(let localID, let id, let end):
                    if let id = id ?? segmentIDs[localID] {
                        segmentIDs[localID] = nil
                        try database.updateSegmentEnd(id: id, end: end)
                    } else {
                        try retryUnsavedSegment(localID) { unsaved in
                            unsaved.segment.end = max(unsaved.segment.start, end)
                            unsaved.isClosed = true
                        }
                    }
                case .reclassified(let localID, let id, let classification):
                    if let id = id ?? segmentIDs[localID] {
                        try database.updateClassification(segmentID: id, classification)
                    } else {
                        try retryUnsavedSegment(localID) { $0.segment.classification = classification }
                    }
                    ensureProjectKnown(classification.projectName)
                }
            } catch {
                report(error)
            }
        }
    }

    /// Persists presence events (idle, locked, asleep, meeting, background work). Failed inserts are retried
    /// like segments.
    func applyPresence(_ events: [PresenceEvent]) {
        retryClosedUnsavedPresence()
        for event in events {
            do {
                switch event {
                case .opened(let interval, let localID):
                    do {
                        try insertPresence(interval, localID: localID)
                    } catch {
                        keepUnsaved(UnsavedPresence(interval: interval), for: localID)
                        throw error
                    }
                case .updated(let localID, let id, let end):
                    if let id = id ?? presenceIDs[localID] {
                        try database.updatePresenceEnd(id: id, end: end)
                    } else {
                        try retryUnsavedPresence(localID) { $0.interval.end = max($0.interval.start, end) }
                    }
                case .closed(let localID, let id, let end):
                    if let id = id ?? presenceIDs[localID] {
                        presenceIDs[localID] = nil
                        try database.updatePresenceEnd(id: id, end: end)
                    } else {
                        try retryUnsavedPresence(localID) { unsaved in
                            unsaved.interval.end = max(unsaved.interval.start, end)
                            unsaved.isClosed = true
                        }
                    }
                }
            } catch {
                report(error)
            }
        }
    }

    // MARK: Inserts and retries

    private func insertSegment(_ segment: ActivitySegment, localID: UUID, context: OpenContext?) throws {
        let id = try database.insertSegment(segment)
        segmentIDs[localID] = id
        segments.assignDatabaseID(id, for: localID)
        sampling.segmentsStarted += 1
        if let context {
            noteNewSegment(id: id, context: context, start: segment.start)
        }
    }

    /// Applies `change` to a segment whose insert failed and tries the insert again (with the current end and
    /// classification). Does nothing for segments that were inserted.
    private func retryUnsavedSegment(_ localID: UUID, change: (inout UnsavedSegment) -> Void) throws {
        guard var unsaved = unsavedSegments[localID] else { return }
        change(&unsaved)
        unsavedSegments[localID] = unsaved
        try insertSegment(unsaved.segment, localID: localID, context: unsaved.context)
        unsavedSegments[localID] = nil
        if unsaved.isClosed { segmentIDs[localID] = nil }
    }

    /// Closed segments get no further events: retry them with every sample until the insert works.
    private func retryClosedUnsavedSegments() {
        for (localID, unsaved) in unsavedSegments where unsaved.isClosed {
            do {
                try retryUnsavedSegment(localID) { _ in }
            } catch {
                report(error)
                return
            }
        }
    }

    private func keepUnsaved(_ unsaved: UnsavedSegment, for localID: UUID) {
        if unsavedSegments.count >= Self.maxUnsavedRows,
           let oldest = unsavedSegments.min(by: { $0.value.segment.start < $1.value.segment.start })?.key {
            unsavedSegments[oldest] = nil
        }
        unsavedSegments[localID] = unsaved
    }

    private func insertPresence(_ interval: PresenceInterval, localID: UUID) throws {
        let id = try database.insertPresence(interval)
        presenceIDs[localID] = id
        presence.assignDatabaseID(id, for: localID)
    }

    private func retryUnsavedPresence(_ localID: UUID, change: (inout UnsavedPresence) -> Void) throws {
        guard var unsaved = unsavedPresence[localID] else { return }
        change(&unsaved)
        unsavedPresence[localID] = unsaved
        try insertPresence(unsaved.interval, localID: localID)
        unsavedPresence[localID] = nil
        if unsaved.isClosed { presenceIDs[localID] = nil }
    }

    private func retryClosedUnsavedPresence() {
        for (localID, unsaved) in unsavedPresence where unsaved.isClosed {
            do {
                try retryUnsavedPresence(localID) { _ in }
            } catch {
                report(error)
                return
            }
        }
    }

    private func keepUnsaved(_ unsaved: UnsavedPresence, for localID: UUID) {
        if unsavedPresence.count >= Self.maxUnsavedRows,
           let oldest = unsavedPresence.min(by: { $0.value.interval.start < $1.value.interval.start })?.key {
            unsavedPresence[oldest] = nil
        }
        unsavedPresence[localID] = unsaved
    }

    // MARK: Bookkeeping

    /// Bookkeeping for a newly inserted segment: rule hit counts (once per segment), context map for late
    /// LLM answers, features for learning, recent context.
    private func noteNewSegment(id: Int64, context: OpenContext, start: Date) {
        if !context.ruleMatchedIDs.isEmpty {
            do {
                try database.incrementRuleHits(ids: context.ruleMatchedIDs)
            } catch {
                report(error)
            }
        }
        if mayStoreDetails(window: context.window, features: context.features, classification: context.classification) {
            rememberFeatures(context.features, for: id, at: start)
        }
        trackForLLM(segmentID: id, context: context)
        recent.note(features: context.features, classification: context.classification, at: start)
        appendRecentLine(context)
        ensureProjectKnown(context.classification.projectName)
        // A new segment needs its own detail row.
        if openContext?.key == context.key {
            openContext?.writtenDetail = nil
        }
    }

    /// Keeps `contextSegments` to the segments a late LLM answer may rewrite: those of contexts the rules left
    /// unclear (`shouldAskLLM`) and whose details may be kept. A segment classified by a rule (e.g. one learned
    /// from a review while the request was still queued) is removed, so the answer cannot overwrite it.
    func trackForLLM(segmentID id: Int64, context: OpenContext) {
        var ids = contextSegments[context.key, default: []]
        ids.removeAll { $0 == id }
        if context.shouldAskLLM,
           mayStoreDetails(window: context.window, features: context.features, classification: context.classification) {
            ids.append(id)
            if ids.count > Self.maxSegmentsPerContext { ids.removeFirst(ids.count - Self.maxSegmentsPerContext) }
        }
        contextSegments[context.key] = ids.isEmpty ? nil : ids
    }

    private func rememberFeatures(_ features: ContextFeatures, for id: Int64, at date: Date) {
        segmentFeatures[id] = (features, date)
        guard segmentFeatures.count > Self.maxRememberedFeatures else { return }
        let oldest = segmentFeatures.sorted { $0.value.at < $1.value.at }.prefix(segmentFeatures.count - Self.maxRememberedFeatures)
        for (key, _) in oldest { segmentFeatures[key] = nil }
    }

    /// RAM copies of features contain titles: drop them with the 24 h details.
    func pruneSegmentFeatures(olderThan date: Date) {
        segmentFeatures = segmentFeatures.filter { $0.value.at >= date }
    }

    /// Storage creates a project for a new project name; the pipeline needs to know it.
    func ensureProjectKnown(_ name: String?) {
        guard let name, !name.isEmpty else { return }
        let known = projects.contains { $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        if !known {
            reloadProjects()
        }
    }

    /// One content-free line per context ("Code · Programmieren → acme") as LLM context.
    private func appendRecentLine(_ context: OpenContext) {
        var line = context.window.appName
        if let domain = context.features.domain { line += " (\(domain))" }
        line += " · " + TimeModelLabels.categoryName(context.classification.categoryID)
        if let project = context.classification.projectName { line += " → \(project)" }
        if recentLines.first == line { return }
        recentLines.insert(line, at: 0)
        if recentLines.count > Self.recentLineCount { recentLines.removeLast(recentLines.count - Self.recentLineCount) }
    }
}
