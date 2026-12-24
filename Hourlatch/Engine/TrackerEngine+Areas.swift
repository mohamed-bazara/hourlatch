import Foundation
import TrackerCore
import TrackerStorage
import TrackerTimeModel

/// A change on "Areas & Projects" that was refused, with a short message for the sheet.
struct ManagementError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }

    static let emptyName = ManagementError(message: "Please enter a name.")
    static let duplicateArea = ManagementError(message: "An area with this name already exists.")
    static let duplicateProject = ManagementError(message: "A project with this name already exists.")
    static let areaHasTime = ManagementError(
        message: "Time has already been recorded for this area. You can archive it, but not delete it."
    )
    static let fixedProject = ManagementError(message: "“Other” is a fixed part of its area.")
    static let failed = ManagementError(message: "The change could not be saved.")
}

// MARK: - Areas and projects ("Areas & Projects", docs/11 step 3)

extension TrackerEngine {
    /// Active areas in their display order.
    var activeAreas: [Area] {
        areas.filter { !$0.isArchived }.sorted { ($0.sortOrder, $0.id ?? 0) < ($1.sortOrder, $1.id ?? 0) }
    }

    func area(id: Int64?) -> Area? {
        guard let id else { return nil }
        return areas.first { $0.id == id }
    }

    // MARK: Areas

