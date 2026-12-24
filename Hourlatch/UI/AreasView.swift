import Charts
import SwiftUI
import TrackerCore
import TrackerTimeModel

/// Where "Areas & Projects" navigates to.
enum AreaRoute: Hashable {
    /// `nil` = "Unassigned".
    case area(Int64?)
    case project(Int64)
}

/// An open editor sheet.
enum AreaSheet: Identifiable {
    case newArea
    case editArea(Area)
    case newProject(areaID: Int64?)
    case editProject(Project)

    var id: String {
        switch self {
        case .newArea: "new-area"
        case .editArea(let area): "area-\(area.id ?? -1)"
        case .newProject(let areaID): "new-project-\(areaID ?? -1)"
        case .editProject(let project): "project-\(project.id ?? -1)"
        }
    }
}

/// "Areas & Projects" (docs/11, step 3): areas with their projects and this week's hours; areas are
/// reordered by drag & drop; selecting an area or project opens its detail.
struct AreasView: View {
    let engine: TrackerEngine
    let model: AppModel
    @State private var overview: AreaOverview?
    @State private var loadError: String?
    @State private var path: [AreaRoute] = []
    @State private var sheet: AreaSheet?
    @State private var showsArchived = false

    var body: some View {
        NavigationStack(path: $path) {
            content
                .navigationTitle("Areas & Projects")
                .navigationSubtitle("This Week (\(Format.dayRange(AreaFormat.thisWeek)))")
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button {
                            model.isExportPresented = true
                        } label: {
                            Label("Export", systemImage: "square.and.arrow.up")
                        }
                        .help("Export as CSV (⌘E)")
                        Button {
                            sheet = .newArea
                        } label: {
                            Label("New Area", systemImage: "rectangle.stack.badge.plus")
                        }
                        .help("Create a new area")
                        Button {
                            sheet = .newProject(areaID: nil)
                        } label: {
                            Label("New Project", systemImage: "plus")
                        }
                        .help("Create a new project")
                    }
                }
                .navigationDestination(for: AreaRoute.self) { route in
                    switch route {
                    case .area(let id):
                        AreaDetailView(engine: engine, areaID: id, overview: overview, sheet: $sheet, path: $path)
                    case .project(let id):
                        ProjectOverviewDetail(engine: engine, projectID: id, overview: overview, sheet: $sheet)
                    }
                }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .newArea: AreaEditorSheet(engine: engine, area: nil)
            case .editArea(let area): AreaEditorSheet(engine: engine, area: area)
            case .newProject(let areaID): ProjectEditorSheet(engine: engine, project: nil, areaID: areaID)
            case .editProject(let project): ProjectEditorSheet(engine: engine, project: project, areaID: project.areaID)
            }
        }
        .onAppear(perform: openRequestedProject)
        .onChange(of: model.requestedProject) { openRequestedProject() }
        .onChange(of: overview) { openRequestedProject() }
        .task(id: LoadKey(version: engine.dataVersion, minute: refreshBucket, boundary: engine.settings.dayBoundaryHour)) {
            await load()
        }
    }

    @ViewBuilder
    private var content: some View {
        if let loadError, overview == nil {
            ContentUnavailableView("The areas could not be loaded", systemImage: "exclamationmark.triangle", description: Text(loadError))
        } else {
            AreaList(engine: engine, overview: overview, showsArchived: $showsArchived, sheet: $sheet, path: $path)
        }
    }

    /// Reload about every five minutes while visible (the running day grows), and on every data change.
    private var refreshBucket: Int {
        Int((engine.today?.evaluatedUntil.timeIntervalSince1970 ?? 0) / 300)
    }

    private func openRequestedProject() {
        guard let request = model.requestedProject, let overview else { return }
        let target: Project? = switch request {
        case .largest:
            engine.projects.filter { !$0.isArchived }.max { overview.time(project: $0.name) < overview.time(project: $1.name) }
        case .named(let name):
            engine.projects.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
        }
        if let id = target?.id {
            path = [.project(id)]
        }
        model.requestedProject = nil
    }

    private func load() async {
        do {
            let result = try await engine.areaOverview()
            guard !Task.isCancelled else { return }
            overview = result
            loadError = nil
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            loadError = engineErrorText(error)
        }
    }

    private struct LoadKey: Equatable {
        var version: Int
        var minute: Int
        var boundary: Int
    }
}

