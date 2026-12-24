import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import EventKit
import Foundation
import Observation

/// Checks and requests the macOS permissions the tracker uses (docs/09, section 5).
///
/// Observable for SwiftUI. Nothing is requested implicitly: the `request…` functions are meant to be
/// called from an explicit user action in the onboarding / settings UI.
///
/// Info.plist of the app must contain `NSAppleEventsUsageDescription` (Automation prompt) and
/// `NSCalendarsFullAccessUsageDescription` (calendar prompt), otherwise macOS denies silently.
@MainActor
@Observable
public final class PermissionsManager {
    /// Accessibility (required): titles, document paths, browser profile, password fields.
    public private(set) var accessibility: PermissionStatus = .notDetermined
    /// Screen Recording (optional): OCR of the active window.
    public private(set) var screenRecording: PermissionStatus = .notDetermined
    /// Automation → Safari (recommended): active tab URL.
    public private(set) var automationSafari: PermissionStatus = .targetNotRunning
    /// Automation → Google Chrome (recommended): active tab URL.
    public private(set) var automationChrome: PermissionStatus = .targetNotRunning
    /// Calendar full access (optional): current event → project.
    public private(set) var calendar: PermissionStatus = .notDetermined

    @ObservationIgnored
    private let automationQueue = DispatchQueue(label: "Hourlatch.TrackerSystem.automation-permission", qos: .userInitiated)

    /// Creates the manager and reads the statuses that are cheap to check.
    /// Call `refresh()` (or `refreshAutomation()`) to also check Automation off the main thread.
    public init() {
        refreshLocalStatuses()
    }

    /// Status of one permission.
    public func status(for kind: PermissionKind) -> PermissionStatus {
        switch kind {
        case .accessibility: accessibility
        case .screenRecording: screenRecording
        case .automationSafari: automationSafari
        case .automationChrome: automationChrome
        case .calendar: calendar
        }
    }

    /// True when the required permission (Accessibility) is granted.
    public var hasRequiredPermissions: Bool { accessibility.isGranted }

    /// Re-reads all statuses. Accessibility, Screen Recording and Calendar are updated immediately;
    /// Automation is checked on a background queue and updated shortly after.
    public func refresh() {
        refreshLocalStatuses()
        Task { await refreshAutomation() }
    }

    /// Re-reads only the Accessibility status (cheap; for periodic checks while it is missing).
    /// Assigns only on a change, so observing views are not invalidated needlessly.
    public func refreshAccessibility() {
        let current = PermissionStatus(isTrusted: AXIsProcessTrusted())
        if current != accessibility { accessibility = current }
    }

    /// Re-checks the Automation permissions for Safari and Chrome without prompting.
    /// A browser that is not running reports `.targetNotRunning`.
    public func refreshAutomation() async {
        async let safari = automationStatus(bundleID: BrowserCatalog.safari, ask: false)
        async let chrome = automationStatus(bundleID: BrowserCatalog.chrome, ask: false)
        let (safariStatus, chromeStatus) = await (safari, chrome)
        automationSafari = safariStatus
        automationChrome = chromeStatus
    }

    /// Shows the Accessibility prompt and opens the matching System Settings pane.
    public func requestAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        accessibility = PermissionStatus(isTrusted: AXIsProcessTrustedWithOptions(options))
        if !accessibility.isGranted {
            openSystemSettings(for: .accessibility)
        }
    }

    /// Asks for Screen Recording (macOS shows its dialog only once; afterwards use System Settings).
    @discardableResult
    public func requestScreenRecording() -> PermissionStatus {
        screenRecording = PermissionStatus(isTrusted: CGRequestScreenCaptureAccess())
        return screenRecording
    }

    /// Asks for Automation permission for a running app (Safari or Chrome). Runs off the main thread
    /// and may wait for the user's answer. Never launches the target: if it is not running the result
    /// is `.targetNotRunning` and no dialog is shown.
    @discardableResult
    public func requestAutomation(bundleID: String) async -> PermissionStatus {
        let status = await automationStatus(bundleID: bundleID, ask: true)
        switch bundleID {
        case BrowserCatalog.safari: automationSafari = status
        case BrowserCatalog.chrome: automationChrome = status
        default: break
        }
        return status
    }

    /// Asks for full calendar access (macOS 14+ API).
    @discardableResult
    public func requestCalendar() async -> PermissionStatus {
        let store = EKEventStore()
        _ = try? await store.requestFullAccessToEvents()
        calendar = PermissionStatus(calendarStatus: EKEventStore.authorizationStatus(for: .event))
        return calendar
    }

    /// Opens the System Settings pane for a permission (local `x-apple.systempreferences:` link).
    public func openSystemSettings(for kind: PermissionKind) {
        guard let link = URL(string: kind.systemSettingsLink) else { return }
        NSWorkspace.shared.open(link)
    }

    // MARK: Private

    private func refreshLocalStatuses() {
        accessibility = PermissionStatus(isTrusted: AXIsProcessTrusted())
        screenRecording = PermissionStatus(isTrusted: CGPreflightScreenCaptureAccess())
        calendar = PermissionStatus(calendarStatus: EKEventStore.authorizationStatus(for: .event))
    }

    private func automationStatus(bundleID: String, ask: Bool) async -> PermissionStatus {
        let queue = automationQueue
        return await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: AutomationPermission.status(bundleID: bundleID, askUserIfNeeded: ask))
            }
        }
    }
}
