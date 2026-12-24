import Charts
import SwiftUI
import TrackerCore
import TrackerTimeModel

// MARK: - Area detail

/// One area: its time and the time per project.
struct AreaDetailView: View {
    let engine: TrackerEngine
    /// `nil` = "Unassigned".
    let areaID: Int64?
    let overview: AreaOverview?
    @Binding var sheet: AreaSheet?
    @Binding var path: [AreaRoute]
    @State private var allTime = false

    var body: some View {
        let area = engine.area(id: areaID)
        let week = AreaFormat.thisWeek
        ScrollView {
            if let overview {
                let range: DateInterval? = allTime ? nil : week
                let projects = overview.projectTimes(area: areaID, in: range)
                let largest = projects.first?.time ?? 1
                VStack(alignment: .leading, spacing: 20) {
                    MetricRow {
                        MetricTile(
                            title: "This Week", systemImage: "calendar", tint: Palette.color(for: area),
                            value: Format.durationOrDash(overview.time(area: areaID, in: week)),
                            detail: Format.dayRange(week)
                        )
                        MetricTile(
                            title: "Total", systemImage: "clock.fill",
                            value: Format.durationOrDash(overview.time(area: areaID)),
                            detail: "since recording began"
                        )
                        MetricTile(
                            title: "Projects", systemImage: "folder.fill",
                            value: "\(engine.projects.filter { !$0.isArchived && $0.areaID == areaID }.count)",
                            detail: area.map(AreaFormat.description) ?? "no area"
                        )
                    }

                    Card("By Project", subtitle: allTime ? "All Time" : "This Week") {
                        Picker("Period", selection: $allTime) {
                            Text("Week").tag(false)
                            Text("Total").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    } content: {
                        if projects.isEmpty {
                            EmptyHint(text: allTime ? "No time recorded yet" : "No time this week yet")
                        } else {
                            VStack(alignment: .leading, spacing: 12) {
                                ForEach(projects, id: \.name) { item in
                                    let project = item.name.flatMap { name in engine.projects.first { $0.name == name } }
                                    HoverRow {
                                        if let id = project?.id { path.append(.project(id)) }
                                    } content: {
                                        RankedBarRow(
                                            title: project?.displayName ?? item.name ?? "No Project",
                                            value: Format.duration(item.time),
                                            fraction: item.time / max(1, largest),
                                            color: project.map { Palette.color(for: $0, area: area) } ?? Palette.color(for: area).opacity(0.5)
                                        )
                                    }
                                    .disabled(project == nil)
                                    .padding(.horizontal, -8)
                                }
                            }
                        }
                    }
                }
                .padding(24)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .navigationTitle(area?.name ?? Area.unassignedName)
        .navigationSubtitle(area.map(AreaFormat.description) ?? "")
        .toolbar {
            if let area {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        sheet = .editArea(area)
                    } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                    .help("Edit Area")
                    Button {
                        sheet = .newProject(areaID: area.id)
                    } label: {
                        Label("New Project", systemImage: "plus")
                    }
                    .help("Create a project in this area")
                }
            }
        }
    }
}

// MARK: - Project detail

/// One project: total and weekly time, activities, top topics and meetings.
struct ProjectOverviewDetail: View {
    let engine: TrackerEngine
    let projectID: Int64
    let overview: AreaOverview?
    @Binding var sheet: AreaSheet?

    var body: some View {
        let project = engine.projects.first { $0.id == projectID }
        Group {
            if let project, let overview {
                content(project: project, area: engine.area(id: project.areaID), overview: overview)
            } else if project == nil {
                ContentUnavailableView("Project not found", systemImage: "folder")
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(project?.displayName ?? "Project")
        .navigationSubtitle(project.map { engine.area(id: $0.areaID)?.name ?? Area.unassignedName } ?? "")
        .toolbar {
            if let project {
                ToolbarItemGroup(placement: .primaryAction) {
                    if !project.isCatchAll {
                        Menu {
                            ProjectMenu(engine: engine, project: project, sheet: $sheet)
                        } label: {
                            Label("More", systemImage: "ellipsis.circle")
                        }
                        .help("Move, archive")
                    }
                    Button {
                        sheet = .editProject(project)
                    } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                    .help("Edit Project")
                }
            }
        }
    }

    private func content(project: Project, area: Area?, overview: AreaOverview) -> some View {
        let total = overview.time(project: project.name)
        let week = AreaFormat.thisWeek
        let meetings = overview.meetingCount(project: project.name)
        let span = overview.span(project: project.name)
        let color = Palette.color(for: project, area: area)
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                MetricRow {
                    MetricTile(title: "Total", systemImage: "clock.fill", tint: color, value: Format.durationOrDash(total),
                               detail: span.map { Format.dayRange(first: $0.first, last: $0.last) } ?? " ")
                    MetricTile(title: "This Week", systemImage: "calendar",
                               value: Format.durationOrDash(overview.time(project: project.name, in: week)),
                               detail: Format.dayRange(week))
                    MetricTile(title: "Meetings", systemImage: "person.2.fill", tint: Palette.color(for: TimeState.meeting),
                               value: meetings > 0 ? "\(meetings)" : "–",
                               detail: meetings > 0 ? Format.duration(overview.activities(project: project.name).first { $0.activity == .meeting }?.time ?? 0) : nil)
                }
                ProjectWeeksCard(weeks: weeks(project: project, overview: overview), color: color)
                CardRow {
                    ProjectActivitiesCard(activities: overview.activities(project: project.name), total: total)
                    ProjectTopicsCard(topics: overview.topics(project: project.name), color: color)
                }
                if project.hasDetectionHints {
                    DetectionSummaryCard(project: project)
                }
            }
            .padding(24)
        }
    }

