import Foundation
import TrackerClassification
import TrackerCore
import TrackerIntelligence
import TrackerStorage
import TrackerSystem
import TrackerTimeModel

// MARK: - Escalation of unclear contexts to the local LLM (with OCR when needed)

extension TrackerEngine {
    /// A context the LLM failed on is retried after this delay at the earliest.
    static let llmRetryDelay: TimeInterval = 30 * 60
    /// Queued contexts older than this are dropped (their window data is stale).
    static let llmMaxJobAge: TimeInterval = 15 * 60
    /// How often the model availability is re-checked.
    static let llmAvailabilityInterval: TimeInterval = 10 * 60
    /// Bound for the in-memory answer maps.
    static let maxRememberedAnswers = 300

    /// The LLM may be used at all.
    var llmUsable: Bool {
        settings.llmEnabled && (diagnostics.llmAvailability?.isAvailable ?? false)
    }

    /// How long a battery reading is reused.
    static let batteryReadInterval: TimeInterval = 60

    /// The AI and OCR may run now: the user is not away, the screen is not locked and the battery is not
    /// below 20% (docs/11, "Ressourcen"). `system` defaults to the last sample.
    func llmResourcesAvailable(at now: Date, system: SystemSnapshot? = nil) -> Bool {
        guard let system = system ?? lastSystem else { return false }
        if battery == nil || now.timeIntervalSince(battery?.readAt ?? .distantPast) >= Self.batteryReadInterval {
            battery = (PowerSourceReader.current(), now)
        }
        return ResourceGuard.block(system: system, battery: battery?.state ?? .onPower, settings: settings) == nil
    }

    func checkLLMAvailability(force: Bool) {
        let now = Date()
        guard force || now.timeIntervalSince(llmAvailabilityCheckedAt) >= Self.llmAvailabilityInterval else { return }
        llmAvailabilityCheckedAt = now
        let availability = LocalLLMClassifier.availability
        if diagnostics.llmAvailability != availability {
            diagnostics.llmAvailability = availability
        }
        if !availability.isAvailable {
            llmQueue.removeAll()
            diagnostics.llmQueueLength = 0
        }
    }

    /// Answer for a context from memory or the 24 h cache in the database.
    func cachedLLMResult(for key: ContextKey, at time: Date) -> Classification? {
        if let answer = llmResults[key] { return answer }
        guard !llmCacheMisses.contains(key) else { return nil }
        let hash = TrackerDatabase.cacheKey(for: key)
        let cached: Classification?
        do {
            cached = try database.cachedClassification(forKey: hash, notBefore: time.addingTimeInterval(-settings.detailRetention))
        } catch {
            report(error)
            cached = nil
        }
        guard var answer = cached else {
            if llmCacheMisses.count > Self.maxRememberedAnswers { llmCacheMisses.removeAll() }
            llmCacheMisses.insert(key)
            return nil
        }
        let topic = TopicSanitizer.sanitize(answer.topic)
        answer.topic = nil
        // The area may have been archived or deleted since the answer was cached.
        if let areaID = answer.areaID, !areas.contains(where: { $0.id == areaID && !$0.isArchived }) {
            answer.areaID = nil
        }
        remember(answer, topic: topic, for: key)
        return answer
    }

    private func remember(_ answer: Classification, topic: String?, for key: ContextKey) {
        if llmResults.count > Self.maxRememberedAnswers {
            llmResults.removeAll()
            llmTopics.removeAll()
        }
        llmResults[key] = answer
        llmTopics[key] = topic
        llmCacheMisses.remove(key)
    }

    /// Drops the in-memory answers and topics (they are reloaded from the 24 h cache when needed). The open
    /// context's answer is reloaded right away, so its detail keeps the LLM topic and it is not asked again.
    func forgetRememberedAnswers() {
        llmResults.removeAll()
        llmTopics.removeAll()
        llmCacheMisses.removeAll()
        let now = Date()
        llmFailures = llmFailures.filter { now.timeIntervalSince($0.value) < Self.llmRetryDelay }
        if let open = openContext, open.shouldAskLLM, !open.classification.isPrivacyZone {
            _ = cachedLLMResult(for: open.key, at: now)
        }
    }

