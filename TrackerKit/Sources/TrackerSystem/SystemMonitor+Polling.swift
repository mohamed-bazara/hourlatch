import AppKit
import EventKit
import Foundation
import TrackerCore

extension SystemMonitor {
    /// Microphone/camera/meeting poll interval ("at most every 5 s").
    static let mediaPollInterval: TimeInterval = 5
    /// Claude Code and process CPU poll interval.
    static let backgroundPollInterval: TimeInterval = 15
    /// Calendar poll interval.
    static let calendarPollInterval: TimeInterval = 60

    private struct MediaPollResult: Sendable {
        var sample: MediaDevices.Sample
        var signals: MeetingDetector.Signals
        var screenLocked: Bool
    }

    func startPolling() {
        pollTasks = [
            makePollLoop(every: Self.mediaPollInterval) { await $0.pollMedia() },
            makePollLoop(every: Self.backgroundPollInterval) { await $0.pollBackgroundWork() },
            makePollLoop(every: Self.calendarPollInterval) { await $0.pollCalendar() },
        ]
    }

    /// Repeats `body` until cancelled. Holds the monitor only while `body` runs.
    private func makePollLoop(
        every interval: TimeInterval,
        _ body: @escaping @MainActor (SystemMonitor) async -> Void
    ) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                do {
                    guard let self else { return }
                    await body(self)
                }
                try? await Task.sleep(for: .seconds(interval), tolerance: .seconds(interval / 5))
            }
        }
    }

    // MARK: Media & meetings (every 5 s)

    func pollMedia() async {
        let windowAppIDs = MeetingDetector.meetingWindowApps
        let running = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
        let zoomRunning = running.contains { $0.bundleIdentifier == MeetingDetector.zoomBundleID }
        let windowApps: [(pid: pid_t, bundleID: String)] = running.compactMap { app in
            guard let bundleID = app.bundleIdentifier, windowAppIDs.contains(bundleID) else { return nil }
            return (app.processIdentifier, bundleID)
        }
        let axTrusted = isAccessibilityTrusted(now: Date())

        let result = await Self.perform(on: pollQueue) { () -> MediaPollResult in
            let sample = MediaDevices.sample()
            var signals = MeetingDetector.Signals()
            signals.zoomMeetingRunning = zoomRunning
                && ProcessTable.containsProcess(named: MeetingDetector.zoomMeetingProcessName)
            signals.meetingAppUsesMicrophone = sample.inputClientBundleIDs.contains(where: MeetingDetector.isMeetingAudioClient)
            // Window titles of FaceTime/Teams/Slack are only looked at while mic or camera is busy.
            if axTrusted, sample.microphoneInUse || sample.cameraInUse {
                signals.meetingWindowPresent = windowApps.contains { app in
                    AccessibilityReader.windowTitles(pid: app.pid).contains {
                        MeetingDetector.isMeetingWindow(title: $0, bundleID: app.bundleID)
                    }
                }
            }
            return MediaPollResult(
                sample: sample, signals: signals, screenLocked: InputActivity.sessionReportsScreenLocked()
            )
        }
        media = result.sample
        meetingSignals = result.signals
        lastMediaPoll = Date()
        if isRunning {
            syncLockState(screenLockedNow: result.screenLocked)
        }
    }

    // MARK: Background work (every 15 s)

    func pollBackgroundWork() async {
        let settings = settingsProvider()
        let input = BackgroundWorkDetector.Input(
            rules: settings.backgroundProcesses,
            claudeCodeActivityWindow: settings.claudeCodeActivityWindow,
            knownProjects: knownProjectsProvider(),
            projectRoots: settings.projectRoots,
            now: Date()
        )
        let detector = backgroundDetector
        backgroundWork = await Self.perform(on: pollQueue) { detector.sample(input) }
        lastBackgroundPoll = Date()
    }

    // MARK: Calendar (every 60 s)

    func pollCalendar() async {
        let reader = calendarReader
        guard settingsProvider().calendarEnabled,
              EKEventStore.authorizationStatus(for: .event) == .fullAccess
        else {
            if !calendarCandidates.isEmpty || lastCalendarPoll != nil {
                calendarCandidates = []
                lastCalendarPoll = nil
                calendarQueue.async { reader.reset() }
            }
            return
        }
        let horizon = Self.calendarPollInterval * 2
        calendarCandidates = await Self.perform(on: calendarQueue) {
            reader.candidates(around: Date(), horizon: horizon)
        }
        lastCalendarPoll = Date()
    }
}
