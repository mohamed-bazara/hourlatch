import SwiftUI
import TrackerCore
import TrackerTimeModel

/// "Today": the evaluation of one tracking day (day back/forward in the toolbar).
struct TodayView: View {
    let engine: TrackerEngine
    /// Open "All Segments" right away (development snapshots).
    var expandsBlocks = false
    @State private var dayOffset: Int
    @State private var otherDay: DayTimeline?
    @State private var loadError: String?

    /// - Parameter initialDayOffset: Start that many days back (development snapshots); the toolbar can change it.
    init(engine: TrackerEngine, expandsBlocks: Bool = false, initialDayOffset: Int = 0) {
        self.engine = engine
        self.expandsBlocks = expandsBlocks
        _dayOffset = State(initialValue: min(0, initialDayOffset))
    }

    private var day: DateInterval { engine.dayInterval(offset: dayOffset) }

    private var timeline: DayTimeline? {
        if dayOffset == 0 { return engine.today }
        return otherDay?.day == day ? otherDay : nil
    }

    var body: some View {
        Group {
            if let timeline {
                if timeline.summary.computerFirstActive == nil, timeline.summary.totalWork == 0 {
                    ContentUnavailableView(
                        dayOffset == 0 ? "Nothing recorded yet" : "No data for this day",
                        systemImage: "clock",
                        description: Text(dayOffset == 0
                            ? "As soon as you work on your Mac, your day appears here."
                            : "Nothing was recorded on this day.")
                    )
                } else {
                    ScrollView {
                        DayContent(engine: engine, timeline: timeline, isToday: dayOffset == 0, expandsBlocks: expandsBlocks)
                            .padding(24)
                    }
                }
            } else if let loadError {
                ContentUnavailableView("The day could not be loaded", systemImage: "exclamationmark.triangle", description: Text(loadError))
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(title)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                ControlGroup {
                    Button {
                        dayOffset -= 1
                    } label: {
                        Label("Previous day", systemImage: "chevron.left")
                    }
                    .help("Previous day")
                    Button {
                        dayOffset = min(0, dayOffset + 1)
                    } label: {
                        Label("Next day", systemImage: "chevron.right")
                    }
                    .disabled(dayOffset >= 0)
                    .help("Next day")
                }
                .controlGroupStyle(.navigation)
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Today") { dayOffset = 0 }
                    .disabled(dayOffset == 0)
                    .help("Go to today")
            }
        }
        .task(id: LoadKey(offset: dayOffset, version: engine.dataVersion)) {
            await load()
        }
    }

    private var title: String {
        let name = Format.day(day.start)
        switch dayOffset {
        case 0: return "Today, \(name)"
        case -1: return "Yesterday, \(name)"
        default: return name
        }
    }

    private func load() async {
        guard dayOffset != 0 else {
            engine.refreshToday()
            return
        }
        do {
            otherDay = try await engine.loadTimeline(for: day)
            loadError = nil
        } catch {
            otherDay = nil
            loadError = engineErrorText(error)
        }
    }

    private struct LoadKey: Equatable {
        var offset: Int
        var version: Int
    }
}

/// Everything below the toolbar for one day.
private struct DayContent: View {
    let engine: TrackerEngine
    let timeline: DayTimeline
    let isToday: Bool
    let expandsBlocks: Bool

    var body: some View {
        let stats = DayStats(timeline: timeline, calendar: Format.calendar)
        let lookup = AreaLookup(engine: engine)
        let overview = AreaOverview(timelines: [timeline], projects: engine.projects, areas: engine.areas)
        let tree = overview.tree()
        VStack(alignment: .leading, spacing: 20) {
            Card("Day Timeline") {
                ChartLegend(entries: lookup.legend(tree.compactMap { node in
                    if case .area(let id) = node.kind { return id }
                    return nil
                }))
            } content: {
                AreaDayChart(timeline: timeline, lookup: lookup)
            }

            CompactMetricRow {
                CompactMetric(
                    title: "Work Time",
                    systemImage: "clock.fill",
                    tint: Palette.accent,
                    value: Format.durationOrDash(stats.totalWork),
                    detail: workSpan
                )
                CompactMetric(
                    title: "Longest Focus",
                    systemImage: "scope",
                    tint: Palette.accent,
                    value: Format.durationOrDash(stats.longestFocus),
                    detail: stats.focusSessionCount > 0
                        ? Format.count(stats.focusSessionCount, "focus session", "focus sessions")
                        : nil
                )
                .help("Focus sessions: uninterrupted work of 25 min or more")
                CompactMetric(
                    title: "Distractions",
                    systemImage: "bolt.fill",
                    tint: Palette.color(for: TimeState.distraction),
                    value: Format.durationOrDash(stats.distraction),
                    detail: stats.distractionCount > 0 ? Format.count(stats.distractionCount, "distraction", "distractions") : nil
                )
                CompactMetric(
                    title: "Breaks",
                    systemImage: "cup.and.saucer.fill",
                    tint: Palette.color(for: .pause),
                    value: Format.durationOrDash(stats.pause),
                    detail: stats.pauseCount > 0 ? Format.count(stats.pauseCount, "break", "breaks") : nil
                )
            }

            TimeTreeCard(tree: tree, lookup: lookup)
                .id(timeline.day.start)

            CardRow {
                TopicsCard(topics: overview.topTopics(limit: 6), lookup: lookup)
                AppsCard(summary: timeline.summary)
            }

            BlocksSection(engine: engine, lookup: lookup, blocks: timeline.blocks, expanded: expandsBlocks)
        }
    }

