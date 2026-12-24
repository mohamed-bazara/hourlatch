import AppKit
import SwiftUI

/// Development only: renders the ``SnapshotScenes`` offscreen into PNG files, in light and dark appearance,
/// for visual checks of the UI (docs/10, section 6). Started by ``DevTools`` with `PTT_SNAPSHOT_DIR`.
///
/// How: each scene gets its own window far outside every screen, with the wanted `NSAppearance`. SwiftUI lays
/// it out while the run loop turns (`.task` loads, list layout); once two consecutive captures are identical
/// (or `maximumSettle` passed) the last one is written. The app is never activated (it must not take the
/// focus), so windows show their inactive state: grey window buttons and sidebar selection.
///
/// Capture: the window server's image of **this one window of this app** (`CGWindowListCreateImage` with
/// `optionIncludingWindow` and the window's own number). That is the only way to get what macOS really
/// composites – Liquid Glass sidebar and toolbar, vibrancy, AppKit-backed controls, Swift Charts – and it needs
/// no Screen Recording permission, because a process may always read its own windows. Nothing else on the
/// screen is ever included. The function is no longer in the Swift SDK, so it is looked up at run time; if it
/// is missing, `cacheDisplay(in:to:)` is used instead (everything except glass/vibrancy content, e.g. the
/// sidebar list, renders there).
@MainActor
enum SnapshotRenderer {
    enum Appearance: String, CaseIterable {
        case light
        case dark

        var nsAppearance: NSAppearance? {
            NSAppearance(named: self == .light ? .aqua : .darkAqua)
        }
    }

    struct RenderError: Error, CustomStringConvertible {
        var description: String
    }

    /// Pixels per point for the `cacheDisplay` fallback (the window-server image uses the screen's scale).
    static let fallbackScale: CGFloat = 2

    /// Renders the selected scenes into `directory`. Returns the process exit code (0 = all images fine).
    static func run(model: AppModel, directory: URL, sceneFilter: String?) async -> Int32 {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            DevTools.log("Snapshots: cannot create folder (\((error as NSError).code))")
            return 1
        }
        let scenes = SnapshotScenes.selected(filter: sceneFilter)
        guard !scenes.isEmpty else {
            DevTools.log("Snapshots: no scene matches PTT_SNAPSHOT_SCENES")
            return 1
        }
        DevTools.log(WindowImage.isAvailable
            ? "Snapshots: window image via the window server (own windows only)"
            : "Snapshots: fallback cacheDisplay – glass content (sidebar) is missing")

