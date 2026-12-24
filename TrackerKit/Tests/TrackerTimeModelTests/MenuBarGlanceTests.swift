import Testing
@testable import TrackerTimeModel

@Suite("Menu bar glance")
struct MenuBarGlanceTests {
    static let own = "com.mohamedbazara.PrivacyTimeTracker"

    @Test("Only the tracker itself, while the panel is open, continues the open segment")
    func continuesOnlyForOwnAppWithOpenPanel() {
        #expect(MenuBarGlance.continuesOpenSegment(frontmostBundleID: Self.own, ownBundleID: Self.own, panelOpen: true))
        #expect(!MenuBarGlance.continuesOpenSegment(frontmostBundleID: Self.own, ownBundleID: Self.own, panelOpen: false))
        #expect(!MenuBarGlance.continuesOpenSegment(frontmostBundleID: "com.microsoft.VSCode", ownBundleID: Self.own, panelOpen: true))
        #expect(!MenuBarGlance.continuesOpenSegment(frontmostBundleID: Self.own, ownBundleID: nil, panelOpen: true))
    }

    @Test("The tracker's own context is never assignable")
    func ownContextNotAssignable() {
        #expect(!MenuBarGlance.isAssignable(bundleID: Self.own, ownBundleID: Self.own))
        #expect(MenuBarGlance.isAssignable(bundleID: "com.microsoft.VSCode", ownBundleID: Self.own))
        #expect(MenuBarGlance.isAssignable(bundleID: "com.microsoft.VSCode", ownBundleID: nil))
    }
}
