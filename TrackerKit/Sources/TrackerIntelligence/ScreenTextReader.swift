import Carbon
import CoreGraphics
import Foundation
import ScreenCaptureKit
import TrackerCore

/// Errors thrown by ``ScreenTextReader``. Never contain screen content.
public enum ScreenTextReaderError: Error, Sendable, Equatable {
    /// "Screen & System Audio Recording" is not granted. The reader never asks for it itself.
    case screenCapturePermissionMissing
    /// ScreenCaptureKit failed (code of the underlying NSError).
    case captureFailed(code: Int)
    /// Vision could not read the image.
    case recognitionFailed
}

/// Abstraction of the OCR stage, so the capture engine can be tested with a fake.
public protocol ScreenTextReading: Sendable {
    /// Visible text of the given window, or nil if capturing is not allowed or not due.
    func readText(window: WindowSnapshot, system: SystemSnapshot, settings: TrackerSettings, now: Date) async throws -> String?
}

/// Reads the text of the frontmost window: one in-memory screenshot of that window (ScreenCaptureKit),
/// OCR with Vision (de-DE, en-US). The image is never written anywhere and is released right after OCR;
/// the text is never logged.
public actor ScreenTextReader: ScreenTextReading {
    /// Maximum length of the returned text.
    public static let maxTextLength = 2000
    /// OCR languages in priority order.
    public static let languages = ["de-DE", "en-US"]

    /// Time of the last capture attempt (used for `settings.ocrMinInterval`).
    public private(set) var lastCaptureAt: Date?

    private let maxLongSide: CGFloat

    /// - Parameter maxLongSide: Longer side of the captured image in pixels.
    public init(maxLongSide: CGFloat = CapturePlanner.defaultMaxLongSide) {
        self.maxLongSide = maxLongSide
    }

    /// True if screen recording is granted. Never shows the system prompt.
    public nonisolated static var hasScreenCapturePermission: Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Captures `window` and returns its text top to bottom (≤ 2000 characters).
    ///
    /// Returns nil when capturing is not allowed (`ContentAccessPolicy.mayCaptureScreen`, live
    /// Secure Event Input), when the last capture is less than `settings.ocrMinInterval` ago,
    /// when no matching window is on screen, or when no text was found.
    /// Throws ``ScreenTextReaderError/screenCapturePermissionMissing`` without asking for permission.
    public func readText(
        window: WindowSnapshot,
        system: SystemSnapshot,
        settings: TrackerSettings,
        now: Date = Date()
    ) async throws -> String? {
        guard Self.mayCapture(window: window, system: system, settings: settings) else { return nil }
        guard isDue(now: now, minInterval: settings.ocrMinInterval) else { return nil }
        guard Self.hasScreenCapturePermission else { throw ScreenTextReaderError.screenCapturePermissionMissing }

        // Claim the slot before the first suspension point, so concurrent calls cannot both capture.
        lastCaptureAt = now

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        } catch {
            throw ScreenTextReaderError.captureFailed(code: (error as NSError).code)
        }

        let candidates = content.windows.map(Self.candidate(for:))
        guard let chosen = CapturePlanner.chooseWindow(from: candidates, pid: window.pid, title: window.windowTitle),
              let scWindow = content.windows.first(where: { $0.windowID == chosen.windowID })
        else { return nil }

        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let pixelSize = CGSize(
            width: filter.contentRect.width * CGFloat(filter.pointPixelScale),
            height: filter.contentRect.height * CGFloat(filter.pointPixelScale)
        )
        guard let size = CapturePlanner.scaledSize(for: pixelSize, maxLongSide: maxLongSide) else { return nil }
        let configuration = Self.configuration(size: size)

        // Last gate right before the pixels are taken: the policy again plus the live Secure Event Input state.
        try Task.checkCancellation()
        guard Self.mayCapture(window: window, system: system, settings: settings) else { return nil }

        return try await Self.captureAndRecognize(filter: filter, configuration: configuration)
    }

    // MARK: - Steps

    private func isDue(now: Date, minInterval: TimeInterval) -> Bool {
        guard let lastCaptureAt else { return true }
        let elapsed = now.timeIntervalSince(lastCaptureAt)
        // A clock that went backwards must not block OCR for a long time.
        return elapsed < 0 || elapsed >= minInterval
    }

    /// Content policy plus the live system-wide Secure Event Input flag (a password field has focus).
    private static func mayCapture(window: WindowSnapshot, system: SystemSnapshot, settings: TrackerSettings) -> Bool {
        ContentAccessPolicy.mayCaptureScreen(window: window, system: system, settings: settings)
            && !IsSecureEventInputEnabled()
    }

    /// The image lives only inside this function; it is handed to Vision and released on return.
    private static func captureAndRecognize(filter: SCContentFilter, configuration: SCStreamConfiguration) async throws -> String? {
        let image: CGImage
        do {
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch {
            throw ScreenTextReaderError.captureFailed(code: (error as NSError).code)
        }

        let text: String
        do {
            text = try await TextRecognizer.recognizeText(in: image, languages: languages, maxLength: maxTextLength)
        } catch {
            throw ScreenTextReaderError.recognitionFailed
        }
        return text.isEmpty ? nil : text
    }

    private static func configuration(size: CGSize) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = Int(size.width)
        configuration.height = Int(size.height)
        configuration.scalesToFit = true
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.includeChildWindows = false
        configuration.capturesAudio = false
        return configuration
    }

    private static func candidate(for window: SCWindow) -> CaptureWindowCandidate {
        CaptureWindowCandidate(
            windowID: window.windowID,
            pid: window.owningApplication?.processID ?? -1,
            title: window.title,
            frame: window.frame,
            layer: window.windowLayer,
            isOnScreen: window.isOnScreen
        )
    }
}
