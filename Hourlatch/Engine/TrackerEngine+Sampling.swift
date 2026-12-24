import Foundation
import TrackerClassification
import TrackerCore
import TrackerIntelligence
import TrackerStorage
import TrackerSystem
import TrackerTimeModel

// MARK: - Sampling loop, classification of the frontmost window, system events

extension TrackerEngine {
    /// Samples every `settings.sampleInterval` seconds. The sleep has a tolerance so the system can
    /// coalesce wake-ups; the time model does not depend on exact sample times.
    func startSamplingLoop() {
        samplingTask?.cancel()
        samplingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let interval = self?.sampleAndNextInterval() else { return }
                try? await Task.sleep(for: .seconds(interval), tolerance: .seconds(min(1, interval * 0.2)))
            }
        }
    }

    private func sampleAndNextInterval() -> TimeInterval {
        tick()
        return max(1, settings.sampleInterval)
    }

    /// An extra sample shortly after an app switch or unlock, so segment boundaries are accurate
    /// (and a browser URL has had a moment to be fetched).
    func scheduleQuickTick() {
        guard samplingTask != nil else { return }
        quickTickTask?.cancel()
        quickTickTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, let self else { return }
            if let last = self.lastTickAt, Date().timeIntervalSince(last) < 1 { return }
            self.tick()
        }
    }

    /// One sample: presence, frontmost window → segment, LLM escalation, menu bar status.
    func tick(now: Date = Date()) {
        guard isTrackingAllowed(at: now), !isAsleep else { return }
        let errorsBefore = reportedErrorCount
        defer {
            if reportedErrorCount == errorsBefore { clearStaleError(at: now) }
        }
        lastTickAt = now
        sampling.samples += 1
        sampling.lastSampleAt = now
        rollOverDayIfNeeded(now: now)
        checkLLMAvailability(force: false)

        let observation = observe(at: now)
        applyPresence(presence.ingest(at: now, system: observation.system, settings: settings))
        noteBackgroundWork(observation.system, at: now)
        lastSystem = observation.system
        // Only in RAM: matched against the projects' calendar keywords while in a meeting.
        recent.calendarEventTitle = observation.system.currentCalendarEventTitle

        if let window = observation.window, MenuBarGlance.continuesOpenSegment(
            frontmostBundleID: window.bundleID, ownBundleID: Self.ownBundleID, panelOpen: menuBarPanelOpen
        ) {
            // The menu bar panel activated the tracker: keep what the user was working in (see `MenuBarGlance`).
            if segments.currentSegment != nil { continueOpenSegment(at: now) }
        } else if let window = observation.window {
            record(window, at: now)
            // The code project counts as used until the last sample in front, not just at the segment start.
            if let open = openContext, open.window.bundleID == window.bundleID {
                recent.note(features: open.features, classification: open.classification, at: now)
            }
        } else {
            closeOpenSegment(at: now)
        }
        refreshAccessibilityStatusIfMissing(at: now)
        considerEscalation(at: now)
        updateStatus(observation: observation)
        refreshTodayForMenuBarIfDue(now: now)
    }

    /// One observation of the frontmost window and the machine state.
    func observe(at now: Date) -> Observation {
        observationSource?(now) ?? monitor.observe(now: now)
    }

    // MARK: Window → segment

    /// Handles the "URL still pending" situation before the window is recorded (see `PendingContentGate`).
    private func record(_ window: WindowSnapshot, at now: Date) {
        let decision = pendingGate.evaluate(
            window: window,
            at: now,
            openSegmentBundleID: segments.currentSegment?.bundleID
        )
        // Held samples of an app were dropped (another app came first): their seconds stay with the open
        // segment. Held samples never reached the accumulator, so extend it first – otherwise its gap check
        // could close the segment early and leave a hole ("Abwesend") before the new app.
        if let droppedAt = pendingGate.droppedHoldAt, droppedAt < now, openContext != nil, segments.currentSegment != nil {
            continueOpenSegment(at: droppedAt)
        }
        switch decision {
        case .hold:
            return
        case .continueOpenSegment:
            guard openContext != nil else {
                ingest(window, at: now)
                return
            }
            // The URL of the new tab is not known yet: the open segment just continues.
            continueOpenSegment(at: now)
        case .use(let replayFrom):
            if let replayFrom, replayFrom < now {
                // The app came to the front at `replayFrom`; its URL arrived only now.
                ingest(window, at: replayFrom)
            }
            ingest(window, at: now)
        }
    }

    /// Feeds the open context (unchanged) to the accumulator at `time`.
    private func continueOpenSegment(at time: Date) {
        guard let open = openContext else { return }
        let events = segments.ingest(
            at: time,
            context: open.key,
            bundleID: open.window.bundleID,
            appName: open.window.appName,
            domain: open.features.domain,
            classification: open.classification,
            sampleInterval: settings.sampleInterval
        )
        apply(events, context: open)
    }

    /// Classifies the window (cached per context) and feeds the segment accumulator.
    private func ingest(_ window: WindowSnapshot, at time: Date) {
        let extractor = self.extractor
        let features = featureCache.features(for: window) { extractor.features(for: $0) }
        let key = features.contextKey
        let calendarTitle = recent.calendarEventTitle

        // Back-to-back meetings in the same window ("Zoom Meeting"): the next calendar event gets its own
        // segment, classified with its own event. An event that just ended (overrun) changes nothing.
        if let open = openContext, open.key == key, open.isMeeting, segments.currentSegment != nil,
           let previous = open.calendarEventTitle, let calendarTitle, calendarTitle != previous {
            apply(segments.close(at: time), context: nil)
            openContext = nil
            manualOverride = nil
        }

        var context: OpenContext
        if var open = openContext, open.key == key, segments.currentSegment != nil {
            open.window = window
            open.features = features
            // Joined a meeting before its calendar event started: the event now decides the whole segment.
            let calendarStarted = open.isMeeting && open.calendarEventTitle == nil && calendarTitle != nil
            if open.generation != configurationGeneration || calendarStarted {
                let refreshed = classify(window, features: features, at: time, since: open.since)
                let askedBefore = open.shouldAskLLM
                open.classification = refreshed.classification
                open.ruleMatchedIDs = refreshed.ruleMatchedIDs
                open.shouldAskLLM = refreshed.shouldAskLLM
                open.generation = refreshed.generation
                open.isMeeting = refreshed.isMeeting
                open.calendarEventTitle = refreshed.calendarEventTitle
                // A rule (or settings change) now decides the context, or no longer does: a late LLM answer
                // may only rewrite the open segment while the rules leave it unclear.
                if askedBefore != open.shouldAskLLM, let id = currentSegmentID {
                    trackForLLM(segmentID: id, context: open)
                }
            }
            context = open
        } else {
            context = classify(window, features: features, at: time, since: time)
        }

        if let manual = manualOverride {
            // A privacy zone added after the review wins over the manual classification.
            if manual.key == key, !context.classification.isPrivacyZone {
                context.classification = manual.classification
            } else {
                manualOverride = nil
            }
        }
        openContext = context

        let events = segments.ingest(
            at: time,
            context: key,
            bundleID: window.bundleID,
            appName: window.appName,
            domain: features.domain,
            classification: context.classification,
            sampleInterval: settings.sampleInterval
        )
        apply(events, context: context)
        writeDetailIfNeeded(at: time)
    }

    /// Rules first; for unclear contexts the LLM answer from memory or the 24 h cache.
    private func classify(_ window: WindowSnapshot, features: ContextFeatures, at time: Date, since: Date) -> OpenContext {
        recent.now = time
        let result = ruleEngine.classify(features, window: window, recent: recent)
        var classification = result.classification
        let key = features.contextKey
        if result.shouldAskLLM, !classification.isPrivacyZone, let answer = cachedLLMResult(for: key, at: time) {
            classification = ruleEngine.merging(llmAnswer: answer, into: classification, features: features)
        }
        classification.topic = nil
        return OpenContext(
            key: key,
            features: features,
            window: window,
            ruleMatchedIDs: result.matchedRuleIDs,
            shouldAskLLM: result.shouldAskLLM && !classification.isPrivacyZone,
            classification: classification,
            since: since,
            generation: configurationGeneration,
            writtenDetail: nil,
            isMeeting: result.classification.categoryID == BuiltInCategory.meetings.id,
            calendarEventTitle: recent.calendarEventTitle
        )
    }

    /// Database ID of the open segment.
    var currentSegmentID: Int64? {
        if let id = segments.currentSegment?.id { return id }
        return segments.currentLocalID.flatMap { segmentIDs[$0] }
    }

    /// Writes the 24 h detail of the open segment when allowed and changed.
    private func writeDetailIfNeeded(at time: Date) {
        guard var open = openContext, let id = currentSegmentID else { return }
        guard mayStoreDetails(window: open.window, features: open.features, classification: open.classification) else { return }
        let detail = SegmentDetail(
            windowTitle: Self.nonEmpty(open.window.tabTitle) ?? Self.nonEmpty(open.window.windowTitle),
            url: Self.nonEmpty(open.window.url),
            documentPath: Self.nonEmpty(open.window.documentPath),
            topic: llmTopics[open.key] ?? RuleEngine.suggestedTopic(for: open.features),
            createdAt: time
        )
        if let written = open.writtenDetail,
           written.windowTitle == detail.windowTitle,
           written.url == detail.url,
           written.documentPath == detail.documentPath,
           written.topic == detail.topic {
            return
        }
        do {
            try database.upsertDetail(segmentID: id, detail)
            // Only an AI topic is kept permanently – never the title fallback of `suggestedTopic`.
            if let topic = llmTopics[open.key], open.writtenDetail?.topic != topic {
                try database.setTopic(segmentID: id, topic)
            }
            open.writtenDetail = detail
            openContext = open
        } catch {
            report(error)
        }
    }

    /// Details (title, URL, path, topic) may be kept for 24 h: never for privacy zones, private windows,
    /// while the browser content is pending or withheld, or for a browser window without a known host
    /// (fail closed).
    func mayStoreDetails(window: WindowSnapshot, features: ContextFeatures, classification: Classification) -> Bool {
        !classification.isPrivacyZone
            && ContentAccessPolicy.mayReadDetails(window: window, settings: settings)
            && !(features.isBrowser && features.host == nil)
            && !settings.privacyZones.containsHost(features.host)
            && !settings.privacyZones.containsHost(features.domain)
    }

    static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }

    /// Closes the open segment (lock, sleep, no frontmost window, pause).
    func closeOpenSegment(at time: Date) {
        apply(segments.close(at: time), context: nil)
        openContext = nil
        manualOverride = nil
        pendingGate.reset()
    }

    /// Closes the open segment and every open presence interval.
    func closeRecording(at time: Date) {
        closeOpenSegment(at: time)
        applyPresence(presence.close(at: time))
    }

    /// A Claude Code session on a *known* project is a fallback for localhost attribution: it is used only
    /// when no code project was in front within the attribution window (the editor the user works in wins).
    /// Unknown hints are path guesses ("privacy-time-tracker") and would create bogus projects.
    private func noteBackgroundWork(_ system: SystemSnapshot, at time: Date) {
        for signal in system.backgroundWork where signal.kind == .claudeCode {
            guard let hint = signal.projectHint,
                  let project = projects.first(where: {
                      !$0.isArchived && $0.name.compare(hint, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                  })
            else { continue }
            recent.noteBackgroundCodeProject(project.name, at: time)
        }
    }

    /// While Accessibility is missing, re-checks it every 10 s so the menu bar warning disappears soon after
    /// the user granted it.
    private func refreshAccessibilityStatusIfMissing(at now: Date) {
        guard !permissions.hasRequiredPermissions,
              now.timeIntervalSince(accessibilityCheckedAt) >= 10 || now < accessibilityCheckedAt
        else { return }
        accessibilityCheckedAt = now
        permissions.refreshAccessibility()
    }

    /// Resets the per-day maps when the tracking day changes.
    private func rollOverDayIfNeeded(now: Date) {
        guard now < trackingDay.start || now >= trackingDay.end else { return }
        trackingDay = DayBoundary.interval(containing: now, boundaryHour: settings.dayBoundaryHour)
        let openID = currentSegmentID
        contextSegments = [:]
        if let open = openContext, let openID {
            trackForLLM(segmentID: openID, context: open)
        }
        refreshToday(now: now)
        refreshReview(now: now)
    }

    // MARK: System events

    func handle(_ event: SystemEvent) {
        let now = Date()
        let active = isTrackingAllowed(at: now) && samplingTask != nil
        switch event {
        case .appActivated:
            if active { scheduleQuickTick() }
        case .screenLocked, .sessionResignedActive:
            featureCache.removeAll()
            guard active else { return }
            applyPresence(presence.handle(.screenLocked, at: now))
            closeOpenSegment(at: now)
            updateStatus(observation: nil)
        case .screenUnlocked, .sessionBecameActive:
            guard active, !isAsleep else { return }
            applyPresence(presence.handle(.screenUnlocked, at: now))
            scheduleQuickTick()
        case .willSleep:
            featureCache.removeAll()
            if active {
                applyPresence(presence.handle(.willSleep, at: now))
                closeOpenSegment(at: now)
            }
            isAsleep = true
            updateStatus(observation: nil)
        case .didWake:
            isAsleep = false
            if active {
                applyPresence(presence.handle(.didWake, at: now))
                scheduleQuickTick()
            }
            if let until = pausedUntil, until <= now { resume() }
            updateStatus(observation: nil)
        case .willPowerOff:
            closeRecording(at: now)
        }
    }

    // MARK: Status

    /// Updates the menu bar status (only assigned when it changed, to avoid needless view updates).
    func updateStatus(observation: Observation?) {
        let now = Date()
        var next = EngineStatus()
        next.pausedIndefinitely = !settings.trackingEnabled
        next.pausedUntil = pausedUntil.flatMap { $0 > now ? $0 : nil }
        next.isTracking = samplingTask != nil && !next.isPaused && !isAsleep
        if next.isTracking, let open = openContext {
            next.currentAppName = open.window.appName
            next.currentCategoryID = open.classification.categoryID
            next.currentAreaID = liveAreaID(for: open.classification)
            next.currentProject = projectDisplayName(open.classification.projectName, areaID: next.currentAreaID)
            next.currentActivity = open.classification.activityType
            next.canAssignCurrent = !open.classification.isPrivacyZone && currentSegmentID != nil
                && MenuBarGlance.isAssignable(bundleID: open.window.bundleID, ownBundleID: Self.ownBundleID)
            next.currentSince = open.since
        }
        if next.isTracking {
            next.liveState = observation.map { liveState($0) } ?? (openContext == nil ? .away : status.liveState)
        }
        if next != status {
            status = next
        }
    }

    /// Area of a live classification, resolved like storage does on insert: the explicit area, else the project's
    /// area, else the active area named like the work organization. nil = "Unassigned".
    func liveAreaID(for classification: Classification) -> Int64? {
        if let id = classification.areaID, areas.contains(where: { $0.id == id }) { return id }
        let active = areas.filter { !$0.isArchived }
        if let name = classification.projectName,
           let project = projects.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }),
           // "Other" exists in every area: another organization decides.
           !project.isCatchAll || classification.organization == nil || classification.organization == project.organization,
           let areaID = project.areaID, active.contains(where: { $0.id == areaID }) {
            return areaID
        }
        if let organization = classification.organization,
           let area = active.first(where: { $0.name.caseInsensitiveCompare(organization) == .orderedSame }) {
            return area.id
        }
        return nil
    }

    /// Rough current state for the menu bar; the time model decides the final state afterwards.
    private func liveState(_ observation: Observation) -> TimeState {
        let system = observation.system
        if system.screenLocked || observation.window == nil { return .away }
        if system.isInMeeting { return .meeting }
        let idleLimit = system.backgroundWork.isEmpty
            ? settings.idleAwayThreshold
            : settings.idleAwayThresholdWithBackgroundWork
        if system.idleSeconds >= idleLimit { return .away }
        guard let classification = openContext?.classification else { return .work }
        // Same rule as the time model: the area decides, else the category and scope.
        var byID: [Int64: Area] = [:]
        for area in areas {
            if let id = area.id { byID[id] = area }
        }
        return DayTimelineBuilder.state(for: classification, areas: byID)
    }

    // MARK: Diagnostics

    /// What the app sees right now (fresh observation, nothing is stored). While recording is paused or
    /// stopped, or the Mac sleeps, nothing is read: no window titles, no Apple Events to browsers (the
    /// monitor's lock observers are off then, so its window privacy state would be stale anyway).
    func liveSnapshot() -> LiveSnapshot {
        let now = Date()
        guard isTrackingAllowed(at: now), !isAsleep, samplingTask != nil else {
            var paused = LiveSnapshot(timestamp: now)
            paused.trackingPaused = true
            return paused
        }
        let observation = observe(at: now)
        let system = observation.system
        var snapshot = LiveSnapshot(timestamp: now)
        snapshot.idleSeconds = system.idleSeconds
        snapshot.screenLocked = system.screenLocked
        snapshot.secureInput = system.secureInputActive
        snapshot.microphoneInUse = system.microphoneInUse
        snapshot.cameraInUse = system.cameraInUse
        snapshot.inMeeting = system.isInMeeting
        snapshot.calendarEventRunning = system.currentCalendarEventTitle != nil
        snapshot.backgroundWork = system.backgroundWork.map { signal in
            [signal.label, signal.projectHint].compactMap { $0 }.joined(separator: " – ")
        }
        guard let window = observation.window else { return snapshot }
        snapshot.appName = window.appName
        snapshot.bundleID = window.bundleID
        snapshot.windowTitle = Self.nonEmpty(window.tabTitle) ?? window.windowTitle
        snapshot.urlHost = PrivacyZones.host(of: window.url)
        snapshot.documentName = window.documentPath.map { ($0 as NSString).lastPathComponent }
        snapshot.browserProfile = window.browserProfile
        snapshot.isPrivateWindow = window.isPrivateWindow
        snapshot.contentPending = window.contentPending
        snapshot.contentWithheld = window.contentWithheld
        snapshot.isPrivacyZone = settings.privacyZones.isPrivacyZone(window)

        let extractor = self.extractor
        let features = featureCache.features(for: window) { extractor.features(for: $0) }
        var context = recent
        context.now = now
        let result = ruleEngine.classify(features, window: window, recent: context)
        snapshot.domain = features.domain
        snapshot.projectHint = features.projectHint
        snapshot.classification = llmResults[features.contextKey].map {
            ruleEngine.merging(llmAnswer: $0, into: result.classification, features: features)
        } ?? result.classification
        snapshot.shouldAskLLM = result.shouldAskLLM
        snapshot.isPrivacyZone = snapshot.isPrivacyZone || result.classification.isPrivacyZone
        return snapshot
    }
}
