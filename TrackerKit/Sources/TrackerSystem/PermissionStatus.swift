import CoreServices
import EventKit
import Foundation

/// State of one macOS privacy permission.
public enum PermissionStatus: String, Sendable, Equatable, CaseIterable {
    /// Allowed.
    case granted
    /// Refused – or, for Accessibility and Screen Recording, simply not allowed yet
    /// (macOS does not say whether it ever asked).
    case denied
    /// macOS has not asked the user yet.
    case notDetermined
    /// Blocked by a configuration profile or parental controls.
    case restricted
    /// Automation only: the target app is not running, so macOS cannot report a status.
    case targetNotRunning

    /// True only for `.granted`.
    public var isGranted: Bool { self == .granted }
}

/// The permissions the tracker uses (docs/09, section 5).
public enum PermissionKind: String, Sendable, CaseIterable {
    /// Required: window titles, document paths, browser profile, password-field detection.
    case accessibility
    /// Optional: OCR of the active window (used by TrackerIntelligence).
    case screenRecording
    /// Recommended: URL of the active Safari tab.
    case automationSafari
    /// Recommended: URL of the active Chrome tab.
    case automationChrome
    /// Optional: current calendar event → project.
    case calendar

    /// Bundle ID of the automation target, nil for the other kinds.
    public var automationTarget: String? {
        switch self {
        case .automationSafari: BrowserCatalog.safari
        case .automationChrome: BrowserCatalog.chrome
        default: nil
        }
    }

    /// Local System Settings deep link (`x-apple.systempreferences:` scheme) for this permission.
    public var systemSettingsLink: String {
        let base = "x-apple.systempreferences:com.apple.preference.security?"
        switch self {
        case .accessibility: return base + "Privacy_Accessibility"
        case .screenRecording: return base + "Privacy_ScreenCapture"
        case .automationSafari, .automationChrome: return base + "Privacy_Automation"
        case .calendar: return base + "Privacy_Calendars"
        }
    }
}

// MARK: - Status mapping (pure, unit-tested)

extension PermissionStatus {
    /// Maps the result of `AEDeterminePermissionToAutomateTarget`.
    init(automationResult status: OSStatus) {
        switch status {
        case 0:
            self = .granted
        case OSStatus(errAEEventNotPermitted):
            self = .denied
        case OSStatus(errAEEventWouldRequireUserConsent):
            self = .notDetermined
        case OSStatus(procNotFound):
            self = .targetNotRunning
        default:
            self = .denied
        }
    }

    /// Maps a plain yes/no check such as `AXIsProcessTrusted()` or `CGPreflightScreenCaptureAccess()`.
    init(isTrusted: Bool) {
        self = isTrusted ? .granted : .denied
    }

    /// Maps the EventKit authorization. Write-only access is not enough to read events.
    init(calendarStatus: EKAuthorizationStatus) {
        switch calendarStatus {
        case .fullAccess: self = .granted
        case .notDetermined: self = .notDetermined
        case .restricted: self = .restricted
        case .denied, .writeOnly: self = .denied
        @unknown default: self = .denied
        }
    }
}
