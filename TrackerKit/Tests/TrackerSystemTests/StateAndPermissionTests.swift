import EventKit
import Foundation
import Testing
@testable import TrackerSystem

@Suite("Permission status mapping")
struct PermissionStatusTests {
    @Test("Automation results", arguments: [
        (OSStatus(0), PermissionStatus.granted),
        (OSStatus(-1743), .denied),
        (OSStatus(-1744), .notDetermined),
        (OSStatus(-600), .targetNotRunning),
        (OSStatus(-50), .denied),
    ])
    func automation(status: OSStatus, expected: PermissionStatus) {
        #expect(PermissionStatus(automationResult: status) == expected)
    }

    @Test("Trust checks and calendar authorization")
    func others() {
        #expect(PermissionStatus(isTrusted: true) == .granted)
        #expect(PermissionStatus(isTrusted: false) == .denied)
        #expect(PermissionStatus(calendarStatus: .fullAccess) == .granted)
        #expect(PermissionStatus(calendarStatus: .writeOnly) == .denied)
        #expect(PermissionStatus(calendarStatus: .denied) == .denied)
        #expect(PermissionStatus(calendarStatus: .notDetermined) == .notDetermined)
        #expect(PermissionStatus(calendarStatus: .restricted) == .restricted)
        #expect(PermissionStatus.granted.isGranted && !PermissionStatus.targetNotRunning.isGranted)
    }

    @Test("System Settings links are local and automation targets known")
    func kinds() {
        for kind in PermissionKind.allCases {
            #expect(kind.systemSettingsLink.hasPrefix("x-apple.systempreferences:"))
        }
        #expect(PermissionKind.automationSafari.automationTarget == "com.apple.Safari")
        #expect(PermissionKind.automationChrome.automationTarget == "com.google.Chrome")
        #expect(PermissionKind.calendar.automationTarget == nil)
    }

    @Test("PermissionsManager reads statuses without prompting")
    @MainActor
    func manager() {
        let manager = PermissionsManager()
        #expect(manager.status(for: .accessibility) == manager.accessibility)
        #expect(manager.status(for: .calendar) == manager.calendar)
        #expect(manager.hasRequiredPermissions == manager.accessibility.isGranted)
    }
}

@Suite("Lock, sleep and session state")
struct SessionStateTests {
    @Test("Lock and unlock")
    func lock() {
        var state = SessionState()
        #expect(state.apply(.screenLocked) == [.screenLocked])
        #expect(state.reportsLocked && state.hidesWindow)
        #expect(state.apply(.screenLocked).isEmpty)
        #expect(state.apply(.screenUnlocked) == [.screenUnlocked])
        #expect(!state.reportsLocked && !state.hidesWindow)
    }

    @Test("Display sleep counts as lock until both are over")
    func displaySleep() {
        var state = SessionState()
        #expect(state.apply(.displaysSlept) == [.screenLocked])
        #expect(state.apply(.screenLocked).isEmpty)
        #expect(state.apply(.displaysWoke).isEmpty)
        #expect(state.apply(.screenUnlocked) == [.screenUnlocked])

        var noPassword = SessionState()
        #expect(noPassword.apply(.displaysSlept) == [.screenLocked])
        #expect(noPassword.apply(.displaysWoke) == [.screenUnlocked])
    }

    @Test("Sleep, wake, session switch and power off")
    func sleepAndSession() {
        var state = SessionState()
        #expect(state.apply(.displaysSlept) == [.screenLocked])
        #expect(state.apply(.willSleep) == [.willSleep])
        #expect(state.hidesWindow)
        #expect(state.apply(.didWake) == [.didWake, .screenUnlocked])

        #expect(state.apply(.sessionResignedActive) == [.sessionResignedActive])
        #expect(state.reportsLocked && state.hidesWindow)
        #expect(state.apply(.sessionBecameActive) == [.sessionBecameActive])
        #expect(!state.reportsLocked)
        #expect(state.apply(.willPowerOff) == [.willPowerOff])
    }

    @Test("Sync with the session dictionary")
    func sync() {
        var state = SessionState()
        #expect(state.sync(screenLockedNow: false).isEmpty)
        #expect(state.sync(screenLockedNow: true) == [.screenLocked])
        #expect(state.sync(screenLockedNow: true).isEmpty)
        #expect(state.sync(screenLockedNow: false) == [.screenUnlocked])
    }
}

@Suite("Calendar event picking")
struct CalendarPickerTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func event(
        _ title: String?, start: TimeInterval, end: TimeInterval,
        allDay: Bool = false, canceled: Bool = false,
        participation: CalendarEventCandidate.Participation = .accepted
    ) -> CalendarEventCandidate {
        CalendarEventCandidate(
            title: title, start: now.addingTimeInterval(start), end: now.addingTimeInterval(end),
            isAllDay: allDay, isCanceled: canceled, participation: participation
        )
    }

    @Test("Only current, timed, accepted/tentative/own events count")
    func filtering() {
        let candidates = [
            event("Holiday", start: -36_000, end: 36_000, allDay: true),
            event("Cancelled", start: -60, end: 600, canceled: true),
            event("Declined", start: -60, end: 600, participation: .declined),
            event("Pending", start: -60, end: 600, participation: .pending),
            event("Colleague", start: -60, end: 600, participation: .notInvited),
            event("Later", start: 60, end: 600),
            event("Over", start: -600, end: 0),
        ]
        #expect(CalendarEventPicker.current(in: candidates, at: now) == nil)
        #expect(CalendarEventPicker.currentTitle(in: candidates + [event("Own", start: -60, end: 60, participation: .ownEvent)], at: now) == "Own")
    }

    @Test("Accepted beats tentative, then the latest start")
    func ranking() {
        let candidates = [
            event("Tentative", start: -10, end: 600, participation: .tentative),
            event("Long block", start: -3_600, end: 3_600),
            event("Client Meier", start: -300, end: 1_800),
        ]
        #expect(CalendarEventPicker.currentTitle(in: candidates, at: now) == "Client Meier")
        #expect(CalendarEventPicker.currentTitle(in: [event("  ", start: -1, end: 1)], at: now) == nil)
    }
}
