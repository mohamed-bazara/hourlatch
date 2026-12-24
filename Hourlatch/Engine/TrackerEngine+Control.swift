import Foundation
import TrackerClassification
import TrackerCore
import TrackerIntelligence
import TrackerStorage
import TrackerSystem
import TrackerTimeModel

// MARK: - Settings, projects, pause/resume, deleting data

extension TrackerEngine {
    // MARK: Settings

    /// Changes settings, saves them and rebuilds the classification pipeline. Thresholds of the time model
    /// apply retroactively, so today's timeline is rebuilt as well.
    func updateSettings(_ change: (inout TrackerSettings) -> Void) {
        var updated = settings
        change(&updated)
        guard updated != settings else { return }
        let previous = settings
        settings = updated
        do {
            try database.saveSettings(updated)
        } catch {
            report(error)
        }
        rebuildPipeline()
        if RetroactivePrivacyZones.gainedEntries(from: previous.privacyZones, to: updated.privacyZones) {
            applyAddedPrivacyZones(at: Date())
        }
        if previous.dayBoundaryHour != updated.dayBoundaryHour {
            trackingDay = DayBoundary.interval(containing: Date(), boundaryHour: updated.dayBoundaryHour)
            if dayChangeTask != nil { scheduleDayChangeRefresh() }
        }
        if !updated.llmEnabled {
            llmQueue.removeAll()
            diagnostics.llmQueueLength = 0
        }
        if previous.trackingEnabled != updated.trackingEnabled {
            trackingStateChanged()
        }
        refreshToday()
        refreshReview()
        updateStatus(observation: nil)
        dataVersion += 1
    }

    /// A privacy zone was added: what was captured for it before must go, too.
    /// - Recorded segments of the zone within the detail retention get the fixed zone classification; storage
    ///   then deletes their 24 h detail (title, URL, topic), and the review list no longer shows them.
    /// - Older segments of the zone lose their permanent topic.
    /// - The LLM cache is cleared (its keys are hashes that cannot be mapped back to sites), with the answers,
    ///   topics and window features kept in RAM; queued requests for the zone are dropped.
    /// The open segment is reclassified with the next sample (the pipeline was rebuilt), and an answer that is
    /// still being computed is discarded by `applyLLMResult`, which re-checks the zones.
    func applyAddedPrivacyZones(at now: Date) {
        let zones = settings.privacyZones
        var scrubbed = Set<Int64>()
        do {
            let recent = try database.segments(
                from: now.addingTimeInterval(-settings.detailRetention),
                to: .distantFuture,
                includeDetails: true
            )
            for change in RetroactivePrivacyZones.reclassifications(of: recent, zones: zones) {
                do {
                    try database.updateClassification(segmentID: change.segmentID, change.classification)
                    scrubbed.insert(change.segmentID)
                } catch let error as TrackerDatabaseError where error.kind == .notFound {
                    continue
                }
            }
        } catch {
            report(error)
        }
        do {
            // Permanent topics of older segments of the zone go, too.
            try database.clearTopics(in: zones)
        } catch {
            report(error)
        }
        do {
            try database.clearLLMCache()
        } catch {
            report(error)
        }

        llmResults.removeAll()
        llmTopics.removeAll()
        llmCacheMisses.removeAll()
        for item in llmQueue.items
        where zones.isPrivacyZone(item.payload.window) || RetroactivePrivacyZones.contains(item.payload.features, zones: zones) {
            llmQueue.remove(item.key)
        }
        diagnostics.llmQueueLength = llmQueue.count
        segmentFeatures = segmentFeatures.filter { id, entry in
            !scrubbed.contains(id) && !RetroactivePrivacyZones.contains(entry.features, zones: zones)
        }
        for (key, ids) in contextSegments {
            let remaining = ids.filter { !scrubbed.contains($0) }
            contextSegments[key] = remaining.isEmpty ? nil : remaining
        }
    }

    // MARK: Projects

    func setArchived(_ archived: Bool, for project: Project) {
        var changed = project
        changed.isArchived = archived
        guard changed != project else { return }
        do {
            try database.updateProject(changed)
        } catch {
            report(error)
        }
        reloadProjects()
    }

