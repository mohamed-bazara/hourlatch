import Foundation
import Testing
import TrackerCore
@testable import TrackerIntelligence

/// Only the gates are tested here: every case returns before any capture or permission check.
@Suite("ScreenTextReader gates")
struct ScreenTextReaderTests {
    private func read(
        _ window: WindowSnapshot,
        system: SystemSnapshot = SystemSnapshot(),
        settings: TrackerSettings = TrackerSettings()
    ) async throws -> (text: String?, lastCapture: Date?) {
        let reader = ScreenTextReader()
        let text = try await reader.readText(window: window, system: system, settings: settings, now: Fixtures.date)
        return (text, await reader.lastCaptureAt)
    }

    @Test func privacyZoneIsNeverCaptured() async throws {
        let result = try await read(Fixtures.window(title: "Konto", url: "https://www.sparkasse.de/konto"))
        #expect(result.text == nil)
        #expect(result.lastCapture == nil)

        let app = try await read(Fixtures.window(bundleID: "com.bitwarden.desktop", appName: "Bitwarden"))
        #expect(app.text == nil)
        #expect(app.lastCapture == nil)
    }

    @Test func privateWindowIsNeverCaptured() async throws {
        let result = try await read(Fixtures.window(isPrivate: true))
        #expect(result.text == nil)
        #expect(result.lastCapture == nil)
    }

    @Test func secureInputAndLockBlockCapture() async throws {
        #expect(try await read(Fixtures.window(), system: SystemSnapshot(secureInputActive: true)).lastCapture == nil)
        #expect(try await read(Fixtures.window(), system: SystemSnapshot(screenLocked: true)).lastCapture == nil)

        var passwordField = Fixtures.window()
        passwordField.focusedElementIsSecure = true
        #expect(try await read(passwordField).lastCapture == nil)
    }

    @Test func disabledOCRBlocksCapture() async throws {
        var settings = TrackerSettings()
        settings.ocrEnabled = false
        let result = try await read(Fixtures.window(), settings: settings)
        #expect(result.text == nil)
        #expect(result.lastCapture == nil)
    }

    @Test func permissionCheckDoesNotCrash() {
        _ = ScreenTextReader.hasScreenCapturePermission
    }
}
