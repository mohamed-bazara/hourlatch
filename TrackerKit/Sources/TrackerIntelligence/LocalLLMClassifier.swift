import Foundation
import FoundationModels
import TrackerCore

/// Classifies unclear screen contexts with the on-device Apple Intelligence model (FoundationModels).
///
/// - Runs entirely on this Mac; nothing leaves the device.
/// - One request at a time (FIFO); every request gets a fresh `LanguageModelSession`, so no context
///   accumulates between requests.
/// - Low temperature, time limit (default 20 s); after a context-window overflow it retries once
///   without the OCR excerpt.
/// - Results have source `.llm`; topics pass through ``TopicSanitizer``.
public actor LocalLLMClassifier: LLMClassifying {
    /// Current availability of the on-device model.
    public nonisolated static var availability: LLMAvailability { LLMAvailability.current }

    private let timeout: Duration
    private let options: GenerationOptions

    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// - Parameters:
    ///   - timeout: Maximum time for one answer (including the overflow retry).
    ///   - temperature: Sampling temperature; low values give stable answers.
    public init(timeout: Duration = .seconds(20), temperature: Double = 0.1) {
        self.timeout = timeout
        self.options = GenerationOptions(temperature: temperature, maximumResponseTokens: 256)
    }

    /// Classifies one context.
    ///
    /// Throws ``LLMClassifierError`` (e.g. `.unavailable`, `.timeout`, `.guardrailViolation`)
    /// or `CancellationError` when the calling task is cancelled.
    public func classify(_ request: LLMClassificationRequest) async throws -> Classification {
        let availability = Self.availability
        guard availability.isAvailable else { throw LLMClassifierError.unavailable(availability) }

        await acquire()
        if Task.isCancelled {
            release()
            throw CancellationError()
        }

        let options = self.options
        let generation = Task.detached(priority: .utility) {
            try await Self.generate(request, options: options)
        }
        releaseWhenFinished(generation)

        let answer = try await Deadline.value(of: generation, timeout: timeout, timeoutError: LLMClassifierError.timeout)
        return ClassificationMapper.classification(from: answer, for: request)
    }

    /// Asks the system to load the model ahead of a request (optional; lowers first-answer latency).
    public nonisolated func prewarm() {
        guard Self.availability.isAvailable else { return }
        LanguageModelSession(instructions: PromptComposer.instructions).prewarm()
    }

    // MARK: - Serialization

    private func acquire() async {
        if !isBusy {
            isBusy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            isBusy = false
        } else {
            waiters.removeFirst().resume()
        }
    }

    /// Frees the slot when the generation really ended (or a grace period after the timeout passed),
    /// so a timed-out request does not run in parallel with the next one.
    private func releaseWhenFinished(_ generation: Task<LLMAnswer, Error>) {
        let limit = timeout + .seconds(10)
        Task.detached { [weak self] in
            _ = try? await Deadline.value(of: generation, timeout: limit, timeoutError: CancellationError())
            await self?.release()
        }
    }

    // MARK: - Generation

    private static func generate(_ request: LLMClassificationRequest, options: GenerationOptions) async throws -> LLMAnswer {
        do {
            return try await respond(to: request, options: options)
        } catch where isContextOverflow(error) {
            do {
                return try await respond(to: request.compacted(), options: options)
            } catch {
                throw mapError(error)
            }
        } catch {
            throw mapError(error)
        }
    }

    private static func respond(to request: LLMClassificationRequest, options: GenerationOptions) async throws -> LLMAnswer {
        // Fresh session per request: no transcript growth, no cross-talk between contexts.
        let session = LanguageModelSession(instructions: PromptComposer.instructions)
        let response = try await session.respond(
            to: PromptComposer.prompt(for: request),
            generating: GeneratedClassification.self,
            options: options
        )
        return response.content.answer
    }

    // MARK: - Errors

    static func isContextOverflow(_ error: Error) -> Bool {
        if #available(macOS 27.0, *), let error = error as? LanguageModelError, case .contextSizeExceeded = error {
            return true
        }
        if let error = error as? LanguageModelSession.GenerationError, case .exceededContextWindowSize = error {
            return true
        }
        return false
    }

    /// Maps framework errors to ``LLMClassifierError`` without carrying any content along.
    static func mapError(_ error: Error) -> Error {
        if error is CancellationError || error is LLMClassifierError { return error }

        if #available(macOS 27.0, *) {
            if let error = error as? LanguageModelError {
                switch error {
                case .contextSizeExceeded: return LLMClassifierError.contextWindowExceeded
                case .guardrailViolation: return LLMClassifierError.guardrailViolation
                case .refusal: return LLMClassifierError.refusal
                case .rateLimited: return LLMClassifierError.rateLimited
                case .timeout: return LLMClassifierError.timeout
                case .unsupportedLanguageOrLocale: return LLMClassifierError.unsupportedLanguage
                default: return LLMClassifierError.generationFailed(reason: "LanguageModelError")
                }
            }
            if error is SystemLanguageModel.Error { return LLMClassifierError.unavailable(.modelNotReady) }
            if error is GeneratedContent.ParsingError { return LLMClassifierError.decodingFailed }
            if error is LanguageModelSession.Error { return LLMClassifierError.generationFailed(reason: "LanguageModelSession.Error") }
        }

        if let error = error as? LanguageModelSession.GenerationError {
            switch error {
            case .exceededContextWindowSize: return LLMClassifierError.contextWindowExceeded
            case .assetsUnavailable: return LLMClassifierError.unavailable(.modelNotReady)
            case .guardrailViolation: return LLMClassifierError.guardrailViolation
            case .unsupportedGuide: return LLMClassifierError.generationFailed(reason: "unsupportedGuide")
            case .unsupportedLanguageOrLocale: return LLMClassifierError.unsupportedLanguage
            case .decodingFailure: return LLMClassifierError.decodingFailed
            case .rateLimited: return LLMClassifierError.rateLimited
            case .concurrentRequests: return LLMClassifierError.generationFailed(reason: "concurrentRequests")
            case .refusal: return LLMClassifierError.refusal
            @unknown default: return LLMClassifierError.generationFailed(reason: "GenerationError")
            }
        }

        // Domain and code identify the failure without carrying any message text along.
        let nsError = error as NSError
        return LLMClassifierError.generationFailed(reason: "\(nsError.domain) \(nsError.code)")
    }
}
