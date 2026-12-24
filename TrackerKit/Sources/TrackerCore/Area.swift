import Foundation

/// A life or work area ("Area"), the main axis of the statistics (docs/11-areas.md).
/// Projects belong to an area; a segment without area counts as "Unassigned".
public struct Area: Sendable, Equatable, Hashable, Identifiable, Codable {
    public var id: Int64?
    /// Unique (case-insensitive), e.g. "Agency".
    public var name: String
    public var colorHex: String
    /// SF Symbol name.
    public var symbol: String
    /// `.work` or `.personal` (`.unknown` is treated as personal).
    public var kind: Scope
    /// How time in this area counts.
    public var productivity: Productivity
    public var sortOrder: Int
    public var isArchived: Bool
    public var createdAt: Date

    public init(
        id: Int64? = nil,
        name: String,
        colorHex: String,
        symbol: String,
        kind: Scope,
        productivity: Productivity,
        sortOrder: Int = 0,
        isArchived: Bool = false,
        createdAt: Date
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.symbol = symbol
        self.kind = kind
        self.productivity = productivity
        self.sortOrder = sortOrder
        self.isArchived = isArchived
        self.createdAt = createdAt
    }

    /// Display name of segments without area.
    public static let unassignedName = "Unassigned"
    /// Color of segments without area.
    public static let unassignedColorHex = "#9CA3AF"

    /// Name of the default area that collects entertainment and social media.
    public static let consumptionAreaName = "Personal Media"
    /// Name of that area in databases created while the app was German; still recognized, never written.
    public static let legacyConsumptionAreaName = "Privater Konsum"

    /// Areas created on first start (changeable by the user).
    public static func defaults(createdAt: Date) -> [Area] {
        [
            Area(name: "Agency", colorHex: "#12806C", symbol: "briefcase", kind: .work,
                 productivity: .productive, sortOrder: 0, createdAt: createdAt),
            Area(name: "Products", colorHex: "#3B82F6", symbol: "chart.line.uptrend.xyaxis", kind: .work,
                 productivity: .productive, sortOrder: 1, createdAt: createdAt),
            Area(name: "Personal Hobbies", colorHex: "#F59E0B", symbol: "paintpalette", kind: .personal,
                 productivity: .neutral, sortOrder: 2, createdAt: createdAt),
            Area(name: consumptionAreaName, colorHex: "#EF4444", symbol: "play.tv", kind: .personal,
                 productivity: .distracting, sortOrder: 3, createdAt: createdAt),
        ]
    }

    /// Colors handed out to areas created automatically (e.g. from an old organization name).
    public static let palette = ["#12806C", "#3B82F6", "#F59E0B", "#EF4444", "#8B5CF6", "#EC4899", "#14B8A6", "#84CC16"]
}
