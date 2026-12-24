import FoundationModels
import TrackerCore

/// Whether the on-device Apple Intelligence model can be used right now.
public enum LLMAvailability: Sendable, Equatable, Hashable {
    case available
    /// Apple Intelligence is switched off in System Settings.
    case appleIntelligenceDisabled
    /// This Mac cannot run Apple Intelligence.
    case deviceNotEligible
    /// The model is still downloading or being prepared.
    case modelNotReady
    /// Any other reason (short technical description, no user content).
    case unavailable(String)

    public var isAvailable: Bool { self == .available }

    /// German text for the diagnostics screen.
    public var displayDescription: String {
        switch self {
        case .available: "Local AI ready"
        case .appleIntelligenceDisabled: "Apple Intelligence is turned off (System Settings → Apple Intelligence & Siri)"
        case .deviceNotEligible: "This Mac does not support Apple Intelligence"
        case .modelNotReady: "The AI model is still loading"
        case .unavailable(let reason): "Local AI unavailable: \(reason)"
        }
    }

    /// Current availability of the system model. Cheap; safe to call from any thread.
    public static var current: LLMAvailability {
        LLMAvailability(SystemLanguageModel.default.availability)
    }

    init(_ availability: SystemLanguageModel.Availability) {
        switch availability {
        case .available:
            self = .available
        case .unavailable(let reason):
            switch reason {
            case .appleIntelligenceNotEnabled: self = .appleIntelligenceDisabled
            case .deviceNotEligible: self = .deviceNotEligible
            case .modelNotReady: self = .modelNotReady
            @unknown default: self = .unavailable(String(describing: reason))
            }
        }
    }
}

/// Errors thrown by ``LocalLLMClassifier``. Never contain user content.
public enum LLMClassifierError: Error, Sendable, Equatable {
    /// The model cannot be used (see ``LLMAvailability``).
    case unavailable(LLMAvailability)
    /// No answer within the time limit.
    case timeout
    /// Prompt too long even without the OCR excerpt.
    case contextWindowExceeded
    /// Apple's safety guardrails blocked the prompt or the answer.
    case guardrailViolation
    /// The model refused to answer.
    case refusal
    /// The system throttled requests (e.g. on low power); try again later.
    case rateLimited
    /// Language or locale not supported by the model.
    case unsupportedLanguage
    /// The answer could not be decoded into the expected structure.
    case decodingFailed
    /// Anything else; `reason` is a type/case name or "domain code" only – never message text.
    case generationFailed(reason: String)
}

/// Abstraction of the LLM stage, so the capture engine can be tested with a fake.
public protocol LLMClassifying: Sendable {
    /// Classifies one context. Throws ``LLMClassifierError`` or `CancellationError`.
    func classify(_ request: LLMClassificationRequest) async throws -> Classification
}