    @discardableResult
    func createArea(name: String, colorHex: String, symbol: String, kind: Scope, productivity: Productivity) throws -> Area {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ManagementError.emptyName }
        guard !areas.contains(where: { Self.sameName($0.name, trimmed) }) else { throw ManagementError.duplicateArea }
        let area = Area(name: trimmed, colorHex: colorHex, symbol: symbol, kind: kind, productivity: productivity, createdAt: Date())
        let stored: Area
        do {
            stored = try database.insertArea(area)
        } catch {
            report(error)
            throw ManagementError.failed
        }
        areasChanged()
        return stored
    }

    /// Saves name, color, symbol, kind and productivity. The legacy organization of the area's projects follows
    /// (the area name for a work area, else none), so rules and the local AI see the same.
    func updateArea(_ area: Area) throws {
        guard let id = area.id, let previous = self.area(id: id) else { throw ManagementError.failed }
        var changed = area
        changed.name = area.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !changed.name.isEmpty else { throw ManagementError.emptyName }
        guard !areas.contains(where: { $0.id != id && Self.sameName($0.name, changed.name) }) else {
            throw ManagementError.duplicateArea
        }
        guard changed != previous else { return }
        do {
            try database.updateArea(changed)
            if changed.name != previous.name || changed.kind != previous.kind {
                let organization = changed.kind == .work ? changed.name : nil
                for project in projects where project.areaID == id && project.organization != organization {
                    var updated = project
                    updated.organization = organization
                    try database.updateProject(updated)
                }
            }
        } catch {
            report(error)
            throw ManagementError.failed
        }
        if changed.name != previous.name {
            renameOrganizationInSettings(from: previous.name, to: changed.name)
        }
        reloadRules()
        areasChanged()
    }

    /// Settings that name an area as organization (default work organization, browser profiles, accounts)
    /// follow its rename, so profiles and new folder projects keep finding the area.
    private func renameOrganizationInSettings(from old: String, to new: String) {
        func same(_ value: String?) -> Bool { value.map { Self.sameName($0, old) } ?? false }
        updateSettings { settings in
            if same(settings.defaultWorkOrganization) { settings.defaultWorkOrganization = new }
            for index in settings.browserProfiles.indices where same(settings.browserProfiles[index].organization) {
                settings.browserProfiles[index].organization = new
            }
            for index in settings.accountRules.indices where same(settings.accountRules[index].organization) {
                settings.accountRules[index].organization = new
            }
        }
    }

    /// Settings that name a project (catch-all project, browser profile default projects) follow its rename.
    private func renameProjectInSettings(from old: String, to new: String) {
        func same(_ value: String?) -> Bool { value.map { Self.sameName($0, old) } ?? false }
        updateSettings { settings in
            if same(settings.fallbackProjectName) { settings.fallbackProjectName = new }
            for index in settings.browserProfiles.indices where same(settings.browserProfiles[index].defaultProject) {
                settings.browserProfiles[index].defaultProject = new
            }
        }
    }

    func setArchived(_ archived: Bool, for area: Area) {
        guard let id = area.id, area.isArchived != archived else { return }
        do {
            try database.setAreaArchived(id: id, archived)
        } catch {
            report(error)
        }
        areasChanged()
    }

    /// Whether time was recorded for the area (then it can only be archived).
    func hasRecordedTime(_ area: Area) -> Bool {
        guard let id = area.id else { return false }
        return (try? database.hasRecordedTime(areaID: id)) ?? true
    }

    /// Deletes an area without recorded time; its projects become "Unassigned".
    func deleteArea(_ area: Area) throws {
        guard let id = area.id else { return }
        guard !hasRecordedTime(area) else { throw ManagementError.areaHasTime }
        do {
            try database.deleteArea(id: id)
        } catch {
            report(error)
            throw ManagementError.failed
        }
        reloadRules()
        areasChanged()
    }

    /// Reorders the active areas (drag & drop); archived ones keep their place after them.
    func moveAreas(fromOffsets source: IndexSet, toOffset destination: Int) {
        let active = activeAreas
        // Same semantics as SwiftUI's `move(fromOffsets:toOffset:)`.
        let moving = source.filter { active.indices.contains($0) }.map { active[$0] }
        var ordered = active.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let insertAt = destination - source.filter { $0 < destination }.count
        ordered.insert(contentsOf: moving, at: max(0, min(insertAt, ordered.count)))
        let archived = areas.filter(\.isArchived).sorted { $0.sortOrder < $1.sortOrder }
        do {
            try database.reorderAreas((ordered + archived).compactMap(\.id))
        } catch {
            report(error)
        }
        areasChanged()
    }

    // MARK: Projects

    /// Stores a new project (name and area are enough; detection hints optional).
    @discardableResult
    func createProject(_ project: Project) throws -> Project {
        var new = project
        new.name = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.name.isEmpty else { throw ManagementError.emptyName }
        guard !projects.contains(where: { Self.sameName($0.name, new.name) }) else { throw ManagementError.duplicateProject }
        new.organization = organization(forArea: new.areaID)
        new.createdAt = Date()
        let stored: Project
        do {
            stored = try database.insertProject(new)
        } catch {
            report(error)
            throw ManagementError.failed
        }
        projectsChanged()
        return stored
    }

    /// Saves all fields of a project. A new area moves its recorded time along.
    func saveProject(_ project: Project) throws {
        guard let id = project.id, let previous = projects.first(where: { $0.id == id }) else { throw ManagementError.failed }
        var changed = project
        changed.name = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !changed.name.isEmpty else { throw ManagementError.emptyName }
        guard !projects.contains(where: { $0.id != id && Self.sameName($0.name, changed.name) }) else {
            throw ManagementError.duplicateProject
        }
        guard !previous.isCatchAll || (changed.name == previous.name && changed.areaID == previous.areaID && !changed.isArchived) else {
            throw ManagementError.fixedProject
        }
        changed.organization = changed.areaID == previous.areaID ? previous.organization : organization(forArea: changed.areaID)
        guard changed != previous else { return }
        do {
            if changed.areaID != previous.areaID {
                try database.moveProject(id: id, toArea: changed.areaID)
            }
            try database.updateProject(changed)
        } catch {
            report(error)
            throw ManagementError.failed
        }
        if !Self.sameName(changed.name, previous.name) {
            renameProjectInSettings(from: previous.name, to: changed.name)
        }
        // A correction of the open context still names the project as it was. Cached AI answers are mapped to
        // the project's current name and area when merged (RuleEngine.merging), storage maps an old name too.
        if var override = manualOverride, let name = override.classification.projectName, Self.sameName(name, previous.name) {
            override.classification.projectName = changed.name
            if override.classification.areaID == previous.areaID { override.classification.areaID = changed.areaID }
            manualOverride = override
        }
        // Rules follow renames and moves in storage.
        reloadRules()
        projectsChanged()
    }

    /// Moves a project to another area, with its recorded time.
    func moveProject(_ project: Project, toArea areaID: Int64?) {
        var changed = project
        changed.areaID = areaID
        try? saveProject(changed)
    }

    // MARK: Statistics

    /// Time per area and project over every recorded day, built off the main actor.
    func areaOverview() async throws -> AreaOverview {
        let database = self.database
        let settings = self.settings
        let now = Date()
        let work = Task.detached(priority: .userInitiated) {
            let today = DayBoundary.interval(containing: now, boundaryHour: settings.dayBoundaryHour)
            let first = try database.earliestSegmentStart()
                .map { DayBoundary.interval(containing: $0, boundaryHour: settings.dayBoundaryHour).start } ?? today.start
            let range = DateInterval(start: min(first, today.start), end: today.end)
            let timelines = try TrackerEngine.timelines(database: database, settings: settings, range: range, now: now)
            try Task.checkCancellation()
            return AreaOverview(
                timelines: timelines,
                projects: try database.projects(includeArchived: true),
                areas: try database.areas(includeArchived: true)
            )
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    // MARK: - Helpers

    /// Legacy organization of a project in this area: the area name for a work area, else none.
    func organization(forArea areaID: Int64?) -> String? {
        guard let area = area(id: areaID), area.kind == .work else { return nil }
        return area.name
    }

    private func areasChanged() {
        reloadAreas()
        reloadProjects()
        afterManagementChange()
    }

    private func projectsChanged() {
        reloadProjects()
        afterManagementChange()
    }

    private func afterManagementChange() {
        refreshToday()
        refreshReview()
        dataVersion += 1
    }

    private static func sameName(_ lhs: String, _ rhs: String) -> Bool {
        lhs.precomposedStringWithCanonicalMapping.compare(
            rhs.precomposedStringWithCanonicalMapping, options: [.caseInsensitive, .widthInsensitive]
        ) == .orderedSame
    }
}
