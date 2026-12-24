import Foundation

/// Machine-level events reported through `SystemMonitor.onEvent`. Always delivered on the main actor.
public enum SystemEvent: Sendable, Equatable {
    /// Another app became frontmost.
    case appActivated(bundleID: String)
    /// The screen was locked – or all displays went to sleep, which is treated like a lock
    /// (nobody can see the screen). Sent once per transition.
    case screenLocked
    /// The screen is unlocked and at least one display is awake again.
    case screenUnlocked
    /// The Mac is about to sleep.
    case willSleep
    /// The Mac woke up from sleep.
    case didWake
    /// Fast user switching: another user session took over the screen.
    case sessionResignedActive
    /// This user session is on screen again.
    case sessionBecameActive
    /// The user chose shut down / restart / log out.
    case willPowerOff
}

/// Raw lock/sleep/session signals as delivered by the notification centers.
enum SessionSignal: Sendable, Equatable {
    case screenLocked
    case screenUnlocked
    case displaysSlept
    case displaysWoke
    case willSleep
    case didWake
    case sessionResignedActive
    case sessionBecameActive
    case willPowerOff
}

/// Lock/sleep/session state machine. Pure value type so the transitions can be unit-tested.
struct SessionState: Sendable, Equatable {
    private(set) var screenLocked = false
    private(set) var displaysAsleep = false
    private(set) var systemAsleep = false
    private(set) var sessionActive = true

    /// Lock as reported to consumers: a real lock or all displays off.
    var appearsLocked: Bool { screenLocked || displaysAsleep }

    /// `SystemSnapshot.screenLocked`: locked, displays off, or another user session in front.
    var reportsLocked: Bool { appearsLocked || !sessionActive }

    /// No window information is collected while the user cannot see or use this session.
    var hidesWindow: Bool { appearsLocked || systemAsleep || !sessionActive }

    /// Applies a signal and returns the events to publish (in order).
    mutating func apply(_ signal: SessionSignal) -> [SystemEvent] {
        let wasLocked = appearsLocked
        var events: [SystemEvent] = []
        switch signal {
        case .screenLocked:
            screenLocked = true
        case .screenUnlocked:
            screenLocked = false
        case .displaysSlept:
            displaysAsleep = true
        case .displaysWoke:
            displaysAsleep = false
        case .willSleep:
            systemAsleep = true
            events.append(.willSleep)
        case .didWake:
            systemAsleep = false
            displaysAsleep = false
            events.append(.didWake)
        case .sessionResignedActive:
            sessionActive = false
            events.append(.sessionResignedActive)
        case .sessionBecameActive:
            sessionActive = true
            events.append(.sessionBecameActive)
        case .willPowerOff:
            events.append(.willPowerOff)
        }
        if appearsLocked != wasLocked {
            events.append(appearsLocked ? .screenLocked : .screenUnlocked)
        }
        return events
    }

    /// Re-synchronises the lock flag with the session dictionary (e.g. after wake, when a
    /// distributed notification may have been missed).
    mutating func sync(screenLockedNow: Bool) -> [SystemEvent] {
        guard screenLockedNow != screenLocked else { return [] }
        return apply(screenLockedNow ? .screenLocked : .screenUnlocked)
    }
}
