import Foundation
import TrackerCore

/// Decides whether the local AI (and OCR) may run right now (docs/11, "Ressourcen"): never while the user is
/// away (idle up to the away threshold) or the screen is locked, never on battery below 20%.
public enum ResourceGuard {
    public static let minimumBatteryPercent = 20

    public enum Block: Sendable, Equatable {
        case away
        case locked
        case lowBattery
    }

    /// `nil` = the AI may run.
    public static func block(system: SystemSnapshot, battery: BatteryState, settings: TrackerSettings) -> Block? {
        if system.screenLocked { return .locked }
        if system.idleSeconds >= settings.idleAwayThreshold { return .away }
        if battery.onBattery, let percent = battery.percent, percent < minimumBatteryPercent { return .lowBattery }
        return nil
    }
}
