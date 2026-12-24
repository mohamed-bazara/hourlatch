import Foundation
import TrackerCore

/// German display names for the time-model enums (used by the CSV export, usable by the UI).
public enum TimeModelLabels {
    public static func name(of state: TimeState) -> String {
        switch state {
        case .work: "Work"
        case .meeting: "Meeting"
        case .distraction: "Distraction"
        case .personal: "Personal"
        case .away: "Away"
        case .pause: "Break"
        case .offDuty: "Leisure"
        case .offline: "Offline"
        }
    }

    public static func name(of activity: ActivityType) -> String {
        activity.displayName
    }

    public static func name(of scope: Scope) -> String {
        switch scope {
        case .work: "Work"
        case .personal: "Personal"
        case .unknown: "Unknown"
        }
    }

    public static func name(of productivity: Productivity) -> String {
        switch productivity {
        case .productive: "productive"
        case .neutral: "neutral"
        case .distracting: "distracting"
        }
    }

    public static func name(of source: ClassificationSource) -> String {
        switch source {
        case .privacyZone: "Privacy zone"
        case .manual: "Manual"
        case .userRule: "Custom rule"
        case .learnedRule: "Learned rule"
        case .contextRule: "Context rule"
        case .projectRule: "Project rule"
        case .builtInRule: "Default rule"
        case .llm: "Local AI"
        case .fallback: "Fallback"
        }
    }

    /// Category name for a category ID ("Other" for unknown IDs).
    public static func categoryName(_ id: String) -> String {
        BuiltInCategory.definition(for: id).name
    }

    /// Display name for work without a project.
    public static let noProject = "(no project)"
}
