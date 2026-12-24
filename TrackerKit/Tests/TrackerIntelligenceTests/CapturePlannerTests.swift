import CoreGraphics
import Testing
@testable import TrackerIntelligence

@Suite("CapturePlanner")
struct CapturePlannerTests {
    private func candidate(
        _ id: UInt32,
        pid: Int32 = 100,
        title: String? = nil,
        size: CGSize = CGSize(width: 800, height: 600),
        layer: Int = 0,
        onScreen: Bool = true
    ) -> CaptureWindowCandidate {
        CaptureWindowCandidate(
            windowID: id,
            pid: pid,
            title: title,
            frame: CGRect(origin: .zero, size: size),
            layer: layer,
            isOnScreen: onScreen
        )
    }

    // MARK: Window choice

    @Test func prefersExactTitleMatch() {
        let windows = [
            candidate(1, title: "Groß", size: CGSize(width: 1800, height: 1100)),
            candidate(2, title: "Project — index.ts", size: CGSize(width: 900, height: 700)),
        ]
        #expect(CapturePlanner.chooseWindow(from: windows, pid: 100, title: "Project — index.ts")?.windowID == 2)
    }

    @Test("A title without an exact match captures nothing (never another window of the app)")
    func noFallbackToOtherWindows() {
        let windows = [
            candidate(1, title: "A", size: CGSize(width: 600, height: 400)),
            candidate(2, title: "Sparkasse – Umsätze", size: CGSize(width: 1400, height: 900)),
            candidate(3, title: nil, size: CGSize(width: 1000, height: 800)),
        ]
        #expect(CapturePlanner.chooseWindow(from: windows, pid: 100, title: "(4) Posteingang") == nil)
        // Without a title the choice must be unambiguous.
        #expect(CapturePlanner.chooseWindow(from: windows, pid: 100, title: nil) == nil)
        #expect(CapturePlanner.chooseWindow(from: windows, pid: 100, title: "  ") == nil)
        #expect(CapturePlanner.chooseWindow(from: [windows[2]], pid: 100, title: nil)?.windowID == 3)
    }

    @Test func ignoresForeignOffscreenOverlayAndTinyWindows() {
        let windows = [
            candidate(1, pid: 999, title: "T", size: CGSize(width: 2000, height: 1200)), // other app
            candidate(2, title: "T", size: CGSize(width: 2000, height: 1200), onScreen: false),
            candidate(3, title: "T", size: CGSize(width: 2000, height: 1200), layer: 25), // panel / overlay
            candidate(4, title: "T", size: CGSize(width: 30, height: 900)), // tiny
            candidate(5, title: "T", size: CGSize(width: 500, height: 400)),
            candidate(6, title: nil, size: CGSize(width: 900, height: 700)),
        ]
        #expect(CapturePlanner.chooseWindow(from: windows, pid: 100, title: "T")?.windowID == 5)
    }

    @Test func noEligibleWindowGivesNil() {
        #expect(CapturePlanner.chooseWindow(from: [], pid: 100, title: "T") == nil)
        #expect(CapturePlanner.chooseWindow(from: [candidate(1, pid: 7)], pid: 100, title: nil) == nil)
    }

    // MARK: Scaling

    @Test func scalesLandscapeDown() {
        #expect(CapturePlanner.scaledSize(for: CGSize(width: 3200, height: 2000)) == CGSize(width: 1600, height: 1000))
    }

    @Test func scalesPortraitDown() {
        #expect(CapturePlanner.scaledSize(for: CGSize(width: 1200, height: 3000)) == CGSize(width: 640, height: 1600))
    }

    @Test func neverScalesUp() {
        #expect(CapturePlanner.scaledSize(for: CGSize(width: 1000, height: 800)) == CGSize(width: 1000, height: 800))
        #expect(CapturePlanner.scaledSize(for: CGSize(width: 1600, height: 1600)) == CGSize(width: 1600, height: 1600))
    }

    @Test func keepsAspectRatioAndLimit() throws {
        let size = try #require(CapturePlanner.scaledSize(for: CGSize(width: 5120, height: 2880), maxLongSide: 1600))
        #expect(max(size.width, size.height) <= 1600)
        #expect(abs(size.width / size.height - 5120.0 / 2880.0) < 0.01)
    }

    @Test func emptySizeGivesNil() {
        #expect(CapturePlanner.scaledSize(for: .zero) == nil)
        #expect(CapturePlanner.scaledSize(for: CGSize(width: 100, height: 0)) == nil)
    }
}

@Suite("TextLayout")
struct TextLayoutTests {
    private func fragment(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat = 0.2, height: CGFloat = 0.04) -> RecognizedFragment {
        RecognizedFragment(text: text, box: CGRect(x: x, y: y, width: width, height: height))
    }

    @Test func ordersTopToBottomThenLeftToRight() {
        // Vision coordinates: y = 0 is the bottom of the image.
        let fragments = [
            fragment("unten", x: 0.1, y: 0.1),
            fragment("rechts", x: 0.6, y: 0.805),
            fragment("oben", x: 0.1, y: 0.8),
            fragment("mitte", x: 0.1, y: 0.5),
        ]
        #expect(TextLayout.readingOrder(fragments, maxLength: 2000) == "oben rechts\nmitte\nunten")
    }

    @Test func respectsMaxLength() {
        let fragments = (0..<100).map { fragment("Line \($0) with some text", x: 0.1, y: 1 - CGFloat($0) * 0.01, height: 0.005) }
        let text = TextLayout.readingOrder(fragments, maxLength: 120)
        #expect(text.count <= 120)
        #expect(text.hasPrefix("Line 0 with some text"))
    }

    @Test func skipsBlankFragments() {
        #expect(TextLayout.readingOrder([fragment("  ", x: 0, y: 0.5)], maxLength: 100) == "")
    }
}
