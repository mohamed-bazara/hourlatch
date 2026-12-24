import Charts
import SwiftUI
import TrackerCore
import TrackerTimeModel

/// Names and colors of areas for the "Today" and "Week" views (docs/11), resolved once per render.
struct AreaLookup {
    let areas: [Int64: Area]
    let resolver: AreaResolver
    let projects: [String: Project]

    init(engine: TrackerEngine) {
        areas = Dictionary(engine.areas.compactMap { area in area.id.map { ($0, area) } }) { first, _ in first }
        resolver = AreaResolver(projects: engine.projects, areas: engine.areas)
        projects = Dictionary(engine.projects.map { ($0.name.lowercased(), $0) }) { first, _ in first }
    }

    func area(_ id: Int64?) -> Area? { id.flatMap { areas[$0] } }

    func name(_ id: Int64?) -> String { area(id)?.name ?? "Unassigned" }

    func color(_ id: Int64?) -> Color { Palette.color(for: area(id)) }

    /// Project name for the user ("Other" for every area's catch-all).
    func projectName(_ name: String?) -> String? { resolver.displayName(name) }

    func projectColor(_ name: String?, area id: Int64?) -> Color {
        guard let name, let project = projects[name.lowercased()] else { return color(id) }
        return Palette.color(for: project, area: area(id))
    }

    /// Legend entries for the given areas, in their order ("Unassigned" hatched).
    func legend(_ ids: [Int64?]) -> [ChartLegend.Entry] {
        ids.map { id in
            ChartLegend.Entry(name: name(id), color: color(id), unassigned: id == nil)
        }
    }
}

// MARK: - Day bar

/// "Day bar" (Today, docs/11): the day in area colors, with a thin lane of the time state below.
/// The pointer shows time, area, project, activity and state of the moment under it.
struct AreaDayChart: View {
    let timeline: DayTimeline
    let lookup: AreaLookup
    @State private var selection: Date?
    @Environment(\.colorScheme) private var colorScheme

    private struct Span: Identifiable {
        var start: Date
        var end: Date
        var areaID: Int64?
        var source: AreaSpan
        var id: Date { start }
    }

    var body: some View {
        if let range = DaySpan.range(of: timeline, padToHours: true) {
            let spans = timeline.areaSpans
                .filter { $0.end > range.start && $0.start < range.end && $0.duration > 0 }
                .map { span in
                    Span(
                        start: max(span.start, range.start), end: min(span.end, range.end),
                        areaID: lookup.resolver.area(segmentArea: span.areaID, projectName: span.projectName),
                        source: span
                    )
                }
            let blocks = DaySpan.blocks(of: timeline, in: range)
            let hoveredSpan = selection.flatMap { date in spans.first { $0.start <= date && date < $0.end } }
            let hoveredBlock = selection.flatMap { date in blocks.first { $0.start <= date && date < $0.end } }
            VStack(alignment: .leading, spacing: 10) {
                VStack(spacing: 3) {
                    Chart {
                        ForEach(spans) { span in
                            RectangleMark(
                                xStart: .value("Start", span.start),
                                xEnd: .value("End", span.end),
                                y: .value("Track", "Area"),
                                height: .ratio(1)
                            )
                            .foregroundStyle(Palette.fill(for: lookup.area(span.areaID), in: colorScheme))
                            .opacity(hoveredSpan == nil || hoveredSpan?.id == span.id ? 1 : 0.45)
                            .accessibilityLabel(Text(lookup.name(span.areaID)))
                            .accessibilityValue(Text(Format.timeRange(span.start, span.end)))
                        }
                    }
                    .chartXScale(domain: range.start ... range.end)
                    .chartXAxis(.hidden)
                    .chartYAxis(.hidden)
                    .chartPlotStyle { plot in
                        plot
                            .background(Palette.track)
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 7, bottomLeadingRadius: 2, bottomTrailingRadius: 2, topTrailingRadius: 7, style: .continuous))
                    }
                    .chartXSelection(value: $selection)
                    .frame(height: 30)

                    Chart {
                        ForEach(blocks) { block in
                            RectangleMark(
                                xStart: .value("Start", max(block.start, range.start)),
                                xEnd: .value("End", min(block.end, range.end)),
                                y: .value("Track", "State"),
                                height: .ratio(1)
                            )
                            .foregroundStyle(Palette.fill(for: block.state, in: colorScheme))
                            .opacity(hoveredBlock == nil || hoveredBlock?.id == block.id ? 1 : 0.45)
                            .accessibilityLabel(Text(Format.stateName(block.state)))
                            .accessibilityValue(Text(DaySpan.describe(block, projectName: lookup.projectName)))
                        }
                    }
                    .chartXScale(domain: range.start ... range.end)
                    .chartXAxis(.hidden)
                    .chartYAxis(.hidden)
                    .chartPlotStyle { plot in
                        plot
                            .background(Palette.track)
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 4, bottomTrailingRadius: 4, topTrailingRadius: 2, style: .continuous))
                    }
                    .chartXSelection(value: $selection)
                    .frame(height: 7)

