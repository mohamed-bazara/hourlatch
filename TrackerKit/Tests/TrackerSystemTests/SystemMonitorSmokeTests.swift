@preconcurrency import ApplicationServices
import Foundation
import Testing
import TrackerCore
@testable import TrackerSystem

@Suite("SystemMonitor")
@MainActor
struct SystemMonitorSmokeTests {
    private func makeMonitor(settings: TrackerSettings = TrackerSettings()) -> SystemMonitor {
        let detector = BackgroundWorkDetector(
            claudeProjectsDirectory: URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString)"),
            homeDirectory: "/Users/nobody"
        )
        let monitor = SystemMonitor(settings: { settings }, knownProjects: { [] }, backgroundDetector: detector)
        monitor.session = SessionState() // independent of the real lock state of the test machine
        return monitor
    }

    @Test("observe() works without start() and is cheap")
    func observeWithoutStart() {
        let monitor = SystemMonitor(settings: { TrackerSettings() }, knownProjects: { [] })
        let now = Date()
        let observation = monitor.observe(now: now)
        #expect(observation.timestamp == now)
        #expect(observation.system.idleSeconds >= 0)
        #expect(observation.system.backgroundWork.isEmpty)

        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for _ in 0..<20 { _ = monitor.observe() }
        }
        #expect(elapsed < .seconds(2)) // generous: < 100 ms per sample even on a busy CI machine
    }

    @Test("start() and stop() are idempotent")
    func lifecycle() {
        let monitor = makeMonitor()
        var events: [SystemEvent] = []
        monitor.onEvent = { events.append($0) }
        monitor.start()
        let observerCount = monitor.observerTokens.count
        monitor.start()
        #expect(monitor.isRunning)
        #expect(monitor.observerTokens.count == observerCount)
        #expect(monitor.lockObserver != nil)
        #expect(monitor.pollTasks.count == 3)
        _ = monitor.observe()
        monitor.stop()
        monitor.stop()
        #expect(!monitor.isRunning)
        #expect(!monitor.diagnostics.isRunning)
        #expect(monitor.observerTokens.isEmpty && monitor.lockObserver == nil && monitor.pollTasks.isEmpty)
    }

    @Test("Missed lock notifications are repaired by the periodic re-sync")
    func lockResync() {
        let monitor = makeMonitor()
        var events: [SystemEvent] = []
        monitor.onEvent = { events.append($0) }
        let tab = BrowserTabInfo(url: "https://example.com", title: "Example", isPrivate: false)
        monitor.finishScriptedTab(bundleID: "com.apple.Safari", pid: 1, requestedTitle: "Example", outcome: .tab(tab))
        monitor.syncLockState(screenLockedNow: true)
        #expect(events == [.screenLocked])
        #expect(monitor.caches.scripts.isEmpty)
        monitor.syncLockState(screenLockedNow: true)
        monitor.syncLockState(screenLockedNow: false)
        #expect(events == [.screenLocked, .screenUnlocked])
    }

    @Test("Polls run on their queues and store results")
    func polls() async {
        let monitor = makeMonitor()
        await monitor.pollMedia()
        await monitor.pollBackgroundWork()
        await monitor.pollCalendar()
        #expect(monitor.lastMediaPoll != nil)
        #expect(monitor.lastBackgroundPoll != nil)
        #expect(monitor.backgroundWork.isEmpty)
    }

    @Test("Window is nil while the screen is locked")
    func lockedHidesWindow() {
        let monitor = makeMonitor()
        var events: [SystemEvent] = []
        monitor.onEvent = { events.append($0) }
        monitor.handle(.screenLocked)
        let observation = monitor.observe()
        #expect(observation.window == nil)
        #expect(observation.system.screenLocked)
        #expect(events == [.screenLocked])
        monitor.handle(.screenUnlocked)
        #expect(events == [.screenLocked, .screenUnlocked])
        #expect(!monitor.observe().system.screenLocked)
    }

    @Test("AppleScript results are served only for the window title they belong to")
    func scriptCache() {
        let monitor = makeMonitor()
        let bundleID = "com.apple.Safari"
        let pid: pid_t = 999_999
        let tab = BrowserTabInfo(url: "https://example.com/a", title: "Example", isPrivate: false)
        monitor.finishScriptedTab(bundleID: bundleID, pid: pid, requestedTitle: "Example", outcome: .tab(tab))
        let now = Date()
        #expect(monitor.scriptedTab(bundleID: bundleID, pid: pid, title: "Example", now: now) == .resolved(tab))
        #expect(monitor.scriptedTab(bundleID: bundleID, pid: pid, title: "Other page", now: now) == .pending)
        #expect(monitor.scriptedTab(bundleID: bundleID, pid: pid + 1, title: "Example", now: now) == .pending)

        monitor.caches.scriptsInFlight = []
        monitor.finishScriptedTab(bundleID: bundleID, pid: pid, requestedTitle: "Example", outcome: .failed)
        #expect(monitor.scriptedTab(bundleID: bundleID, pid: pid, title: "Example", now: now) == .unavailable)

        monitor.caches.scriptsInFlight = []
        monitor.finishScriptedTab(bundleID: bundleID, pid: pid, requestedTitle: "Example", outcome: .notPermitted(.notDetermined))
        #expect(monitor.scriptedTab(bundleID: bundleID, pid: pid, title: "Example", now: now) == .unavailable)
        #expect(monitor.diagnostics.safariAutomation == .notDetermined)
    }

    @Test("Banking pages are cached host-only")
    func zoneResultsCachedHostOnly() {
        let monitor = makeMonitor()
        let bank = BrowserTabInfo(url: "https://banking.sparkasse.de/konto/4711", title: "Kontostand", isPrivate: false)
        monitor.finishScriptedTab(bundleID: "com.apple.Safari", pid: 1, requestedTitle: "Kontostand", outcome: .tab(bank))
        #expect(monitor.caches.scripts["com.apple.Safari"]?.tab == BrowserTabInfo(url: "https://banking.sparkasse.de", title: nil, isPrivate: false))
        #expect(monitor.caches.scripts["com.apple.Safari"]?.titleKey == "Kontostand")

        let key = WindowCaches.WebAreaKey(pid: 2, windowHash: 1, title: nil)
        monitor.finishWebArea(key: key, result: AXSearchResult(value: "https://app.finom.co/accounts/42", timedOut: false))
        #expect(monitor.caches.webAreas[key]?.url == "https://app.finom.co")
    }

    @Test("Persistent title format differences fall back to the requested title")
    func titleMismatchStreak() {
        let monitor = makeMonitor()
        let bundleID = "com.google.Chrome"
        let tab = BrowserTabInfo(url: "https://example.com", title: "Completely different", isPrivate: false)
        for _ in 0..<2 {
            monitor.finishScriptedTab(bundleID: bundleID, pid: 1, requestedTitle: "Window", outcome: .tab(tab))
            #expect(monitor.caches.scripts[bundleID]?.titleKey == "Completely different")
        }
        monitor.finishScriptedTab(bundleID: bundleID, pid: 1, requestedTitle: "Window", outcome: .tab(tab))
        #expect(monitor.caches.scripts[bundleID]?.titleKey == "Window")
    }

    @Test("Web-area URLs and profiles are cached per window")
    func webAreaAndProfileCache() {
        let monitor = makeMonitor()
        let window = AXElementRef(element: AXUIElementCreateApplication(getpid()))
        var focus = FocusedWindowRead()
        focus.window = window
        focus.windowHash = 42
        focus.title = "Inbox"
        let key = WindowCaches.WebAreaKey(pid: 7, windowHash: 42, title: "Inbox")
        monitor.finishWebArea(key: key, result: AXSearchResult(value: "https://mail.google.com/mail/u/0/", timedOut: false))
        let now = Date()
        #expect(monitor.webAreaTab(pid: 7, focus: focus, now: now) ==
            .resolved(BrowserTabInfo(url: "https://mail.google.com/mail/u/0/", title: nil, isPrivate: false)))
        focus.title = "Other"
        #expect(monitor.webAreaTab(pid: 7, focus: focus, now: now) == .pending)
        focus.window = nil
        #expect(monitor.webAreaTab(pid: 7, focus: focus, now: now) == .resolved(nil))

        let profileKey = WindowCaches.ProfileKey(pid: 7, windowHash: 42)
        let found = ToolbarProbeResult(profileName: "Agency", indicator: .none)
        monitor.finishProfile(key: profileKey, profileNames: ["Agency"], result: AXSearchResult(value: found, timedOut: false))
        #expect(monitor.toolbarProbe(pid: 7, window: window, windowHash: 42, profileNames: ["Agency"], now: now) == .done(found))
        // Changed settings invalidate the cached answer (a new search is pending).
        #expect(monitor.toolbarProbe(pid: 7, window: window, windowHash: 42, profileNames: ["Products"], now: now) == .pending)

        monitor.caches.evict(pid: 7)
        #expect(monitor.caches.webAreas.isEmpty && monitor.caches.profiles.isEmpty)
    }

    @Test("Locking drops cached titles and URLs")
    func lockClearsCaches() {
        let monitor = makeMonitor()
        let tab = BrowserTabInfo(url: "https://example.com", title: "Example", isPrivate: false)
        monitor.finishScriptedTab(bundleID: "com.apple.Safari", pid: 1, requestedTitle: "Example", outcome: .tab(tab))
        #expect(!monitor.caches.scripts.isEmpty)
        monitor.handle(.screenLocked)
        #expect(monitor.caches.scripts.isEmpty)
    }

    @Test("Media devices can be sampled without permissions")
    func media() {
        let sample = MediaDevices.sample()
        if !sample.microphoneInUse { #expect(sample.inputClientBundleIDs.isEmpty) }
    }
}