    private var workSpan: String {
        guard let start = timeline.summary.workStart else { return "work not started" }
        if !timeline.isComplete { return "since \(Format.time(start))" }
        return "\(Format.time(start))–\(Format.time(timeline.summary.workEnd))"
    }
}

// MARK: - Where did the time go

private struct AppsCard: View {
    enum Mode: String, CaseIterable, Identifiable {
        case apps = "Apps"
        case sites = "Sites"
        var id: String { rawValue }
    }

    let summary: DaySummary
    @State private var mode: Mode = .apps
    private let limit = 6

    var body: some View {
        Card("Apps and Sites", subtitle: "Time in the foreground") {
            Picker("View", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        } content: {
            switch mode {
            case .apps:
                if summary.appTotals.isEmpty {
                    EmptyHint(text: "No apps recorded", systemImage: "app.dashed")
                } else {
                    let largest = summary.appTotals.first?.total ?? 1
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(summary.appTotals.prefix(limit).enumerated()), id: \.offset) { _, app in
                            RankedBarRow(
                                title: app.appName,
                                value: Format.duration(app.total),
                                fraction: app.total / max(1, largest),
                                color: Palette.neutralBar
                            ) {
                                AppIconView(bundleID: app.bundleID, size: 22)
                            }
                        }
                    }
                }
            case .sites:
                if summary.domainTotals.isEmpty {
                    EmptyHint(text: "No websites recorded", systemImage: "globe")
                } else {
                    let largest = summary.domainTotals.first?.total ?? 1
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(summary.domainTotals.prefix(limit).enumerated()), id: \.offset) { _, site in
                            RankedBarRow(
                                title: site.domain,
                                value: Format.duration(site.total),
                                fraction: site.total / max(1, largest),
                                color: Palette.neutralBar
                            ) {
                                SymbolIcon(systemImage: "globe", size: 22)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - All blocks

private struct BlocksSection: View {
    let engine: TrackerEngine
    let lookup: AreaLookup
    let blocks: [TimelineBlock]
    @State var expanded: Bool

    private var shown: [TimelineBlock] {
        blocks.filter { $0.state != .offline && $0.duration >= 1 }.reversed()
    }

    var body: some View {
        let shown = shown
        DisclosureGroup(isExpanded: $expanded) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(shown) { block in
                    BlockRow(engine: engine, lookup: lookup, block: block)
                    if block.id != shown.last?.id {
                        Divider().padding(.leading, 51)
                    }
                }
            }
            .padding(.top, 8)
        } label: {
            HStack {
                Text("All Segments")
                    .font(.headline)
                Text("\(shown.count)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.snappy) { expanded.toggle() } }
        }
        .padding(16)
        .background(CardBackground())
    }
}

private struct BlockRow: View {
    let engine: TrackerEngine
    let lookup: AreaLookup
    let block: TimelineBlock

    var body: some View {
        HStack(spacing: 12) {
            AreaStripe(color: hasActivity ? lookup.area(area).map { Palette.color(for: $0) } : nil)
            if let bundleID = block.bundleID {
                AppIconView(bundleID: bundleID, size: 24)
            } else {
                SymbolIcon(systemImage: symbol, size: 24, color: Palette.foreground(for: block.state))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let secondary = secondaryText {
                    Text(secondary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            StateBadge(state: block.state, compact: true)
                .frame(width: 96, alignment: .trailing)
            Text(Format.timeRange(block.start, block.end))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 96, alignment: .trailing)
            Text(Format.duration(block.duration))
                .monospacedDigit()
                .frame(width: 64, alignment: .trailing)
        }
        .font(.callout)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .contextMenu {
            // Quick correction: the same assignment as in "Train" (retroactive for the block, becomes a rule).
            if !block.segmentIDs.isEmpty {
                Menu("Belongs to…") {
                    AssignMenuContent(engine: engine) { target in
                        withAnimation(.snappy) {
                            engine.assign(segmentIDs: block.segmentIDs, to: target)
                        }
                    }
                }
            }
        }
    }

    /// The block's area, resolved like the area lane and the tree (segment area, else the project's area).
    private var area: Int64? {
        lookup.resolver.area(segmentArea: block.areaID, projectName: block.projectName)
    }

    /// Absence, offline and idle pauses have no app activity, so no area to name.
    private var hasActivity: Bool {
        switch block.state {
        case .away, .offline: false
        case .pause: area != nil
        default: true
        }
    }

    private var symbol: String {
        switch block.state {
        case .pause: "cup.and.saucer"
        case .away: "figure.walk"
        case .offDuty: "moon"
        default: "circle"
        }
    }

    private var primaryText: String {
        let app = [block.appName, block.domain].compactMap { $0 }.joined(separator: " · ")
        if let project = lookup.projectName(block.projectName) {
            return app.isEmpty ? project : "\(project) – \(app)"
        }
        return app.isEmpty ? Format.stateName(block.state) : app
    }

    private var secondaryText: String? {
        var parts: [String] = []
        if hasActivity { parts.append(lookup.name(area)) }
        if let activity = block.activityType, activity != .other {
            parts.append(TimeModelLabels.name(of: activity))
        } else if let category = block.categoryID {
            parts.append(Format.categoryName(category))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Thin vertical mark in the block's area color (empty without area).
private struct AreaStripe: View {
    let color: Color?

    var body: some View {
        Capsule()
            .fill(color ?? Color.clear)
            .frame(width: 3, height: 22)
            .accessibilityHidden(true)
    }
}