    /// Projects offered in pickers (not archived), sorted by name, the areas' "Other" last.
    var activeProjects: [Project] {
        projects.filter { !$0.isArchived }.sorted(by: Project.displayOrder)
    }

    /// The area's fixed project "Other".
    func catchAllProject(of area: Area) -> Project? {
        projects.first { $0.isCatchAll && $0.areaID == area.id }
    }

    /// Project name for the user: "Other" for catch-all projects and for time in an area without project.
    func projectDisplayName(_ name: String?, areaID: Int64?) -> String? {
        guard let name else { return areaID == nil ? nil : Project.catchAllName }
        let project = projects.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        return project?.displayName ?? name
    }

    // MARK: Rules

    func deleteRule(_ rule: ClassificationRule) {
        guard let id = rule.id else { return }
        do {
            try database.deleteRule(id: id)
        } catch {
            report(error)
        }
        reloadRules()
    }

    // MARK: Pause / resume

    /// Pauses recording for `duration` seconds, or until resumed (`nil`). Open segments are closed now.
    func pause(for duration: TimeInterval?) {
        let now = Date()
        if let duration {
            pausedUntil = now.addingTimeInterval(duration)
            do {
                try database.setDate(pausedUntil, forKey: StorageKey.pausedUntil)
            } catch {
                report(error)
            }
            endTracking(at: now)
            schedulePauseEnd()
        } else {
            clearTimedPause()
            updateSettings { $0.trackingEnabled = false }
        }
        updateStatus(observation: nil)
    }

    /// Ends any pause and starts recording again.
    func resume() {
        clearTimedPause()
        if !settings.trackingEnabled {
            updateSettings { $0.trackingEnabled = true }
        } else {
            trackingStateChanged()
        }
        updateStatus(observation: nil)
    }

    /// Starts or stops the sampling loop to match settings and pause.
    func trackingStateChanged() {
        let now = Date()
        if isTrackingAllowed(at: now) {
            if samplingTask == nil { beginTracking() }
        } else if samplingTask != nil {
            endTracking(at: now)
        }
    }

    /// Wakes up at the end of a timed pause (also after the Mac slept through it).
    func schedulePauseEnd() {
        pauseTimerTask?.cancel()
        guard let until = pausedUntil else { return }
        pauseTimerTask = Task { [weak self] in
            let delay = max(0, until.timeIntervalSinceNow)
            try? await Task.sleep(for: .seconds(delay), tolerance: .seconds(1))
            guard !Task.isCancelled, let self, self.pausedUntil == until else { return }
            self.resume()
        }
    }

    private func clearTimedPause() {
        pauseTimerTask?.cancel()
        pauseTimerTask = nil
        guard pausedUntil != nil else { return }
        pausedUntil = nil
        do {
            try database.setDate(nil, forKey: StorageKey.pausedUntil)
        } catch {
            report(error)
        }
    }

    // MARK: Deleting data

    /// Deletes all recorded data (segments, details, presence, projects, rules, LLM cache) and all backups.
    /// Settings are kept. Storage serializes this with backups: a backup that is still running finishes first
    /// and is deleted too (it waits at most for that backup).
    func deleteAllData() {
        let wasTracking = samplingTask != nil
        endTracking(at: Date())
        llmTask?.cancel()
        llmQueue.removeAll()
        do {
            try database.deleteAllDataAndBackups(in: backupDirectory)
        } catch {
            report(error)
        }
        resetRecordingState()
        reloadAreas()
        reloadProjects()
        reloadRules()
        diagnostics.lastBackupAt = nil
        diagnostics.lastBackupFile = nil
        if wasTracking { beginTracking() }
        refreshToday()
        refreshReview()
        dataVersion += 1
    }

    private func resetRecordingState() {
        segments = SegmentAccumulator()
        presence = PresenceAccumulator()
        recent = RecentContext()
        pendingGate.reset()
        segmentIDs = [:]
        presenceIDs = [:]
        unsavedSegments = [:]
        unsavedPresence = [:]
        openContext = nil
        manualOverride = nil
        contextSegments = [:]
        segmentFeatures = [:]
        recentLines = []
        llmResults = [:]
        llmTopics = [:]
        llmCacheMisses = []
        llmFailures = [:]
        featureCache.removeAll()
    }
}
