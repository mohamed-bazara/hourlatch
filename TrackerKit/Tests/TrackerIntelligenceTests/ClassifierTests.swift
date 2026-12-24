import Foundation
import FoundationModels
import Testing
import TrackerCore
@testable import TrackerIntelligence

@Suite("LocalLLMClassifier")
struct ClassifierTests {
    @Test func availabilityCallDoesNotCrash() {
        let availability = LocalLLMClassifier.availability
        #expect(!availability.displayDescription.isEmpty)
        #expect(availability.isAvailable == (availability == .available))
    }

    @Test func availabilityMapping() {
        #expect(LLMAvailability(.available) == .available)
        #expect(LLMAvailability(.unavailable(.appleIntelligenceNotEnabled)) == .appleIntelligenceDisabled)
        #expect(LLMAvailability(.unavailable(.deviceNotEligible)) == .deviceNotEligible)
        #expect(LLMAvailability(.unavailable(.modelNotReady)) == .modelNotReady)
    }

    @Test func generationErrorsAreMapped() {
        let context = LanguageModelSession.GenerationError.Context(debugDescription: "test")
        #expect(LocalLLMClassifier.isContextOverflow(LanguageModelSession.GenerationError.exceededContextWindowSize(context)))
        #expect(!LocalLLMClassifier.isContextOverflow(LanguageModelSession.GenerationError.guardrailViolation(context)))
        #expect(mapped(LanguageModelSession.GenerationError.guardrailViolation(context)) == .guardrailViolation)
        #expect(mapped(LanguageModelSession.GenerationError.exceededContextWindowSize(context)) == .contextWindowExceeded)
        #expect(mapped(LanguageModelSession.GenerationError.decodingFailure(context)) == .decodingFailed)
        #expect(mapped(LanguageModelSession.GenerationError.assetsUnavailable(context)) == .unavailable(.modelNotReady))
        #expect(mapped(CocoaError(.fileNoSuchFile)) == .generationFailed(reason: "NSCocoaErrorDomain 4"))
        #expect(LocalLLMClassifier.mapError(CancellationError()) is CancellationError)
    }

    @Test func languageModelErrorsAreMapped() {
        guard #available(macOS 27.0, *) else { return }
        let overflow = LanguageModelError.contextSizeExceeded(.init(contextSize: 4096, tokenCount: 5000, debugDescription: "test"))
        #expect(LocalLLMClassifier.isContextOverflow(overflow))
        #expect(mapped(overflow) == .contextWindowExceeded)
        #expect(mapped(LanguageModelError.guardrailViolation(.init(debugDescription: "test"))) == .guardrailViolation)
        #expect(mapped(LanguageModelError.timeout(.init(debugDescription: "test"))) == .timeout)
    }

    private func mapped(_ error: Error) -> LLMClassifierError? {
        LocalLLMClassifier.mapError(error) as? LLMClassifierError
    }
}

@Suite("Deadline")
struct DeadlineTests {
    @Test func returnsValueBeforeDeadline() async throws {
        let task = Task<Int, Error> { 42 }
        let value = try await Deadline.value(of: task, timeout: .seconds(5), timeoutError: LLMClassifierError.timeout)
        #expect(value == 42)
    }

    @Test func propagatesTaskError() async {
        let task = Task<Int, Error> { throw LLMClassifierError.refusal }
        await #expect(throws: LLMClassifierError.refusal) {
            try await Deadline.value(of: task, timeout: .seconds(5), timeoutError: LLMClassifierError.timeout)
        }
    }

    @Test func timesOutWithoutWaitingForAStubbornTask() async {
        // Ignores cancellation and would run for 3 s.
        let task = Task<Int, Error> {
            let end = Date().addingTimeInterval(3)
            while Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
            return 1
        }
        let clock = ContinuousClock()
        let start = clock.now
        await #expect(throws: LLMClassifierError.timeout) {
            try await Deadline.value(of: task, timeout: .milliseconds(100), timeoutError: LLMClassifierError.timeout)
        }
        #expect(clock.now - start < .seconds(1))
        #expect(task.isCancelled)
    }
}

/// Opt-in: `TRACKER_LLM_SMOKE=1 scripts/test-module.sh TrackerIntelligence` with Apple Intelligence available.
@Suite(
    "Live on-device model (TRACKER_LLM_SMOKE=1)",
    .enabled(if: ProcessInfo.processInfo.environment["TRACKER_LLM_SMOKE"] == "1" && LocalLLMClassifier.availability.isAvailable),
    .serialized
)
struct LiveLLMSmokeTests {
    private let classifier = LocalLLMClassifier()

    private func classify(_ request: LLMClassificationRequest, label: String) async throws -> Classification {
        let clock = ContinuousClock()
        let start = clock.now
        let result = try await classifier.classify(request)
        let elapsed = clock.now - start
        // Fixed test data only – no user content is printed.
        print("LLM smoke [\(label)]: \(elapsed) → category=\(result.categoryID) scope=\(result.scope.rawValue) project=\(result.projectName ?? "-") activity=\(result.activityType.rawValue) confidence=\(result.confidence) review=\(result.needsReview) topic=\(result.topic ?? "-")")
        return result
    }

    @Test(.timeLimit(.minutes(1)))
    func funnyCatsVideoIsDistraction() async throws {
        // No domain on purpose: the result must come from the model, not from the YouTube rule.
        let request = LLMClassificationRequest(
            appName: "Safari",
            bundleID: "com.apple.Safari",
            windowTitle: "YouTube - Funny cats",
            knownProjects: [KnownProject(name: "client-x", organization: "Agency")]
        )
        let result = try await classify(request, label: "YouTube cats")
        #expect(result.productivity == .distracting)
        #expect(result.source == .llm)
    }

    @Test(.timeLimit(.minutes(1)))
    func codeEditorIsWorkOnProject() async throws {
        let request = LLMClassificationRequest(
            appName: "Code",
            bundleID: "com.microsoft.VSCode",
            windowTitle: "checkout.ts — client-x",
            recentContext: ["VS Code · project client-x · 2 min ago"],
            knownProjects: [KnownProject(name: "client-x", organization: "Agency"), KnownProject(name: "Products Website", organization: "Products")]
        )
        let result = try await classify(request, label: "VS Code")
        #expect(result.scope == .work)
        #expect(result.categoryID == "coding")
    }

    @Test(.timeLimit(.minutes(1)))
    func unclearResearchInWorkProfile() async throws {
        let request = LLMClassificationRequest(
            appName: "Safari",
            bundleID: "com.apple.Safari",
            windowTitle: "Solar storage comparison 2026: the best home batteries",
            domain: "pv-magazine.de",
            urlPath: "/vergleich/solarspeicher",
            profileScope: .work,
            profileOrganization: "Agency",
            knownProjects: [KnownProject(name: "client-x", organization: "Agency")]
        )
        let result = try await classify(request, label: "Research")
        #expect(result.scope == .work)
    }
}
