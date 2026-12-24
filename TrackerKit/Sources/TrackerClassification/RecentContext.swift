import Foundation
import TrackerCore

/// What happened recently. Maintained by the app (call `note` for the frontmost context on every sample) and
/// passed to `RuleEngine.classify` – e.g. localhost is attributed to the code project used in the last 30 min.
public struct RecentContext: Sendable, Equatable {
    /// A code project seen in an editor/terminal at a given time.
    public struct CodeProject: Sendable, Equatable, Hashable {
        public var name: String
        public var at: Date

        public init(name: String, at: Date) {
            self.name = name
            self.at = at
        }
    }

    /// Last project worked on in a coding app in front (VS Code, Cursor, Terminal …), with the time it was
    /// last seen in front.
    public var lastCodeProject: CodeProject?
    /// Last project of a background coding agent (Claude Code). Only used when no foreground code project
    /// falls inside the attribution window: the editor the user just used wins over an agent in the background.
    public var lastBackgroundCodeProject: CodeProject?
    /// Organization of the last work classification (context for the LLM / UI).
    public var lastWorkOrganization: String?
    /// Title of the calendar event running right now (RAM only, matched against ``Project/calendarKeywords``).
    public var calendarEventTitle: String?
    /// The moment of the classification.
    public var now: Date

    public init(
        lastCodeProject: CodeProject? = nil,
        lastBackgroundCodeProject: CodeProject? = nil,
        lastWorkOrganization: String? = nil,
        calendarEventTitle: String? = nil,
        now: Date = Date()
    ) {
        self.lastCodeProject = lastCodeProject
        self.lastBackgroundCodeProject = lastBackgroundCodeProject
        self.lastWorkOrganization = lastWorkOrganization
        self.calendarEventTitle = calendarEventTitle
        self.now = now
    }

    /// The code project used within `window` seconds before `now`: the last one in front, otherwise the
    /// last background agent's project.
    public func codeProject(within window: TimeInterval) -> CodeProject? {
        if let project = lastCodeProject, now.timeIntervalSince(project.at) <= window { return project }
        if let project = lastBackgroundCodeProject, now.timeIntervalSince(project.at) <= window { return project }
        return nil
    }

    /// Updates the context from a classification of the frontmost window. Coding contexts with a project hint
    /// (never localhost itself, so attribution cannot keep itself alive) update `lastCodeProject`. Call it on
    /// every sample, so the time is the last use, not the start of the segment.
    public mutating func note(features: ContextFeatures, classification: Classification, at date: Date) {
        if date > now { now = date }
        guard !classification.isPrivacyZone else { return }
        if classification.categoryID == BuiltInCategory.coding.id,
           !features.isLocalhost,
           let hint = features.projectHint,
           classification.scope != .personal {
            noteCodeProject(classification.projectName ?? hint, at: date)
        }
        if classification.scope == .work, let organization = classification.organization {
            lastWorkOrganization = organization
        }
    }

    /// Records a code project used in front at `date` (newest wins).
    public mutating func noteCodeProject(_ name: String, at date: Date) {
        Self.record(name, at: date, into: &lastCodeProject)
        if date > now { now = date }
    }

    /// Records the project of a background coding agent (e.g. a Claude Code session on a known project).
    public mutating func noteBackgroundCodeProject(_ name: String, at date: Date) {
        Self.record(name, at: date, into: &lastBackgroundCodeProject)
        if date > now { now = date }
    }

    private static func record(_ name: String, at date: Date, into slot: inout CodeProject?) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let current = slot, current.at > date { return }
        slot = CodeProject(name: trimmed, at: date)
    }
}
