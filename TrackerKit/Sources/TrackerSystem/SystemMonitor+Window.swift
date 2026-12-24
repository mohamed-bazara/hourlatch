import AppKit
@preconcurrency import ApplicationServices
import Foundation
import TrackerCore

extension SystemMonitor {
    /// A browser URL is re-read when the window title changes or after this many seconds.
    static let urlRefreshInterval: TimeInterval = 10
    /// Apps that did not answer an AX request in time are skipped for this long.
    static let unresponsiveBackoff: TimeInterval = 15
    /// Retry delays for a window in which no profile name was found (then never again).
    static let profileRetryDelays: [TimeInterval] = [60, 300]
    /// How often `AXIsProcessTrusted()` is re-checked.
    static let accessibilityTrustCheckInterval: TimeInterval = 10

    /// Builds the privacy-filtered snapshot of the frontmost app.
    func windowSnapshot(of app: NSRunningApplication, settings: TrackerSettings, now: Date) -> WindowSnapshot {
        let pid = app.processIdentifier
        let (bundleID, appName) = Self.identity(of: app)
        var snapshot = WindowSnapshot(bundleID: bundleID, appName: appName, pid: pid)
        let zones = settings.privacyZones
        let isZoneApp = zones.containsApp(bundleID: bundleID, appName: appName)
        let kind = BrowserCatalog.kind(forBundleID: bundleID)

        var focus = FocusedWindowRead()
        if isAccessibilityTrusted(now: now), !isUnresponsive(pid, now: now) {
            // Privacy-zone apps: only the window element (for the URL host check), no content.
            focus = AccessibilityReader.readFocusedWindow(pid: pid, includeContent: !isZoneApp)
            if focus.timedOut { caches.unresponsiveUntil[pid] = now.addingTimeInterval(Self.unresponsiveBackoff) }
        }
        if !isZoneApp {
            snapshot.windowTitle = focus.title
            snapshot.documentPath = focus.documentPath
            snapshot.focusedElementIsSecure = focus.focusedElementIsSecure
        }

        var resolution = URLResolution.resolved(nil)
        var scriptTab: BrowserTabInfo?
        var toolbar: ToolbarProbe?
        if let kind {
            resolution = kind.isScriptable && !isZoneApp
                ? scriptedTab(bundleID: bundleID, pid: pid, title: focus.title, now: now)
                : .unavailable
            if case .resolved(let tab?) = resolution { scriptTab = tab }
            if resolution == .unavailable {
                resolution = webAreaTab(pid: pid, focus: focus, hostOnly: isZoneApp, now: now)
            }
            if kind.mayShowProfile, !isZoneApp, let window = focus.window {
                toolbar = toolbarProbe(
                    pid: pid,
                    window: window,
                    windowHash: focus.windowHash,
                    profileNames: settings.browserProfiles.map(\.profileName),
                    now: now
                )
                snapshot.browserProfile = toolbar?.profileName
            }
        }

        var urlPending = false
        switch resolution {
        case .resolved(let tab?):
            snapshot.url = tab.url
            if let title = tab.title, title != snapshot.windowTitle { snapshot.tabTitle = title }
        case .pending:
            urlPending = true
        case .resolved(nil), .unavailable:
            break
        }

        // Only a yes/no flag for meeting detection; checked before the URL may be reduced to its host.
        let meetRoomURL = snapshot.url.map(MeetingDetector.isGoogleMeetRoomURL) ?? false
        WindowPrivacy.apply(
            to: &snapshot,
            isPrivacyZoneApp: isZoneApp,
            zones: zones,
            isWebContext: kind != nil,
            urlPending: urlPending,
            privateWindow: kind.map { WindowPrivacy.privateWindowEvidence(kind: $0, scriptTab: scriptTab, toolbar: toolbar) }
                ?? .knownNormal
        )
        if meetRoomURL, !snapshot.isPrivateWindow {
            lastMeetRoomSeen = now
        }
        return snapshot
    }

    // MARK: Accessibility trust / unresponsive apps