    /// Queues the open context when the rules are unsure, it has been in front long enough and no answer exists
    /// (neither in memory nor in the 24 h cache – checked last, it may read the database once per context).
    func considerEscalation(at now: Date) {
        guard llmUsable, let open = openContext, open.shouldAskLLM,
              !open.classification.isPrivacyZone,
              manualOverride?.key != open.key,
              llmResults[open.key] == nil,
              llmInFlight != open.key,
              !llmQueue.contains(open.key),
              now.timeIntervalSince(open.since) >= settings.llmMinContextDuration,
              mayStoreDetails(window: open.window, features: open.features, classification: open.classification),
              llmResourcesAvailable(at: now),
              cachedLLMResult(for: open.key, at: now) == nil
        else { return }
        if let failedAt = llmFailures[open.key], now.timeIntervalSince(failedAt) < Self.llmRetryDelay { return }
        llmQueue.enqueue(open.key, payload: LLMJob(window: open.window, features: open.features), at: now)
        diagnostics.llmQueueLength = llmQueue.count
        startLLMWorker()
    }

    /// Runs the queue, one request at a time, newest context first.
    private func startLLMWorker() {
        guard llmTask == nil, !llmQueue.isEmpty else { return }
        if !llmPrewarmed {
            llmPrewarmed = true
            classifier.prewarm()
        }
        llmTask = Task { [weak self] in
            while let item = self?.nextLLMJob() {
                await self?.process(item)
            }
            self?.llmWorkerFinished()
        }
    }

    private func nextLLMJob() -> EscalationQueue<ContextKey, LLMJob>.Item? {
        // Blocked (away, locked, low battery): drop the queue and stop; a later sample queues the context again.
        guard llmUsable, !Task.isCancelled, llmResourcesAvailable(at: Date()) else {
            llmQueue.removeAll()
            diagnostics.llmQueueLength = 0
            return nil
        }
        llmQueue.removeItems(enqueuedBefore: Date().addingTimeInterval(-Self.llmMaxJobAge))
        let item = llmQueue.popNewest()
        llmInFlight = item?.key
        diagnostics.llmQueueLength = llmQueue.count
        diagnostics.llmBusy = item != nil
        return item
    }

    private func llmWorkerFinished() {
        llmTask = nil
        llmInFlight = nil
        diagnostics.llmBusy = false
        if llmUsable, !llmQueue.isEmpty {
            startLLMWorker()
        }
    }

    /// Asks without screen content first; if the answer is unsure (< 0.6) and OCR is allowed, reads the
    /// window text and asks again. The OCR text only lives in this function.
    private func process(_ item: EscalationQueue<ContextKey, LLMJob>.Item) async {
        let key = item.key
        let job = item.payload
        guard manualOverride?.key != key, cachedLLMResult(for: key, at: Date()) == nil else { return }
        guard let request = LLMClassificationRequest.make(
            window: job.window,
            features: job.features,
            ocrText: nil,
            recent: recentLines,
            projects: projects,
            areas: areas,
            learnedHints: learnedHints(),
            settings: settings
        ) else { return }

        let started = Date()
        diagnostics.llmRequests += 1
        var answer: Classification
        do {
            answer = try await classifier.classify(request)
        } catch {
            llmFailed(key: key, error: error)
            return
        }
        if answer.confidence < Classification.llmEscalationThreshold,
           let withText = await classifyWithScreenText(key: key, job: job),
           withText.confidence >= answer.confidence {
            answer = withText
        }
        diagnostics.llmLastDuration = Date().timeIntervalSince(started)
        guard !Task.isCancelled else { return }
        applyLLMResult(answer, for: key, job: job, at: Date())
    }

