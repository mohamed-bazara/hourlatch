import CoreGraphics
import Foundation

/// A capturable window as reported by ScreenCaptureKit (plain values, so the choice is testable).
public struct CaptureWindowCandidate: Sendable, Equatable {
    public var windowID: UInt32
    public var pid: Int32
    public var title: String?
    /// Frame in points.
    public var frame: CGRect
    public var layer: Int
    public var isOnScreen: Bool

    public init(windowID: UInt32, pid: Int32, title: String?, frame: CGRect, layer: Int, isOnScreen: Bool) {
        self.windowID = windowID
        self.pid = pid
        self.title = title
        self.frame = frame
        self.layer = layer
        self.isOnScreen = isOnScreen
    }
}

/// Pure decisions for the screen capture: which window, and at what size.
public enum CapturePlanner {
    /// Longer image side in pixels after scaling (docs/09, section 6).
    public static let defaultMaxLongSide: CGFloat = 1600
    /// Windows smaller than this (points, either side) are ignored (toolbars, helper panels).
    public static let minimumWindowSide: CGFloat = 50

    /// Picks the window of `pid` to capture: on screen, normal layer (0), not tiny.
    ///
    /// Only the window that was checked may be captured (fail closed):
    /// - with a `title`, only a window with exactly that title (the largest of them) – never another
    ///   window of the app, which may show content that was never checked against the privacy zones;
    /// - without a title, only if the app has exactly one eligible window.
    public static func chooseWindow(
        from candidates: [CaptureWindowCandidate],
        pid: Int32,
        title: String?
    ) -> CaptureWindowCandidate? {
        let eligible = candidates.filter {
            $0.pid == pid
                && $0.isOnScreen
                && $0.layer == 0
                && $0.frame.width >= minimumWindowSide
                && $0.frame.height >= minimumWindowSide
        }
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            let exact = eligible.filter { $0.title?.trimmingCharacters(in: .whitespacesAndNewlines) == title }
            return largest(exact)
        }
        return eligible.count == 1 ? eligible.first : nil
    }

    /// Pixel size for the capture: `pixelSize` scaled down (never up) so the longer side is at most
    /// `maxLongSide`, keeping the aspect ratio. Returns nil for empty sizes.
    public static func scaledSize(for pixelSize: CGSize, maxLongSide: CGFloat = defaultMaxLongSide) -> CGSize? {
        guard pixelSize.width >= 1, pixelSize.height >= 1, maxLongSide >= 1 else { return nil }
        let longSide = max(pixelSize.width, pixelSize.height)
        let factor = min(1, maxLongSide / longSide)
        return CGSize(
            width: max(1, (pixelSize.width * factor).rounded(.down)),
            height: max(1, (pixelSize.height * factor).rounded(.down))
        )
    }

    private static func largest(_ windows: [CaptureWindowCandidate]) -> CaptureWindowCandidate? {
        windows.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }
}
