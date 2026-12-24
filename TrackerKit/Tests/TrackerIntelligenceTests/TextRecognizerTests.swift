import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import TrackerIntelligence

/// Runs Vision OCR on a synthetic in-memory image (no screen capture, no permission needed).
@Suite("TextRecognizer")
struct TextRecognizerTests {
    @Test func recognizesGermanAndEnglishLinesTopToBottom() async throws {
        let image = try #require(Self.render(lines: ["Proposal solar storage für Client", "Quarterly planning meeting notes"]))
        let text = try await TextRecognizer.recognizeText(in: image, languages: ScreenTextReader.languages, maxLength: 2000)
        let lines = text.components(separatedBy: "\n")
        #expect(lines.count == 2)
        #expect(lines.first?.contains("solar storage") == true)
        #expect(lines.last?.contains("planning") == true)
    }

    @Test func respectsMaxLength() async throws {
        let image = try #require(Self.render(lines: ["A rather long line with quite a lot of text in it"]))
        let text = try await TextRecognizer.recognizeText(in: image, languages: ScreenTextReader.languages, maxLength: 10)
        #expect(text.count <= 10)
    }

    /// Black text on white, one line per entry, top to bottom.
    private static func render(lines: [String]) -> CGImage? {
        let width = 1000, lineHeight = 80
        let height = lineHeight * (lines.count + 1)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let font = CTFontCreateWithName("Helvetica" as CFString, 36, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1),
        ]
        for (index, line) in lines.enumerated() {
            let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes))
            context.textPosition = CGPoint(x: 30, y: height - lineHeight * (index + 1))
            CTLineDraw(ctLine, context)
        }
        return context.makeImage()
    }
}

@Suite("LocalLLMClassifier without model", .enabled(if: !LocalLLMClassifier.availability.isAvailable))
struct UnavailableClassifierTests {
    @Test func throwsUnavailable() async {
        await #expect(throws: LLMClassifierError.unavailable(LocalLLMClassifier.availability)) {
            try await LocalLLMClassifier().classify(Fixtures.request())
        }
    }
}