    /// The current rule result for the job's context (rules and settings may have changed since it was queued).
    private func currentRuleResult(for job: LLMJob) -> RuleResult {
        var context = recent
        context.now = Date()
        return ruleEngine.classify(job.features, window: job.window, recent: context)
    }

    /// OCR of the frontmost window, only if the same context is still in front (fresh observation right
    /// before the capture) and nothing sensitive can be on screen. The text is discarded unless exactly the
    /// same window (title, tab, URL) is still in front and allowed after the capture, because the user may
    /// have switched tabs or windows while the capture was being prepared.
    private func classifyWithScreenText(key: ContextKey, job: LLMJob) async -> Classification? {
        guard settings.ocrEnabled, samplingTask != nil,
              let front = capturableFrontWindow(key: key, matching: job.window, sameContent: false)
        else { return nil }
        let window = front.window

        let text: String?
        do {
            text = try await screenReader.readText(window: window, system: front.system, settings: settings, now: Date())
            diagnostics.ocrPermissionMissing = false
        } catch ScreenTextReaderError.screenCapturePermissionMissing {
            diagnostics.ocrPermissionMissing = true
            return nil
        } catch {
            return nil
        }
        guard let text, !text.isEmpty,
              capturableFrontWindow(key: key, matching: window, sameContent: true) != nil
        else { return nil }
        diagnostics.ocrCaptures += 1

        guard let request = LLMClassificationRequest.make(
            window: window,
            features: front.features,
            ocrText: text,
            recent: recentLines,
            projects: projects,
            areas: areas,
            learnedHints: learnedHints(),
            settings: settings
        ) else { return nil }
        diagnostics.llmRequests += 1
        do {
            return try await classifier.classify(request)
        } catch {
            if !(error is CancellationError) { diagnostics.llmErrors += 1 }
            return nil
        }
    }

    /// Fresh observation of the frontmost window if it still shows `key`, belongs to the same app window as
    /// `reference` (with `sameContent` also the same title, tab title and URL) and may be captured.
    private func capturableFrontWindow(
        key: ContextKey,
        matching reference: WindowSnapshot,
        sameContent: Bool
    ) -> (window: WindowSnapshot, system: SystemSnapshot, features: ContextFeatures)? {
        let now = Date()
        guard isTrackingAllowed(at: now), !isAsleep else { return nil }
        let fresh = observe(at: now)
        guard llmResourcesAvailable(at: now, system: fresh.system),
              let window = fresh.window,
              window.bundleID == reference.bundleID,
              window.pid == reference.pid,
              window.windowTitle == reference.windowTitle,
              !sameContent || (window.tabTitle == reference.tabTitle && window.url == reference.url),
              ContentAccessPolicy.mayCaptureScreen(window: window, system: fresh.system, settings: settings)
        else { return nil }
        let extractor = self.extractor
        let features = featureCache.features(for: window) { extractor.features(for: $0) }
        guard features.contextKey == key,
              mayStoreDetails(window: window, features: features, classification: openContext?.classification
                ?? SegmentAccumulator.placeholderClassification)
        else { return nil }
        return (window, fresh.system, features)
    }

    private func llmFailed(key: ContextKey, error: Error) {
        guard !(error is CancellationError) else { return }
        diagnostics.llmErrors += 1
        llmFailures[key] = Date()
        if let classifierError = error as? LLMClassifierError, case .unavailable(let availability) = classifierError {
            diagnostics.llmAvailability = availability
            llmQueue.removeAll()
            diagnostics.llmQueueLength = 0
        }
    }