    func isAccessibilityTrusted(now: Date) -> Bool {
        if abs(now.timeIntervalSince(accessibilityCheckedAt)) >= Self.accessibilityTrustCheckInterval {
            accessibilityTrusted = AXIsProcessTrusted()
            accessibilityCheckedAt = now
        }
        return accessibilityTrusted
    }

    func isUnresponsive(_ pid: pid_t, now: Date) -> Bool {
        guard let until = caches.unresponsiveUntil[pid] else { return false }
        if now < until { return true }
        caches.unresponsiveUntil[pid] = nil
        return false
    }

    // MARK: AppleScript (Safari, Chrome)

    /// Latest AppleScript result for the frontmost browser, if it belongs to the current window title.
    func scriptedTab(bundleID: String, pid: pid_t, title: String?, now: Date) -> URLResolution {
        let entry = caches.scripts[bundleID]
        let matches = entry.map { $0.pid == pid && $0.titleKey == title } ?? false
        let fresh = entry.map { now.timeIntervalSince($0.fetchedAt) < Self.urlRefreshInterval } ?? false
        if !(matches && fresh) {
            requestScriptedTab(bundleID: bundleID, pid: pid, title: title)
        }
        if let permission = caches.scriptPermissions[bundleID], permission != .granted {
            return .unavailable
        }
        guard matches, let entry else { return .pending }
        return entry.failed ? .unavailable : .resolved(entry.tab)
    }

    func requestScriptedTab(bundleID: String, pid: pid_t, title: String?) {
        guard caches.scriptsInFlight.insert(bundleID).inserted else { return }
        let reader = scriptReader
        Task { [weak self] in
            let outcome = await reader.fetch(bundleID: bundleID, pid: pid)
            self?.finishScriptedTab(bundleID: bundleID, pid: pid, requestedTitle: title, outcome: outcome)
        }
    }

    func finishScriptedTab(bundleID: String, pid: pid_t, requestedTitle: String?, outcome: BrowserScriptOutcome) {
        caches.scriptsInFlight.remove(bundleID)
        guard !session.hidesWindow else { return }
        let now = Date()
        switch outcome {
        case .tab(let tab):
            caches.scriptPermissions[bundleID] = .granted
            var key = BrowserScriptReader.titleKey(requestedTitle: requestedTitle, reportedTitle: tab.title)
            if key != requestedTitle {
                let streak = caches.titleMismatchStreak[bundleID, default: 0] + 1
                caches.titleMismatchStreak[bundleID] = streak
                // The browser formats its titles differently from the AX window title: trust the request.
                if streak >= 3 { key = requestedTitle }
            } else {
                caches.titleMismatchStreak[bundleID] = 0
            }
            let zones = settingsProvider().privacyZones
            caches.scripts[bundleID] = .init(
                pid: pid, titleKey: key, tab: WindowPrivacy.cacheSafe(tab, zones: zones), failed: false, fetchedAt: now
            )
        case .noWindow:
            caches.scriptPermissions[bundleID] = .granted
            caches.scripts[bundleID] = .init(pid: pid, titleKey: requestedTitle, tab: nil, failed: false, fetchedAt: now)
        case .notPermitted(let status):
            caches.scriptPermissions[bundleID] = status
            caches.scripts[bundleID] = nil
        case .failed:
            caches.scripts[bundleID] = .init(pid: pid, titleKey: requestedTitle, tab: nil, failed: true, fetchedAt: now)
        case .skipped:
            break
        }
    }

    // MARK: Accessibility web area (Orbit, Safari web apps, fallback)

    /// URL of the window's web area, cached per (pid, window, title) and refreshed after 10 s.
    /// With `hostOnly` (privacy-zone apps) the URL is reduced to "scheme://host" on the worker.
    func webAreaTab(pid: pid_t, focus: FocusedWindowRead, hostOnly: Bool = false, now: Date) -> URLResolution {
        guard let window = focus.window else { return .resolved(nil) }
        let key = WindowCaches.WebAreaKey(pid: pid, windowHash: focus.windowHash, title: focus.title)
        guard let entry = caches.webAreas[key] else {
            requestWebArea(key: key, window: window, hostOnly: hostOnly)
            return .pending
        }
        if now.timeIntervalSince(entry.fetchedAt) >= Self.urlRefreshInterval {
            requestWebArea(key: key, window: window, hostOnly: hostOnly)
        }
        return .resolved(entry.url.map { BrowserTabInfo(url: $0, title: nil, isPrivate: false) })
    }

