import Foundation
import IOKit.ps
import TrackerCore

/// Reads the battery state from IOKit's power source API (local, no network). Cheap, but callers should still
/// cache the result for a minute.
public enum PowerSourceReader {
    public static func current() -> BatteryState {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return .onPower }
        let providing = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        let onBattery = providing == kIOPMBatteryPowerKey
        guard let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return BatteryState(onBattery: onBattery, percent: nil)
        }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let max = description[kIOPSMaxCapacityKey] as? Int, max > 0
            else { continue }
            return BatteryState(onBattery: onBattery, percent: current * 100 / max)
        }
        return BatteryState(onBattery: onBattery, percent: nil)
    }
}
