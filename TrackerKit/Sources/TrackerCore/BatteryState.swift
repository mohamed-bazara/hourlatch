import Foundation

/// Battery state of the Mac (read by `PowerSourceReader` in TrackerSystem).
public struct BatteryState: Sendable, Equatable {
    /// Running on battery (not on AC power).
    public var onBattery: Bool
    /// Charge in percent (0 … 100), nil if unknown.
    public var percent: Int?

    public init(onBattery: Bool, percent: Int?) {
        self.onBattery = onBattery
        self.percent = percent
    }

    /// A desktop Mac or unknown state.
    public static let onPower = BatteryState(onBattery: false, percent: nil)
}
