import Foundation
import TrackerClassification
import TrackerCore
import TrackerIntelligence
import TrackerStorage
import TrackerSystem
import TrackerTimeModel

// MARK: - Training ("Train") and learning from corrections

/// What the user assigns in "Train" or with "Belongs to…" in Today.
enum TrainingTarget: Equatable {
    /// Project of an area and optionally an activity. Without a project (a click on the area itself) it is always
    /// the area's "Other".
    case area(Area, project: Project?, activity: ActivityType?)
    /// One of the old verdicts ("Break", "Distraction", …).
    case verdict(ReviewVerdict)
}

/// The period the training inbox shows.
enum TrainingPeriod: String, CaseIterable, Identifiable {
    case today
    case thisWeek
    case lastWeek

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: "Today"
        case .thisWeek: "This Week"
        case .lastWeek: "Last Week"
        }
    }

    /// Used in the progress line: "87% of this week reliably assigned".
    var genitive: String {
        switch self {
        case .today: "of today"
        case .thisWeek: "of this week"
        case .lastWeek: "of last week"
        }
    }
}

extension TrackerEngine {
    /// The tracking-time range of a training period.
    func trainingRange(_ period: TrainingPeriod, now: Date = Date()) -> DateInterval {
        let boundaryHour = settings.dayBoundaryHour
        switch period {
        case .today:
            return dayInterval(offset: 0, now: now)
        case .thisWeek:
            return DayBoundary.week(containing: now, boundaryHour: boundaryHour)
        case .lastWeek:
            let thisWeek = DayBoundary.week(containing: now, boundaryHour: boundaryHour)
            return DayBoundary.week(containing: thisWeek.start.addingTimeInterval(-1), boundaryHour: boundaryHour)
        }
    }

    /// Reloads the training inbox: uncertain time of `trainingPeriod`, grouped by context (no details are read).
    func refreshReview(now: Date = Date()) {
        let range = trainingRange(trainingPeriod, now: now)
        do {
            // Short gaps inside the work on one project count as assigned, like in the day view: nothing to train.
            let segments = DayTimelineBuilder(settings: settings, areas: areas, projects: projects)
                .fillingProjectGaps(try database.segments(from: range.start, to: range.end))
            let summary = TrainingInbox.summary(of: segments, in: range)
            if summary != training {
                training = summary
            }
        } catch {
            report(error)
        }
    }

