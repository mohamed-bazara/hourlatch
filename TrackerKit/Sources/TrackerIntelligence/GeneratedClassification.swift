import FoundationModels
import TrackerCore

// Guided-generation schema for the on-device model. Property order is generation order:
// the topic comes first so the model "names" the activity before it decides.

@Generable(description: "Classification of the current screen activity")
struct GeneratedClassification {
    @Guide(description: "Short topic in English, at most 5 words, e.g. \"Research: solar storage\". No names, email addresses, numbers or URLs.")
    var topic: String

    @Guide(description: "Exact name from \"Areas\", or empty if none fits")
    var areaName: String

    @Guide(description: "ID of the category from the list in the instructions", .anyOf(PromptComposer.categoryIDs))
    var categoryID: String

    @Guide(description: "work = work, personal = private or distraction")
    var scope: GeneratedScope

    @Guide(description: "true if the activity is a distraction (entertainment, social media, YouTube, Spotify in the foreground)")
    var isDistraction: Bool

    @Guide(description: "Exact name from \"Known projects\", the catch-all name for unclear research, or empty")
    var projectName: String

    @Guide(description: "Kind of activity")
    var activityType: GeneratedActivityType

    @Guide(description: "Confidence of the classification from 0 to 100", .range(0...100))
    var confidence: Int
}

@Generable
enum GeneratedScope {
    case work
    case personal
}

/// Mirrors `TrackerCore.ActivityType`.
@Generable
enum GeneratedActivityType {
    case implementation
    case meeting
    case meetingPrep
    case meetingFollowUp
    case communication
    case research
    case planning
    case admin
    case learning
    case consumption
    case other
}

extension GeneratedScope {
    var scope: Scope {
        switch self {
        case .work: .work
        case .personal: .personal
        }
    }
}

extension GeneratedActivityType {
    var activityType: ActivityType {
        switch self {
        case .implementation: .implementation
        case .meeting: .meeting
        case .meetingPrep: .meetingPrep
        case .meetingFollowUp: .meetingFollowUp
        case .communication: .communication
        case .research: .research
        case .planning: .planning
        case .admin: .admin
        case .learning: .learning
        case .consumption: .consumption
        case .other: .other
        }
    }
}

extension GeneratedClassification {
    /// Plain value for validation and mapping.
    var answer: LLMAnswer {
        LLMAnswer(
            categoryID: categoryID,
            areaName: areaName,
            scope: scope.scope,
            isDistraction: isDistraction,
            projectName: projectName,
            activityType: activityType.activityType,
            topic: topic,
            confidence: confidence
        )
    }
}