    func requestWebArea(key: WindowCaches.WebAreaKey, window: AXElementRef, hostOnly: Bool) {
        guard caches.webAreasInFlight.insert(key).inserted else { return }
        let queue = axQueue
        Task { [weak self] in
            let result = await Self.perform(on: queue) { () -> AXSearchResult<String?> in
                var result = AccessibilityReader.webAreaURL(in: window.element)
                if hostOnly { result.value = result.value.flatMap(WindowPrivacy.hostOnlyURL) }
                return result
            }
            self?.finishWebArea(key: key, result: result)
        }
    }

    func finishWebArea(key: WindowCaches.WebAreaKey, result: AXSearchResult<String?>) {
        caches.webAreasInFlight.remove(key)
        guard !session.hidesWindow else { return }
        let now = Date()
        if result.timedOut {
            caches.unresponsiveUntil[key.pid] = now.addingTimeInterval(Self.unresponsiveBackoff)
        }
        let url = WindowPrivacy.cacheSafeURL(result.value, zones: settingsProvider().privacyZones)
        caches.webAreas[key] = .init(url: url, fetchedAt: now)
        caches.pruneWebAreas(now: now)
    }

    // MARK: Browser profile and private-browsing label

    /// Configured profile name and private-browsing label shown in the window's toolbar; searched once per
    /// window (retried after 1 and 5 minutes while nothing was found). `.pending` until the first search ends.
    func toolbarProbe(
        pid: pid_t,
        window: AXElementRef,
        windowHash: Int,
        profileNames: [String],
        now: Date
    ) -> ToolbarProbe {
        let key = WindowCaches.ProfileKey(pid: pid, windowHash: windowHash)
        guard let entry = caches.profiles[key], entry.profileNames == profileNames else {
            requestProfile(key: key, window: window, profileNames: profileNames)
            return .pending
        }
        if entry.result.isEmpty, entry.attempts <= Self.profileRetryDelays.count,
           now.timeIntervalSince(entry.fetchedAt) >= Self.profileRetryDelays[entry.attempts - 1] {
            requestProfile(key: key, window: window, profileNames: profileNames)
        }
        return .done(entry.result)
    }

    func requestProfile(key: WindowCaches.ProfileKey, window: AXElementRef, profileNames: [String]) {
        guard caches.profilesInFlight.insert(key).inserted else { return }
        let queue = axQueue
        Task { [weak self] in
            // Raw toolbar labels never leave the worker: only the matched configured name and the
            // private-browsing indicator come back.
            let result = await Self.perform(on: queue) { () -> AXSearchResult<ToolbarProbeResult> in
                let labels = AccessibilityReader.chromeLabels(in: window.element)
                let probe = BrowserProfileMatcher.probe(labels: labels.value, profileNames: profileNames)
                return AXSearchResult(value: probe, timedOut: labels.timedOut)
            }
            self?.finishProfile(key: key, profileNames: profileNames, result: result)
        }
    }

    func finishProfile(key: WindowCaches.ProfileKey, profileNames: [String], result: AXSearchResult<ToolbarProbeResult>) {
        caches.profilesInFlight.remove(key)
        let now = Date()
        if result.timedOut {
            caches.unresponsiveUntil[key.pid] = now.addingTimeInterval(Self.unresponsiveBackoff)
            if result.value.isEmpty { return }
        }
        let previous = caches.profiles[key]
        let attempts = previous?.profileNames == profileNames ? (previous?.attempts ?? 0) + 1 : 1
        caches.profiles[key] = .init(result: result.value, profileNames: profileNames, fetchedAt: now, attempts: attempts)
        caches.pruneProfiles()
    }
}
