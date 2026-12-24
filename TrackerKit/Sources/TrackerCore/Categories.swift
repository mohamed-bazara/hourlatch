import Foundation

public struct CategoryDefinition: Codable, Sendable, Hashable, Identifiable {
    /// Stable slug, e.g. "coding". Stored in the database.
    public var id: String
    /// German display name.
    public var name: String
    public var productivity: Productivity
    public var colorHex: String

    public init(id: String, name: String, productivity: Productivity, colorHex: String) {
        self.id = id
        self.name = name
        self.productivity = productivity
        self.colorHex = colorHex
    }
}

/// The fixed category set. IDs are referenced by rules and stored in the database – never rename an ID.
public enum BuiltInCategory {
    public static let coding = CategoryDefinition(id: "coding", name: "Coding", productivity: .productive, colorHex: "#3B82F6")
    public static let ai = CategoryDefinition(id: "ai", name: "AI Assistance", productivity: .productive, colorHex: "#8B5CF6")
    public static let meetings = CategoryDefinition(id: "meetings", name: "Meetings", productivity: .productive, colorHex: "#F59E0B")
    public static let communication = CategoryDefinition(id: "communication", name: "Communication", productivity: .neutral, colorHex: "#06B6D4")
    public static let planning = CategoryDefinition(id: "planning", name: "Planning & Notes", productivity: .productive, colorHex: "#10B981")
    public static let documents = CategoryDefinition(id: "documents", name: "Documents & Office", productivity: .productive, colorHex: "#6366F1")
    public static let design = CategoryDefinition(id: "design", name: "Design", productivity: .productive, colorHex: "#EC4899")
    public static let research = CategoryDefinition(id: "research", name: "Research", productivity: .neutral, colorHex: "#14B8A6")
    public static let finance = CategoryDefinition(id: "finance", name: "Finance & Admin", productivity: .neutral, colorHex: "#84CC16")
    public static let system = CategoryDefinition(id: "system", name: "Files & System", productivity: .neutral, colorHex: "#9CA3AF")
    public static let entertainment = CategoryDefinition(id: "entertainment", name: "Entertainment", productivity: .distracting, colorHex: "#EF4444")
    public static let social = CategoryDefinition(id: "social", name: "Social Media", productivity: .distracting, colorHex: "#F97316")
    public static let personal = CategoryDefinition(id: "personal", name: "Personal", productivity: .neutral, colorHex: "#A78BFA")
    public static let other = CategoryDefinition(id: "other", name: "Other", productivity: .neutral, colorHex: "#D1D5DB")

    public static let all: [CategoryDefinition] = [
        coding, ai, meetings, communication, planning, documents, design,
        research, finance, system, entertainment, social, personal, other,
    ]

    public static func definition(for id: String) -> CategoryDefinition {
        all.first { $0.id == id } ?? other
    }
}
