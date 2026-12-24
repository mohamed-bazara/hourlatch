import Foundation

/// Opening the menu bar panel activates the tracker itself, so a sample shortly after shows the tracker as the
/// frontmost app. That glance must not become the open context: the card in the panel would show the tracker and
/// "Belongs to…" would assign the tracker instead of what the user was working in. While the panel is open, a
/// sample of the tracker therefore just continues the open segment. The tracker's own windows (Overview,
/// Settings) are recorded normally – the panel closes when they come to the front.
public enum MenuBarGlance {
    /// Whether a sample with `frontmostBundleID` should continue the open segment instead of being recorded.
    public static func continuesOpenSegment(frontmostBundleID: String, ownBundleID: String?, panelOpen: Bool) -> Bool {
        guard panelOpen, let ownBundleID else { return false }
        return frontmostBundleID == ownBundleID
    }

    /// Whether the open context may be assigned via "Belongs to…" (never the tracker itself).
    public static func isAssignable(bundleID: String, ownBundleID: String?) -> Bool {
        bundleID != ownBundleID
    }
}
