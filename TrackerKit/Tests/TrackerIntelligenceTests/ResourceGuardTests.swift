import Testing
import TrackerCore
@testable import TrackerIntelligence

@Suite("ResourceGuard")
struct ResourceGuardTests {
    let settings = TrackerSettings()

    @Test func activeUserOnPowerMayRun() {
        #expect(ResourceGuard.block(system: SystemSnapshot(idleSeconds: 5), battery: .onPower, settings: settings) == nil)
        let charging = BatteryState(onBattery: false, percent: 5)
        #expect(ResourceGuard.block(system: SystemSnapshot(), battery: charging, settings: settings) == nil)
    }

    @Test func lockedOrAwayBlocks() {
        #expect(ResourceGuard.block(system: SystemSnapshot(screenLocked: true), battery: .onPower, settings: settings) == .locked)
        let away = SystemSnapshot(idleSeconds: settings.idleAwayThreshold)
        #expect(ResourceGuard.block(system: away, battery: .onPower, settings: settings) == .away)
    }

    @Test func lowBatteryBlocksOnlyOnBattery() {
        let low = BatteryState(onBattery: true, percent: 19)
        #expect(ResourceGuard.block(system: SystemSnapshot(), battery: low, settings: settings) == .lowBattery)
        let enough = BatteryState(onBattery: true, percent: 20)
        #expect(ResourceGuard.block(system: SystemSnapshot(), battery: enough, settings: settings) == nil)
        let unknown = BatteryState(onBattery: true, percent: nil)
        #expect(ResourceGuard.block(system: SystemSnapshot(), battery: unknown, settings: settings) == nil)
    }
}
