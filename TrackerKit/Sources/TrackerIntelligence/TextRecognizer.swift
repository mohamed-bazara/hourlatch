import CoreGraphics
import Foundation
import Vision

/// One recognized text fragment with its normalized bounding box (Vision coordinates: origin bottom-left).
struct RecognizedFragment: Sendable, Equatable {
    var text: String
    var box: CGRect
}

/// Puts OCR fragments into reading order: lines top to bottom, fragments in a line left to right.
enum TextLayout {
    static func readingOrder(_ fragments: [RecognizedFragment], maxLength: Int) -> String {
        let sorted = fragments
            .filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { $0.box.midY > $1.box.midY }

        // Group fragments whose vertical centres are close into one line.
        var lines: [[RecognizedFragment]] = []
        for fragment in sorted {
            if let last = lines.last?.last,
               abs(last.box.midY - fragment.box.midY) < max(last.box.height, fragment.box.height) / 2 {
                lines[lines.count - 1].append(fragment)
            } else {
                lines.append([fragment])
            }
        }

        var result = ""
        for line in lines {
            let text = line
                .sorted { $0.box.minX < $1.box.minX }
                .map { $0.text.trimmingCharacters(in: .whitespaces) }
                .joined(separator: " ")
            if !result.isEmpty { result += "\n" }
            result += text
            if result.count >= maxLength { break }
        }
        return String(result.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// On-device OCR with Vision. The image is only read, never stored.
enum TextRecognizer {
    static func recognizeText(in image: CGImage, languages: [String], maxLength: Int) async throws -> String {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = false
        request.recognitionLanguages = languages.map { Locale.Language(identifier: $0) }
        request.usesLanguageCorrection = true

        let observations = try await request.perform(on: image)
        let fragments = observations.compactMap { observation -> RecognizedFragment? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return RecognizedFragment(text: candidate.string, box: observation.boundingBox.cgRect)
        }
        return TextLayout.readingOrder(fragments, maxLength: maxLength)
    }
}