                    HourAxis(range: range, marks: DayTimelineChart.hourMarks(in: range))
                        .padding(.top, 2)
                }
                .help("Point at the bar: area, project and state of the segment")

                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Group {
                        if hoveredSpan != nil || hoveredBlock != nil {
                            HoverLine(span: hoveredSpan, block: hoveredBlock, lookup: lookup)
                        } else {
                            Text(DayTimelineChart.summaryLine(timeline))
                        }
                    }
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                    Spacer(minLength: 8)
                    ChartLegend(states: presentStates(blocks))
                        .fixedSize()
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func presentStates(_ blocks: [TimelineBlock]) -> [TimeState] {
        let present = Set(blocks.map(\.state))
        return Palette.legendStates.filter { present.contains($0) }
    }

    /// "9:05–10:40 · Agency · Website · Implementation · ● Work · Xcode".
    private struct HoverLine: View {
        let span: Span?
        let block: TimelineBlock?
        let lookup: AreaLookup

        var body: some View {
            HStack(spacing: 6) {
                if let span {
                    LegendDot(color: lookup.color(span.areaID), unassigned: span.areaID == nil, size: 8)
                }
                Text(text)
            }
        }

        private var text: String {
            var parts: [String] = []
            if let span {
                parts.append(Format.timeRange(span.start, span.end))
                parts.append(lookup.name(span.areaID))
                if let project = lookup.projectName(span.source.projectName) { parts.append(project) }
                if let activity = span.source.activity, activity != .other { parts.append(TimeModelLabels.name(of: activity)) }
            } else if let block {
                parts.append(Format.timeRange(block.start, block.end))
            }
            if let block {
                parts.append(Format.stateName(block.state))
                if let app = block.appName { parts.append(block.domain ?? app) }
            }
            return parts.joined(separator: " · ")
        }
    }
}

// MARK: - Tree

/// "Where the Time Went" (Today): area → project → activity with topics, durations and proportion bars.
struct TimeTreeCard: View {
    let tree: [TimeTreeNode]
    let lookup: AreaLookup
    /// Nodes the user flipped away from their default. Areas start open, projects closed – the first look
    /// answers "which area, which project". Storing only the flips keeps that default for areas that appear
    /// later (first activity after opening the window, new tracking day).
    @State private var toggled: Set<String> = []

