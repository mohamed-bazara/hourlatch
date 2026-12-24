import Carbon
import CoreGraphics
import Foundation

/// Input-related system state. No keystrokes are ever read: idle time is only "seconds since the
/// last input event of any kind", which needs no Input Monitoring permission.
enum InputActivity {
    /// `kCGAnyInputEventType` (~0).
    private static let anyInputEvent = CGEventType(rawValue: UInt32.max)

    /// Seconds since the last keyboard/mouse/trackpad event in this login session.
    static func secondsSinceLastInput() -> TimeInterval {
        guard let anyInputEvent else { return 0 }
        let seconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInputEvent)
        return seconds.isFinite && seconds >= 0 ? seconds : 0
    }

    /// Secure Event Input is on (some password field has keyboard focus).
    static func isSecureInputEnabled() -> Bool {
        IsSecureEventInputEnabled()
    }

    /// Lock state from the window server's session dictionary (used at start and after wake).
    static func sessionReportsScreenLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if let locked = session["CGSSessionScreenIsLocked"] as? Bool { return locked }
        if let locked = session["CGSSessionScreenIsLocked"] as? Int { return locked != 0 }
        return false
    }
}
