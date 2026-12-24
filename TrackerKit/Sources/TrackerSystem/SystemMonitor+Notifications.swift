import AppKit
import Foundation

extension SystemMonitor {
    func registerObservers() {
        let workspace = NSWorkspace.shared.notificationCenter
        addObserver(workspace, NSWorkspace.didActivateApplicationNotification) { monitor, notification in
            monitor.applicationActivated(notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
        }
        addObserver(workspace, NSWorkspace.didTerminateApplicationNotification) { monitor, notification in
            if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                monitor.caches.evict(pid: app.processIdentifier)
            }
        }
        let signals: [(Notification.Name, SessionSignal)] = [
            (NSWorkspace.willSleepNotification, .willSleep),
            (NSWorkspace.didWakeNotification, .didWake),
            (NSWorkspace.screensDidSleepNotification, .displaysSlept),
            (NSWorkspace.screensDidWakeNotification, .displaysWoke),
            (NSWorkspace.sessionDidResignActiveNotification, .sessionResignedActive),
            (NSWorkspace.sessionDidBecomeActiveNotification, .sessionBecameActive),
            (NSWorkspace.willPowerOffNotification, .willPowerOff),
        ]
        for (name, signal) in signals {
            addObserver(workspace, name) { monitor, _ in monitor.handle(signal) }
        }
        lockObserver = DistributedLockObserver { [weak self] signal in
            self?.handle(signal)
        }
    }

    func unregisterObservers() {
        for observer in observerTokens { observer.center.removeObserver(observer.token) }
        observerTokens = []
        lockObserver?.invalidate()
        lockObserver = nil
    }

    private func addObserver(
        _ center: NotificationCenter,
        _ name: Notification.Name,
        _ handler: @escaping @MainActor (SystemMonitor, Notification) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self else { return }
                handler(self, notification)
            }
        }
        observerTokens.append((center, token))
    }

    /// Applies a lock/sleep/session signal and publishes the resulting events.
    func handle(_ signal: SessionSignal) {
        var events = session.apply(signal)
        if signal == .didWake || signal == .displaysWoke {
            events += session.sync(screenLockedNow: InputActivity.sessionReportsScreenLocked())
        }
        if session.hidesWindow {
            // Nothing on screen is visible: drop cached titles/URLs right away.
            caches.clearContent()
        } else if [.didWake, .displaysWoke, .screenUnlocked, .sessionBecameActive].contains(signal) {
            refreshNow()
        }
        for event in events {
            onEvent?(event)
        }
    }

    /// Safety net for missed lock notifications: compares with the session dictionary.
    func syncLockState(screenLockedNow: Bool) {
        let events = session.sync(screenLockedNow: screenLockedNow)
        guard !events.isEmpty else { return }
        if session.hidesWindow { caches.clearContent() }
        for event in events {
            onEvent?(event)
        }
    }

    func applicationActivated(_ app: NSRunningApplication?) {
        guard let app else { return }
        onEvent?(.appActivated(bundleID: Self.identity(of: app).bundleID))
        // Warm the URL/profile caches so the next sample already has them.
        if !session.hidesWindow, !app.isTerminated {
            _ = windowSnapshot(of: app, settings: settingsProvider(), now: Date())
        }
    }
}

/// Observes the screen lock distributed notifications with `.deliverImmediately`.
/// AppKit suspends distributed notification delivery while an app is inactive (a menu-bar app
/// nearly always is) and block-based observers coalesce, so lock/unlock could otherwise arrive late.
final class DistributedLockObserver: NSObject, @unchecked Sendable {
    static let screenLockedNotification = Notification.Name("com.apple.screenIsLocked")
    static let screenUnlockedNotification = Notification.Name("com.apple.screenIsUnlocked")

    private let handler: @MainActor (SessionSignal) -> Void

    init(handler: @escaping @MainActor (SessionSignal) -> Void) {
        self.handler = handler
        super.init()
        let center = DistributedNotificationCenter.default()
        center.addObserver(
            self, selector: #selector(screenLocked(_:)),
            name: Self.screenLockedNotification, object: nil, suspensionBehavior: .deliverImmediately
        )
        center.addObserver(
            self, selector: #selector(screenUnlocked(_:)),
            name: Self.screenUnlockedNotification, object: nil, suspensionBehavior: .deliverImmediately
        )
    }

    func invalidate() {
        DistributedNotificationCenter.default().removeObserver(self)
    }

    @objc private func screenLocked(_ notification: Notification) { deliver(.screenLocked) }
    @objc private func screenUnlocked(_ notification: Notification) { deliver(.screenUnlocked) }

    private func deliver(_ signal: SessionSignal) {
        let handler = self.handler
        if Thread.isMainThread {
            MainActor.assumeIsolated { handler(signal) }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { handler(signal) } }
        }
    }
}