    var body: some View {
        Card("Where the Time Went", subtitle: "Area, project and activity – all active time") {
            if tree.isEmpty {
                EmptyHint(text: "No active time yet", systemImage: "square.stack.3d.up")
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(tree) { area in
                        if area.id != tree.first?.id {
                            Divider().padding(.vertical, 6)
                        }
                        areaRow(area)
                        if isExpanded(area) {
                            ForEach(area.children) { project in
                                projectRow(project, area: area)
                                if isExpanded(project) {
                                    ForEach(project.children) { activity in
                                        activityRow(activity)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func areaID(_ node: TimeTreeNode) -> Int64? {
        if case .area(let id) = node.kind { return id }
        return nil
    }

    private func areaRow(_ node: TimeTreeNode) -> some View {
        let id = areaID(node)
        let area = lookup.area(id)
        return TreeRow(
            level: 0,
            isExpanded: isExpanded(node),
            canExpand: !node.children.isEmpty,
            title: lookup.name(id),
            subtitle: area.map(AreaFormat.description),
            time: node.time,
            share: node.share,
            barStyle: Palette.fill(for: area, in: colorScheme),
            toggle: { toggle(node.id) }
        ) {
            if let area {
                AreaSymbol(symbol: area.symbol, color: Palette.color(for: area), size: 26)
            } else {
                AreaSymbol(symbol: "questionmark", color: .secondary, size: 26)
            }
        }
        .font(.body.weight(.semibold))
    }

    private func projectRow(_ node: TimeTreeNode, area: TimeTreeNode) -> some View {
        let name: String? = if case .project(let name) = node.kind { name } else { nil }
        let color = lookup.projectColor(name, area: areaID(area))
        return TreeRow(
            level: 1,
            isExpanded: isExpanded(node),
            canExpand: !node.children.isEmpty,
            title: lookup.projectName(name) ?? "No Project",
            subtitle: activitySummary(node),
            time: node.time,
            share: node.share,
            barStyle: areaID(area) == nil ? Palette.fill(for: nil, in: colorScheme) : AnyShapeStyle(color.opacity(name == nil ? 0.5 : 1)),
            toggle: { toggle(node.id) }
        ) {
            Circle()
                .fill(name == nil ? Color.secondary.opacity(0.4) : color)
                .frame(width: 8, height: 8)
                .frame(width: 26)
        }
        .foregroundStyle(name == nil ? .secondary : .primary)
    }

    private func activityRow(_ node: TimeTreeNode) -> some View {
        let activity: ActivityType = if case .activity(let activity) = node.kind { activity } else { .other }
        let topics = node.children.compactMap { child -> String? in
            if case .topic(let topic) = child.kind { return topic }
            return nil
        }
        return TreeRow(
            level: 2,
            isExpanded: false,
            canExpand: false,
            title: TimeModelLabels.name(of: activity),
            subtitle: topics.isEmpty ? nil : topics.joined(separator: " · "),
            time: node.time,
            share: node.share,
            barStyle: AnyShapeStyle(Palette.color(for: activity)),
            toggle: {}
        ) {
            EmptyView()
        }
        .font(.callout)
    }

    /// "Implementation, Communication" – the two largest activities, shown while a project is closed.
    private func activitySummary(_ node: TimeTreeNode) -> String? {
        guard !isExpanded(node) else { return nil }
        let names = node.children.prefix(2).compactMap { child -> String? in
            if case .activity(let activity) = child.kind, activity != .other { return TimeModelLabels.name(of: activity) }
            return nil
        }
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    private func isExpanded(_ node: TimeTreeNode) -> Bool {
        let openByDefault = if case .area = node.kind { true } else { false }
        return openByDefault != toggled.contains(node.id)
    }

    private func toggle(_ id: String) {
        withAnimation(.snappy(duration: 0.2)) {
            if toggled.contains(id) { toggled.remove(id) } else { toggled.insert(id) }
        }
    }

    @Environment(\.colorScheme) private var colorScheme
}

/// One row of the time tree: chevron, icon, name, a thin bar for the share of the parent, duration and percent.
private struct TreeRow<Icon: View>: View {
    let level: Int
    let isExpanded: Bool
    let canExpand: Bool
    let title: String
    let subtitle: String?
    let time: TimeInterval
    let share: Double
    let barStyle: AnyShapeStyle
    let toggle: () -> Void
    @ViewBuilder var icon: () -> Icon

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: 12)
                .opacity(canExpand ? 1 : 0)
            icon()
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .fontWeight(.regular)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ShareBar(fraction: share, style: barStyle)
                .frame(width: 120)
            Text(Format.duration(time))
                .monospacedDigit()
                .fontWeight(.regular)
                .frame(width: 58, alignment: .trailing)
            Text(Format.percent(share))
                .monospacedDigit()
                .font(.caption)
                .fontWeight(.regular)
                .foregroundStyle(.secondary)
                .frame(width: 38, alignment: .trailing)
        }
        .padding(.leading, CGFloat(level) * 22)
        .padding(.vertical, level == 0 ? 4 : 3)
        .contentShape(Rectangle())
        .onTapGesture { if canExpand { toggle() } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(subtitle.map { "\(title), \($0)" } ?? title)
        .accessibilityValue("\(Format.duration(time)), \(Format.percent(share))")
        .accessibilityAddTraits(canExpand ? .isButton : [])
        .accessibilityAction { if canExpand { toggle() } }
    }
}

/// A thin bar (share of the parent) on a quiet track; the fill can be a hatch.
private struct ShareBar: View {
    let fraction: Double
    let style: AnyShapeStyle
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track)
                Capsule()
                    .fill(style)
                    .frame(width: max(height, geometry.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

// MARK: - Topics

/// "Topics" (Today, Week): the permanent topics with the most time, with their area.
struct TopicsCard: View {
    let topics: [TopicTime]
    let lookup: AreaLookup
    var subtitle = "Details – permanently stored topics"

    /// The project; a bare "Other" says nothing here, so the area is named instead.
    private func topicSubtitle(_ topic: TopicTime) -> String? {
        let project = lookup.projectName(topic.projectName)
        return project == Project.catchAllName ? lookup.area(topic.areaID)?.name ?? project : project ?? lookup.area(topic.areaID)?.name
    }

    var body: some View {
        Card("Topics", subtitle: subtitle) {
            if topics.isEmpty {
                EmptyHint(text: "No topics recognized yet", systemImage: "text.bubble")
            } else {
                let largest = topics.first?.time ?? 1
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(topics) { topic in
                        RankedBarRow(
                            title: topic.topic,
                            subtitle: topicSubtitle(topic),
                            value: Format.duration(topic.time),
                            fraction: topic.time / max(1, largest),
                            color: lookup.color(topic.areaID)
                        )
                    }
                }
            }
        }
    }
}
