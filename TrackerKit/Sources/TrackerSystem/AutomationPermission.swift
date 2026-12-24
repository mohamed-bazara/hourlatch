import AppKit
import CoreServices
import Foundation

/// Automation (Apple Events) permission checks.
enum AutomationPermission {
    /// Status of our permission to send Apple Events to `bundleID`.
    ///
    /// With `askUserIfNeeded == true` macOS may show the consent dialog and this call blocks until the
    /// user answers – never call it on the main thread. Returns `.targetNotRunning` without asking when
    /// the target is not running, so this can never launch an app.
    static func status(bundleID: String, askUserIfNeeded: Bool) -> PermissionStatus {
        guard isRunning(bundleID: bundleID) else { return .targetNotRunning }
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let address = target.aeDesc else { return .denied }
        let result = AEDeterminePermissionToAutomateTarget(
            address, AEEventClass(typeWildCard), AEEventID(typeWildCard), askUserIfNeeded
        )
        return PermissionStatus(automationResult: result)
    }

    static func isRunning(bundleID: String) -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains { !$0.isTerminated }
    }
}