// MARK: - Formatting

enum AreaFormat {
    /// The current calendar week (Monday to Sunday).
    static var thisWeek: DateInterval {
        Format.calendar.dateInterval(of: .weekOfYear, for: Date()) ?? DateInterval(start: Date(), duration: 7 * 86_400)
    }

    static func kindName(_ kind: Scope) -> String {
        kind == .work ? "Work" : "Personal"
    }

    static func productivityName(_ productivity: Productivity) -> String {
        switch productivity {
        case .productive: "productive"
        case .neutral: "neutral"
        case .distracting: "distracting"
        }
    }

    /// "Work · productive"
    static func description(_ area: Area) -> String {
        "\(kindName(area.kind)) · \(productivityName(area.productivity))"
    }

    /// Hours or a quiet dash.
    static func hours(_ time: TimeInterval) -> String {
        time >= 60 ? Format.duration(time) : "–"
    }
}

// MARK: - List

private struct AreaList: View {
    let engine: TrackerEngine
    let overview: AreaOverview?
    @Binding var showsArchived: Bool
    @Binding var sheet: AreaSheet?
    @Binding var path: [AreaRoute]

    var body: some View {
        let week = AreaFormat.thisWeek
        let areas = engine.activeAreas
        let archived = engine.areas.filter(\.isArchived)
        List {
            Section {
                ForEach(areas) { area in
                    AreaSection(
                        engine: engine,
                        area: area,
                        projects: projects(in: area.id),
                        overview: overview,
                        week: week,
                        sheet: $sheet,
                        path: $path
                    )
                }
                .onMove { source, destination in
                    engine.moveAreas(fromOffsets: source, toOffset: destination)
                }
            } footer: {
                Text(areas.isEmpty
                    ? "No active area yet – create one with “New Area”."
                    : "Drag areas to change their order.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            Section {
                UnassignedSection(
                    projects: projects(in: nil),
                    overview: overview,
                    week: week,
                    path: $path
                )
            }

            if !archived.isEmpty || engine.projects.contains(where: \.isArchived) {
                Section {
                    DisclosureGroup("Archived", isExpanded: $showsArchived) {
                        ForEach(archived) { area in
                            ArchivedRow(
                                title: area.name, symbol: area.symbol, color: Palette.color(for: area),
                                action: { engine.setArchived(false, for: area) }
                            )
                            // Projects of an archived area stay reachable (move them or restore the area).
                            ForEach(projects(in: area.id)) { project in
                                ProjectListRow(
                                    project: project,
                                    color: Palette.color(for: project, area: area),
                                    time: overview?.time(project: project.name, in: week) ?? 0,
                                    path: $path
                                )
                                .contextMenu { ProjectMenu(engine: engine, project: project, sheet: $sheet) }
                            }
                        }
                        ForEach(engine.projects.filter(\.isArchived)) { project in
                            ArchivedRow(
                                title: project.name, symbol: "folder", color: .secondary,
                                action: { engine.setArchived(false, for: project) }
                            )
                        }
                    }
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .overlay {
            if overview == nil {
                ProgressView().controlSize(.small)
            }
        }
    }

    private func projects(in areaID: Int64?) -> [Project] {
        engine.projects
            .filter { !$0.isArchived && $0.areaID == areaID }
            .sorted(by: Project.displayOrder)
    }
}

/// One area with its projects: header row and indented project rows.
private struct AreaSection: View {
    let engine: TrackerEngine
    let area: Area
    let projects: [Project]
    let overview: AreaOverview?
    let week: DateInterval
    @Binding var sheet: AreaSheet?
    @Binding var path: [AreaRoute]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HoverRow {
                path.append(.area(area.id))
            } content: {
                HStack(spacing: 10) {
                    AreaSymbol(symbol: area.symbol, color: Palette.color(for: area))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(area.name)
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        Text(AreaFormat.description(area))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 12)
                    Text(AreaFormat.hours(overview?.time(area: area.id, in: week) ?? 0))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .contextMenu { AreaMenu(engine: engine, area: area, sheet: $sheet) }

            ForEach(projects) { project in
                ProjectListRow(
                    project: project,
                    color: Palette.color(for: project, area: area),
                    time: overview?.time(project: project.name, in: week) ?? 0,
                    path: $path
                )
                .contextMenu { ProjectMenu(engine: engine, project: project, sheet: $sheet) }
            }

            Button {
                sheet = .newProject(areaID: area.id)
            } label: {
                Label("Add project", systemImage: "plus")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .padding(.leading, 44)
            .padding(.top, 2)
        }
        .padding(.vertical, 8)
    }
}

/// Time without area: projects without area and time that nothing assigned.
private struct UnassignedSection: View {
    let projects: [Project]
    let overview: AreaOverview?
    let week: DateInterval
    @Binding var path: [AreaRoute]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HoverRow {
                path.append(.area(nil))
            } content: {
                HStack(spacing: 10) {
                    AreaSymbol(symbol: "questionmark", color: Palette.unassigned)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Area.unassignedName)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text("Time that does not belong to an area yet")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 12)
                    Text(AreaFormat.hours(overview?.time(area: nil, in: week) ?? 0))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            ForEach(projects) { project in
                ProjectListRow(
                    project: project,
                    color: Palette.color(for: project, area: nil),
                    time: overview?.time(project: project.name, in: week) ?? 0,
                    path: $path
                )
            }
        }
        .padding(.vertical, 8)
        .moveDisabled(true)
    }
}

private struct ProjectListRow: View {
    let project: Project
    let color: Color
    let time: TimeInterval
    @Binding var path: [AreaRoute]

    var body: some View {
        HoverRow {
            if let id = project.id { path.append(.project(id)) }
        } content: {
            HStack(spacing: 10) {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
                    .frame(width: 28)
                Text(project.displayName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if project.hasDetectionHints {
                    Image(systemName: "sparkle.magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .help("Has detection hints")
                }
                Spacer(minLength: 12)
                Text(AreaFormat.hours(time))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .font(.callout)
        }
    }
}

private struct ArchivedRow: View {
    let title: String
    let symbol: String
    let color: Color
    let action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .frame(width: 28)
            Text(title)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Restore", action: action)
                .buttonStyle(.borderless)
                .font(.callout)
        }
        .padding(.vertical, 2)
    }
}

/// A clickable row with a quiet hover background.
struct HoverRow<Content: View>: View {
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            content()
                .padding(.vertical, 6)
                .padding(.horizontal, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(hovering ? Color.primary.opacity(0.05) : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// The area's SF Symbol on a soft tinted circle.
struct AreaSymbol: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 28

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(Circle().fill(color.opacity(0.15)))
            .accessibilityHidden(true)
    }
}

// MARK: - Menus

struct AreaMenu: View {
    let engine: TrackerEngine
    let area: Area
    @Binding var sheet: AreaSheet?

    var body: some View {
        Button("Edit…") { sheet = .editArea(area) }
        Button("Add Project…") { sheet = .newProject(areaID: area.id) }
        Divider()
        Button("Archive") { engine.setArchived(true, for: area) }
    }
}

struct ProjectMenu: View {
    let engine: TrackerEngine
    let project: Project
    @Binding var sheet: AreaSheet?

    var body: some View {
        Button("Edit…") { sheet = .editProject(project) }
        // Every area keeps its "Other".
        if !project.isCatchAll {
            Menu("Move to") {
                ForEach(engine.activeAreas) { area in
                    Button(area.name) { engine.moveProject(project, toArea: area.id) }
                        .disabled(area.id == project.areaID)
                }
                Divider()
                Button(Area.unassignedName) { engine.moveProject(project, toArea: nil) }
                    .disabled(project.areaID == nil)
            }
            Divider()
            Button("Archive") { engine.setArchived(true, for: project) }
        }
    }
}

extension Project {
    var hasDetectionHints: Bool {
        !keywords.isEmpty || !folders.isEmpty || !domains.isEmpty || !calendarKeywords.isEmpty
            || !(notes ?? "").isEmpty
    }
}
