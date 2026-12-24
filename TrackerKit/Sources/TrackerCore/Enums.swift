import Foundation

/// How a category counts towards productivity.
public enum Productivity: String, Codable, Sendable, CaseIterable {
    case productive
    case neutral
    case distracting
}

/// Whether an activity belongs to work or private life.
public enum Scope: String, Codable, Sendable, CaseIterable {
    case work
    case personal
    case unknown
}

/// Kind of work inside a project – used for statistics.
public enum ActivityType: String, Codable, Sendable, CaseIterable {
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

    /// German display name.
    public var displayName: String {
        switch self {
        case .implementation: "Implementation"
        case .meeting: "Meeting"
        case .meetingPrep: "Meeting Prep"
        case .meetingFollowUp: "Meeting Follow-up"
        case .communication: "Communication"
        case .research: "Research"
        case .planning: "Planning"
        case .admin: "Admin"
        case .learning: "Learning"
        case .consumption: "Consumption"
        case .other: "Other"
        }
    }

    /// The activity implied by one of the old fixed categories (used by the migration and as a fallback).
    public static func implied(byCategory categoryID: String) -> ActivityType {
        switch categoryID {
        case "coding", "design", "documents", "ai": .implementation
        case "meetings": .meeting
        case "communication": .communication
        case "planning": .planning
        case "research": .research
        case "finance", "system": .admin
        case "entertainment", "social": .consumption
        default: .other
        }
    }
}

/// Which stage of the classification pipeline produced a result.
/// Ordered from strongest to weakest (see docs/09-implementation-plan.md, section 3).
public enum ClassificationSource: String, Codable, Sendable, CaseIterable {
    case privacyZone
    case manual
    case userRule
    case learnedRule
    case contextRule
    case projectRule
    case builtInRule
    case llm
    case fallback
}

/// Final state of a stretch of time in the day timeline (docs/09-implementation-plan.md, section 2).
public enum TimeState: String, Codable, Sendable, CaseIterable {
    /// Productive or neutral work activity with input (or background work / meeting).
    case work
    /// Microphone/camera in use together with a meeting app.
    case meeting
    /// Non-work app/site for more than `distractionThreshold`.
    case distraction
    /// Private but not distracting (private mail, private notes …).
    case personal
    /// No input for longer than the idle threshold.
    case away
    /// Long distraction, long absence or lock/sleep between two work phases.
    case pause
    /// Before work start or after work end ("Freizeit").
    case offDuty
    /// Mac off/asleep or tracker not running, outside of a work phase.
    case offline
}