    /// The last twelve weeks (including this one).
    private func weeks(project: Project, overview: AreaOverview) -> [(week: Date, time: TimeInterval)] {
        let calendar = Format.calendar
        let thisWeek = AreaFormat.thisWeek
        var start = calendar.date(byAdding: .weekOfYear, value: -11, to: thisWeek.start) ?? thisWeek.start
        // A young project: start at its first week (at least four weeks shown, so one bar is not a wall).
        if let first = overview.span(project: project.name)?.first {
            let minimum = calendar.date(byAdding: .weekOfYear, value: -3, to: thisWeek.start) ?? thisWeek.start
            start = max(start, min(first, minimum))
        }
        return overview.weeks(project: project.name, calendar: calendar, in: DateInterval(start: start, end: thisWeek.end))
    }
}

private struct ProjectWeeksCard: View {
    let weeks: [(week: Date, time: TimeInterval)]
    let color: Color
    @State private var selection: Date?

    var body: some View {
        let selected = selection.flatMap { date in
            weeks.first { Format.calendar.isDate($0.week, equalTo: date, toGranularity: .weekOfYear) }
        }
        Card("Hours per Week", subtitle: "Up to 12 weeks") {
            Chart {
                ForEach(weeks, id: \.week) { item in
                    BarMark(
                        x: .value("Week", item.week, unit: .weekOfYear),
                        y: .value("Hours", Format.hours(item.time))
                    )
                    .foregroundStyle(color)
                    .cornerRadius(3)
                }
                if let selected {
                    RuleMark(x: .value("Week", selected.week, unit: .weekOfYear))
                        .foregroundStyle(.clear)
                        .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                            ChartTooltip {
                                Text("Week of \(Format.dayMonth(selected.week))").fontWeight(.semibold)
                                Text(Format.durationOrDash(selected.time)).monospacedDigit()
                            }
                        }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .weekOfYear, count: weeks.count > 6 ? 2 : 1)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let date = value.as(Date.self) { Text(Format.dayMonth(date)) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let hours = value.as(Double.self) { Text(Format.axisDuration(hours)) }
                    }
                }
            }
            .chartXSelection(value: $selection)
            .environment(\.calendar, Format.calendar)
            .frame(height: 180)
        }
    }
}

private struct ProjectActivitiesCard: View {
    let activities: [ActivityTime]
    let total: TimeInterval

    var body: some View {
        Card("Activities", subtitle: "What the time was used for") {
            if activities.isEmpty {
                EmptyHint(text: "No time recorded yet")
            } else {
                let largest = activities.first?.time ?? 1
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(activities) { item in
                        RankedBarRow(
                            title: item.name,
                            value: "\(Format.duration(item.time)) · \(InsightsFormat.percent(item.time / max(1, total)))",
                            fraction: item.time / max(1, largest),
                            color: Palette.color(for: item.activity)
                        )
                    }
                }
            }
        }
    }
}

private struct ProjectTopicsCard: View {
    let topics: [(topic: String, time: TimeInterval)]
    let color: Color

    var body: some View {
        Card("Topics", subtitle: "Briefly summarized, without names") {
            if topics.isEmpty {
                EmptyHint(text: "No topics yet", systemImage: "text.bubble")
            } else {
                let largest = topics.first?.time ?? 1
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(topics, id: \.topic) { item in
                        RankedBarRow(
                            title: item.topic,
                            value: Format.duration(item.time),
                            fraction: item.time / max(1, largest),
                            color: color.opacity(0.7)
                        )
                    }
                }
            }
        }
    }
}

/// What the app recognizes the project by (read-only; edit in the sheet).
private struct DetectionSummaryCard: View {
    let project: Project

    var body: some View {
        Card("Detection", subtitle: "How the app recognizes the project") {
            VStack(alignment: .leading, spacing: 8) {
                line("Keywords", "text.magnifyingglass", project.keywords)
                line("Folders", "folder", project.folders.map { ($0 as NSString).abbreviatingWithTildeInPath })
                line("Domains", "globe", project.domains)
                line("Calendar", "calendar", project.calendarKeywords)
                if let notes = project.notes, !notes.isEmpty {
                    line("Description", "text.alignleft", [notes])
                }
            }
        }
    }

    @ViewBuilder
    private func line(_ title: String, _ symbol: String, _ values: [String]) -> some View {
        if !values.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(title, systemImage: symbol)
                    .foregroundStyle(.secondary)
                    .frame(width: 130, alignment: .leading)
                Text(values.joined(separator: ", "))
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            .font(.callout)
        }
    }
}