    /// One-click assignment: stores the corrected classification for all given segments (reviewed) and learns a
    /// rule from the longest one (folder / domain / app, never titles). Privacy-zone segments are never touched.
    /// Used by "Train" (all segments of a group) and by "Belongs to…" in Today (the segments of a block).
    ///
    /// Each segment is corrected from its own classification: only area, project, organization, scope (and the
    /// chosen activity) change, so a Mail segment inside a coding block keeps its own category and activity.
    /// Already reviewed segments of another context than the longest one are left alone.
    func assign(segmentIDs: [Int64], to target: TrainingTarget) {
        let now = Date()
        let detailsNotBefore = now.addingTimeInterval(-settings.detailRetention)
        let loaded: [ActivitySegment]
        do {
            loaded = try segmentIDs.compactMap { try database.segment(id: $0, includeDetails: true, detailsNotBefore: detailsNotBefore) }
                .filter { !$0.classification.isPrivacyZone }
        } catch {
            report(error)
            return
        }
        guard let representative = loaded.max(by: { $0.duration < $1.duration }) else { return }
        let representativeKey = TrainingInbox.key(for: representative)
        let segments = loaded.filter { !$0.reviewed || TrainingInbox.key(for: $0) == representativeKey }

        func correction(of base: Classification) -> Classification {
            var corrected: Classification
            switch target {
            case let .area(area, project, activity):
                corrected = RuleLearner.classification(assigning: area, project: project ?? catchAllProject(of: area),
                                                       activity: activity, base: base, settings: settings)
            case let .verdict(verdict):
                corrected = RuleLearner.classification(for: verdict, base: base, settings: settings)
            }
            // A nil topic keeps each segment's own permanent topic; the assignment never changes topics.
            corrected.topic = nil
            return corrected
        }

        // One write per distinct result (usually one or a few).
        var batches: [(classification: Classification, ids: [Int64])] = []
        var correctedByID: [Int64: Classification] = [:]
        for segment in segments {
            guard let id = segment.id else { continue }
            let corrected = correction(of: segment.classification)
            correctedByID[id] = corrected
            if let index = batches.firstIndex(where: { $0.classification == corrected }) {
                batches[index].ids.append(id)
            } else {
                batches.append((corrected, [id]))
            }
        }
        let ids = segments.compactMap(\.id)
        let corrected = representative.id.flatMap { correctedByID[$0] } ?? correction(of: representative.classification)

        do {
            for batch in batches {
                try database.applyReview(segmentIDs: batch.ids, classification: batch.classification)
            }
        } catch {
            report(error)
            return
        }

        // Keep late LLM answers and the rules from overwriting the correction.
        let assigned = Set(ids)
        for (key, contextIDs) in contextSegments {
            let remaining = contextIDs.filter { !assigned.contains($0) }
            contextSegments[key] = remaining.isEmpty ? nil : remaining
        }
        if let openID = currentSegmentID, let openCorrected = correctedByID[openID], let open = openContext {
            manualOverride = (open.key, openCorrected)
            openContext?.classification = openCorrected
        }

        let features = featuresForLearning(segmentIDs: ids, representative: representative, now: now)
        let learned = RuleLearner.rules(from: representative, features: features, corrected: corrected, now: now)
        do {
            for rule in learned {
                try database.upsertLearnedRule(rule)
            }
        } catch {
            report(error)
        }
        ensureProjectKnown(corrected.projectName)
        if !learned.isEmpty {
            reloadRules()
        }
        refreshReview(now: now)
        refreshToday(now: now)
        dataVersion += 1
    }

    /// "This belongs to…" in the menu bar: assigns the open context like "Train" does – manual override
    /// for the open segment, today's earlier segments of the context where they are still known in RAM (contexts
    /// awaiting the LLM), and a learned rule where possible.
    func assignCurrentContext(to target: TrainingTarget) {
        guard let open = openContext, !open.classification.isPrivacyZone, let openID = currentSegmentID,
              MenuBarGlance.isAssignable(bundleID: open.window.bundleID, ownBundleID: Self.ownBundleID)
        else { return }
        var ids = contextSegments[open.key] ?? []
        if !ids.contains(openID) { ids.append(openID) }
        assign(segmentIDs: ids, to: target)
        updateStatus(observation: nil)
    }

    /// Features of the corrected context: from RAM if the segment was recorded in this run, otherwise
    /// recomputed from the 24 h detail (without browser profile), otherwise nil (the learner then uses
    /// the long-term domain / bundle ID). Both follow the detail retention.
    private func featuresForLearning(segmentIDs: [Int64], representative: ActivitySegment, now: Date) -> ContextFeatures? {
        let cutoff = now.addingTimeInterval(-settings.detailRetention)
        if let id = representative.id, let remembered = segmentFeatures[id], remembered.at >= cutoff {
            return remembered.features
        }
        for id in segmentIDs.reversed() {
            if let remembered = segmentFeatures[id], remembered.at >= cutoff { return remembered.features }
        }
        guard let detail = representative.detail, detail.createdAt >= cutoff,
              detail.windowTitle != nil || detail.url != nil || detail.documentPath != nil
        else { return nil }
        let window = WindowSnapshot(
            bundleID: representative.bundleID,
            appName: representative.appName,
            pid: 0,
            windowTitle: detail.windowTitle,
            documentPath: detail.documentPath,
            url: detail.url
        )
        return extractor.features(for: window)
    }
}