    /// Caches the answer (24 h) and applies it – merged with the rule result – right away to today's segments
    /// of the context, including the open one (which may be closed before the next sample: app switch, lock,
    /// sleep). The sanitized topic goes to the 24 h detail only.
    ///
    /// The answer is checked against the rules and settings *now*: if the context became a privacy zone or
    /// its details may no longer be kept, nothing is cached or written; if a rule decides it now (e.g. one
    /// learned from a review while the request was running), the answer is dropped and no segment is touched.
    func applyLLMResult(_ result: Classification, for key: ContextKey, job: LLMJob, at now: Date) {
        guard manualOverride?.key != key, !result.isPrivacyZone else { return }
        let rules = currentRuleResult(for: job)
        guard rules.shouldAskLLM,
              !rules.classification.isPrivacyZone,
              mayStoreDetails(window: job.window, features: job.features, classification: rules.classification)
        else { return }
        var answer = result
        let topic = TopicSanitizer.sanitize(answer.topic)
        answer.topic = topic
        do {
            try database.cacheClassification(answer, forKey: TrackerDatabase.cacheKey(for: key), now: now)
        } catch {
            report(error)
        }
        answer.topic = nil
        remember(answer, topic: topic, for: key)
        llmFailures[key] = nil
        // A folder project from the rules wins over the answer.
        let effective = ruleEngine.merging(llmAnswer: answer, into: rules.classification, features: job.features)

        // Only segments recorded while the rules left this context unclear (see `trackForLLM`).
        let ids = contextSegments[key] ?? []
        var withoutTopic: [Int64] = []
        if let open = openContext, open.key == key, open.shouldAskLLM {
            // The open segment carries the answer from now on; the next sample of the same context keeps it
            // (and re-sends it to the accumulator, which emits an equal `.reclassified`).
            openContext?.classification = effective
            if let openID = currentSegmentID, !ids.contains(openID) { withoutTopic.append(openID) }
        }
        for id in ids + withoutTopic {
            do {
                try database.updateClassification(segmentID: id, effective)
                if let topic {
                    // The short sanitized AI topic is kept permanently (docs/11-areas.md).
                    try database.setTopic(segmentID: id, topic)
                }
                if let topic, !withoutTopic.contains(id) {
                    try database.upsertDetail(
                        segmentID: id,
                        SegmentDetail(windowTitle: nil, url: nil, documentPath: nil, topic: topic, createdAt: now)
                    )
                }
            } catch let error as TrackerDatabaseError where error.kind == .notFound {
                continue
            } catch {
                report(error)
            }
        }
        ensureProjectKnown(effective.projectName)
        refreshReview()
    }

    /// Content-free summaries of the most used rules as hints for the LLM.
    func learnedHints() -> [String] {
        rules.sorted { $0.hitCount > $1.hitCount }.prefix(20).compactMap { rule -> String? in
            let condition: String
            switch rule.matcher {
            case .domain(let value): condition = "Domain \(value)"
            case .host(let value): condition = "Host \(value)"
            case .bundleID(let value): condition = "App \(value)"
            case .appName(let value): condition = "App \(value)"
            case .projectHint(let value): condition = "Folder \(value)"
            case .browserProfile(let value): condition = "Profile \(value)"
            case .titleKeyword, .accountEmail: return nil
            }
            var parts: [String] = []
            if let category = rule.categoryID { parts.append(TimeModelLabels.categoryName(category)) }
            if let scope = rule.scope { parts.append(TimeModelLabels.name(of: scope)) }
            if let areaID = rule.areaID, let area = areas.first(where: { $0.id == areaID && !$0.isArchived }) {
                parts.append("Area \(area.name)")
            }
            // Catch-all projects are not offered to the AI (the area says enough), except the fallback project.
            if let project = rule.projectName, project == settings.fallbackProjectName
                || !projects.contains(where: { $0.isCatchAll && $0.name == project }) {
                parts.append("Project \(project)")
            }
            guard !parts.isEmpty else { return nil }
            return "\(condition) → \(parts.joined(separator: ", "))"
        }
        .prefix(10)
        .map { $0 }
    }
}