        var failures = 0
        for scene in scenes {
            for appearance in Appearance.allCases {
                // `prepare` per image: views may consume what it set (e.g. `requestedSection`).
                scene.prepare(model)
                defer { scene.cleanup(model) }
                let file = directory.appending(path: "\(scene.name)-\(appearance.rawValue).png", directoryHint: .notDirectory)
                do {
                    let image = try await render(scene, appearance: appearance, model: model)
                    guard let png = image.representation(using: .png, properties: [:]) else {
                        throw RenderError(description: "PNG encoding failed")
                    }
                    try png.write(to: file, options: .atomic)
                    let colors = distinctColorCount(image)
                    let blank = colors < 8
                    if blank { failures += 1 }
                    DevTools.log("Snapshots: \(file.lastPathComponent) \(image.pixelsWide)×\(image.pixelsHigh)"
                        + (blank ? " – EMPTY? (only \(colors) colors)" : ""))
                } catch {
                    failures += 1
                    DevTools.log("Snapshots: \(scene.name)-\(appearance.rawValue) failed: \(error)")
                }
            }
        }
        checkStatusItem()
        return failures == 0 ? 0 : 1
    }

    /// Checks the app's real status item in the menu bar: whether AppKit got a symbol and a title (the work time)
    /// from the SwiftUI label. Its pixels are drawn by the window server outside this process, so only the
    /// structure is logged (character count, never the text).
    private static func checkStatusItem() {
        let windows = NSApp.windows.filter {
            String(describing: type(of: $0)).contains("StatusBarWindow") && $0.isVisible && $0.frame.minY >= 0
        }
        func buttons(in view: NSView) -> [NSButton] {
            ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap { buttons(in: $0) }
        }
        guard let button = windows.compactMap({ $0.contentView }).flatMap({ buttons(in: $0) }).first else {
            DevTools.log("Snapshots: status item not found")
            return
        }
        DevTools.log("Snapshots: status item – symbol \(button.image != nil ? "yes" : "no"), "
            + "text \(button.title.count) characters, width \(Int(button.frame.width.rounded())) pt")
    }

    // MARK: - Rendering

    private static func render(_ scene: SnapshotScene, appearance: Appearance, model: AppModel) async throws -> NSBitmapImageRep {
        let hosting = NSHostingView(rootView: scene.makeView(model))
        let window: NSWindow
        switch scene.chrome {
        case .none:
            hosting.sceneBridgingOptions = []
            window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        case .window(let title):
            hosting.sceneBridgingOptions = .all
            window = NSWindow(
                contentRect: .zero,
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = title
            window.toolbarStyle = .unified
        }
        window.isReleasedWhenClosed = false
        window.appearance = appearance.nsAppearance
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.animationBehavior = .none
        window.collectionBehavior = [.transient, .ignoresCycle]
        window.contentView = hosting
        window.setContentSize(scene.size ?? hosting.fittingSize)
        window.setFrameOrigin(offscreenOrigin())
        window.orderFrontRegardless()
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }

        let started = Date()
        try await Task.sleep(for: .seconds(scene.minimumSettle))
        var previous: Data?
        while true {
            if scene.size == nil {
                // The fitting size can change once data arrives (e.g. a warning row appears).
                let fitting = hosting.fittingSize
                if fitting != hosting.frame.size { window.setContentSize(fitting) }
            }
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let capture = try capture(window, appearance: appearance)
            let pixels = capture.bitmapData.map { Data(bytes: $0, count: capture.bytesPerRow * capture.pixelsHigh) }
            if let pixels, pixels == previous { return capture }
            if Date().timeIntervalSince(started) >= scene.maximumSettle { return capture }
            previous = pixels
            try await Task.sleep(for: .milliseconds(300))
        }
    }

    /// The window as composited by the window server (fallback: drawn by AppKit), flattened onto the window
    /// background so transparent corners and materials do not turn black in viewers.
    private static func capture(_ window: NSWindow, appearance: Appearance) throws -> NSBitmapImageRep {
        let frameView = window.contentView?.superview ?? window.contentView
        guard let frameView else { throw RenderError(description: "no window content") }
        let size = frameView.bounds.size
        guard size.width >= 1, size.height >= 1 else { throw RenderError(description: "empty area") }

        let image: NSBitmapImageRep
        if let windowImage = WindowImage.capture(window) {
            image = NSBitmapImageRep(cgImage: windowImage)
            image.size = size
        } else {
            guard let raw = bitmap(pixelsWide: Int((size.width * fallbackScale).rounded()),
                                   pixelsHigh: Int((size.height * fallbackScale).rounded()), size: size) else {
                throw RenderError(description: "no bitmap")
            }
            frameView.cacheDisplay(in: frameView.bounds, to: raw)
            image = raw
        }

        guard let flat = bitmap(pixelsWide: image.pixelsWide, pixelsHigh: image.pixelsHigh, size: size),
              let context = NSGraphicsContext(bitmapImageRep: flat) else {
            throw RenderError(description: "no graphics context")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let rect = NSRect(origin: .zero, size: size)
        (appearance.nsAppearance ?? NSAppearance.currentDrawing()).performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            rect.fill()
        }
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return flat
    }

    private static func bitmap(pixelsWide: Int, pixelsHigh: Int, size: CGSize) -> NSBitmapImageRep? {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelsWide,
            pixelsHigh: pixelsHigh,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        rep?.size = size
        return rep
    }

    /// A point right of all screens, so the windows are never visible.
    private static func offscreenOrigin() -> NSPoint {
        let union = NSScreen.screens.reduce(NSRect.null) { $0.union($1.frame) }
        guard !union.isNull else { return NSPoint(x: 20_000, y: 0) }
        return NSPoint(x: union.maxX + 4_000, y: union.minY)
    }

    /// Distinct colors on a coarse grid; a blank (or single-color) image has very few.
    private static func distinctColorCount(_ rep: NSBitmapImageRep, limit: Int = 64) -> Int {
        guard let data = rep.bitmapData else { return 0 }
        let bytesPerPixel = max(1, rep.bitsPerPixel / 8)
        let step = max(1, min(rep.pixelsWide, rep.pixelsHigh) / 120)
        var colors = Set<UInt32>()
        for y in stride(from: 0, to: rep.pixelsHigh, by: step) {
            for x in stride(from: 0, to: rep.pixelsWide, by: step) {
                let pixel = data + y * rep.bytesPerRow + x * bytesPerPixel
                colors.insert(UInt32(pixel[0]) << 16 | UInt32(pixel[1]) << 8 | UInt32(pixel[2]))
                if colors.count >= limit { return colors.count }
            }
        }
        return colors.count
    }
}

/// The window server's image of one window of this process.
@MainActor
private enum WindowImage {
    private typealias CreateImage = @convention(c) (CGRect, UInt32, CGWindowID, UInt32) -> Unmanaged<CGImage>?

    /// `kCGWindowListOptionIncludingWindow`: only the given window, nothing above or below it.
    private static let onlyThisWindow: UInt32 = 1 << 3
    /// `kCGWindowImageBoundsIgnoreFraming | kCGWindowImageBestResolution`.
    private static let imageOptions: UInt32 = (1 << 0) | (1 << 3)

    private static let create: CreateImage? = {
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
              let symbol = dlsym(handle, "CGWindowListCreateImage") else { return nil }
        return unsafeBitCast(symbol, to: CreateImage.self)
    }()

    static var isAvailable: Bool { create != nil }

    static func capture(_ window: NSWindow) -> CGImage? {
        guard let create, window.windowNumber > 0 else { return nil }
        return create(.null, onlyThisWindow, CGWindowID(window.windowNumber), imageOptions)?.takeRetainedValue()
    }
}
