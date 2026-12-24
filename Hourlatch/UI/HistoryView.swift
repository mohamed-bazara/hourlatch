import Charts
import SwiftUI
import TrackerCore
import TrackerTimeModel

/// Period of the "Week" screen.
enum HistoryPeriod: String, CaseIterable, Identifiable {
    case week
    case month
    /// Any range of days, picked with two date fields.
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .week: "Week"
        case .month: "Month"
        case .custom: "Period"
        }
    }

    var insightsPeriod: InsightsPeriod {
        switch self {
        case .week: .week
        case .month: .month
        case .custom: .custom
        }
    }

    /// "than the previous week" / "than the previous month".
    var previousName: String {
        switch self {
        case .week: "Previous week"
        case .month: "Previous month"
        case .custom: "Period before"
        }
    }
}

/// "Week" (docs/11, step 5): time per area, project and topic of a week, month or any range, compared with the
/// period before, plus the patterns and insights of the former "History". Computed locally, off the main actor.
struct HistoryView: View {
    let engine: TrackerEngine
    let model: AppModel
    @State private var period: HistoryPeriod = .week
    @State private var offset: Int
    /// First and last day of the custom range.
    @State private var customStart = Calendar.current.date(byAdding: .day, value: -13, to: Date()) ?? Date()
    @State private var customEnd = Date()
    /// Start of the first tracking day with data: the custom range cannot start earlier.
    @State private var firstDay: Date?
    @State private var report: PeriodReport?
    @State private var shownRange: DateInterval?
    @State private var loading = false
    @State private var loadError: String?
    /// Counts loads; only the latest one may switch the spinner off.
    @State private var loadGeneration = 0

    /// - Parameter initialOffset: Start that many periods back (development snapshots); the toolbar can change it.
    init(engine: TrackerEngine, model: AppModel, initialOffset: Int = 0) {
        self.engine = engine
        self.model = model
        _offset = State(initialValue: min(0, initialOffset))
    }

    var body: some View {
        let today = engine.today
        let ranges = Self.ranges(
            period: period, offset: offset, boundaryHour: engine.settings.dayBoundaryHour, custom: (customStart, customEnd)
        )
        Group {
            if let report, shownRange == ranges.current {
                if report.insights.isEmpty, report.areas.entries.isEmpty {
                    ContentUnavailableView(
                        "No data in this period",
                        systemImage: "chart.bar.xaxis",
                        description: Text("As soon as you work on your Mac, your areas, patterns and insights appear here.")
                    )
                } else {
                    ScrollView {
                        HistoryContent(
                            engine: engine,
                            report: report,
                            range: ranges.current,
                            period: period,
                            pauseThreshold: engine.settings.distractionToPauseThreshold
                        )
                        .padding(24)
                    }
                }
            } else if let loadError {
                ContentUnavailableView("The period could not be loaded", systemImage: "exclamationmark.triangle", description: Text(loadError))
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(title(ranges.current))
        .navigationSubtitle(subtitle(ranges.current))
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                if period == .custom {
                    DatePicker("From", selection: $customStart, in: customStartBounds, displayedComponents: .date)
                        .labelsHidden()
                        .help("First day")
                    Text("–").foregroundStyle(.secondary)
                    DatePicker("To", selection: $customEnd, in: customEndBounds, displayedComponents: .date)
                        .labelsHidden()
                        .help("Last day")
                } else {
                ControlGroup {
                    Button {
                        offset -= 1
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                    .help(period == .week ? "Previous week" : "Previous month")
                    Button {
                        offset = min(0, offset + 1)
                    } label: {
                        Label("Forward", systemImage: "chevron.right")
                    }
                    .disabled(offset >= 0)
                    .help(period == .week ? "Next week" : "Next month")
                }
                .controlGroupStyle(.navigation)
                }
            }
            ToolbarItem(placement: .principal) {
                Picker("Period", selection: $period) {
                    ForEach(HistoryPeriod.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if loading {
                    ProgressView().controlSize(.small)
                }
                Button {
                    model.isExportPresented = true
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .help("Export as CSV (⌘E)")
            }
        }
        .onChange(of: period) { offset = 0 }
        .task { firstDay = try? await engine.firstRecordedDay()?.start }
        .onAppear(perform: applyRequestedPeriod)
        .onChange(of: model.requestedHistoryPeriod) { applyRequestedPeriod() }
        .task(id: LoadKey(
            range: ranges.current,
            period: period,
            version: engine.dataVersion,
            boundary: engine.settings.dayBoundaryHour,
            refresh: Self.refreshBucket(today: today, range: ranges.current)
        )) {
            await load(ranges)
        }
    }

    /// Longest custom range in days. Each load rebuilds every day of the range and of the range before it,
    /// so the length stays bounded (sparsam).
    static let maxCustomDays = 93

    /// Ranges longer than a month are not reloaded every five minutes (only on data changes and day changes).
    static let liveRefreshMaxDuration: TimeInterval = 32 * 86_400

    /// "Von": not before the first recorded day, at most `maxCustomDays` before "Bis".
    private var customStartBounds: ClosedRange<Date> {
        let calendar = Format.calendar
        let limit = calendar.date(byAdding: .day, value: -(Self.maxCustomDays - 1), to: customEnd) ?? customEnd
        let lower = min(max(limit, firstDay ?? limit), customEnd)
        return lower...customEnd
    }

    /// "Bis": not in the future, at most `maxCustomDays` after "Von".
    private var customEndBounds: ClosedRange<Date> {
        let calendar = Format.calendar
        let now = Date()
        let limit = calendar.date(byAdding: .day, value: Self.maxCustomDays - 1, to: customStart) ?? now
        return min(customStart, now)...max(min(limit, now), min(customStart, now))
    }

    /// Reload about every five minutes while the shown period contains the running day (its figures grow), and
    /// when a new tracking day starts (the period may roll over to the next week or month). Long custom ranges
    /// skip the five-minute reload: it would rebuild many days for a small change of today.
    static func refreshBucket(today: DayTimeline?, range: DateInterval) -> Int {
        guard let today else { return 0 }
        let day = Int(today.day.start.timeIntervalSince1970)
        guard range.contains(today.day.start), range.duration <= liveRefreshMaxDuration else { return day }
        return day &+ Int(today.evaluatedUntil.timeIntervalSince1970 / 300)
    }

    private func applyRequestedPeriod() {
        guard let requested = model.requestedHistoryPeriod else { return }
        period = requested
        offset = 0
        model.requestedHistoryPeriod = nil
    }

    private func load(_ ranges: (current: DateInterval, previous: DateInterval)) async {
        loadGeneration += 1
        let generation = loadGeneration
        loading = true
        defer { if generation == loadGeneration { loading = false } }
        do {
            let result = try await engine.periodReport(
                range: ranges.current,
                previous: ranges.previous,
                period: period.insightsPeriod,
                calendar: Format.calendar
            )
            // A newer load replaced this one (period or day changed meanwhile): its result is stale.
            guard !Task.isCancelled, generation == loadGeneration else { return }
            report = result
            shownRange = ranges.current
            loadError = nil
        } catch {
            guard !Task.isCancelled, !(error is CancellationError), generation == loadGeneration else { return }
            loadError = engineErrorText(error)
        }
    }

    private func title(_ range: DateInterval) -> String {
        switch period {
        case .week:
            switch offset {
            case 0: return "This Week"
            case -1: return "Last Week"
            default: return "Week \(Format.calendar.component(.weekOfYear, from: range.start))"
            }
        case .month:
            return Format.month(range.start)
        case .custom:
            return "Period"
        }
    }

    private func subtitle(_ range: DateInterval) -> String {
        switch period {
        case .week: Format.dayRange(range)
        case .month: offset == 0 ? "This Month" : (offset == -1 ? "Last Month" : "")
        case .custom: Format.dayRange(range)
        }
    }

    /// The tracking days of the week/month `offset` periods from now, and of the period before it. A custom
    /// range runs from the first to the last picked day; the period before has the same number of days.
    static func ranges(
        period: HistoryPeriod, offset: Int, boundaryHour: Int, custom: (start: Date, end: Date)? = nil, now: Date = Date()
    ) -> (current: DateInterval, previous: DateInterval) {
        let calendar = Format.calendar
        if period == .custom, let custom {
            let last = DayBoundary.interval(
                containing: min(max(custom.start, custom.end), now), boundaryHour: boundaryHour, calendar: calendar
            )
            // At most `maxCustomDays` days, counted back from the last one.
            let earliest = calendar.date(byAdding: .day, value: -(maxCustomDays - 1), to: last.start) ?? last.start
            let first = DayBoundary.interval(
                containing: max(min(custom.start, custom.end), earliest), boundaryHour: boundaryHour, calendar: calendar
            )
            let current = DateInterval(start: first.start, end: max(first.end, last.end))
            let days = max(1, Int((current.duration / 86_400).rounded()))
            let previousStart = calendar.date(byAdding: .day, value: -days, to: current.start) ?? current.start
            return (current, DateInterval(start: previousStart, end: current.start))
        }
        let component: Calendar.Component = period == .week ? .weekOfYear : .month
        let today = DayBoundary.interval(containing: now, boundaryHour: boundaryHour, calendar: calendar).start
        func range(_ periods: Int) -> DateInterval {
            let reference = calendar.date(byAdding: component, value: periods, to: today) ?? today
            return period == .week
                ? DayBoundary.week(containing: reference, boundaryHour: boundaryHour, calendar: calendar)
                : DayBoundary.month(containing: reference, boundaryHour: boundaryHour, calendar: calendar)
        }
        return (range(offset), range(offset - 1))
    }

    private struct LoadKey: Equatable {
        var range: DateInterval
        var period: HistoryPeriod
        var version: Int
        var boundary: Int
        var refresh: Int
    }
}

// MARK: - Content

private struct HistoryContent: View {
    let engine: TrackerEngine
    let report: PeriodReport
    let range: DateInterval
    let period: HistoryPeriod
    let pauseThreshold: TimeInterval

    var body: some View {
        let axis = DayAxis(range: range)
        let insights = report.insights
        let lookup = AreaLookup(engine: engine)
        VStack(alignment: .leading, spacing: 20) {
            KeyFigures(insights: insights, period: period)
            AreasPerDayCard(overview: report.areas, axis: axis, lookup: lookup)
            CardRow {
                AreaTotalsCard(current: report.areas, previous: report.previousAreas, period: period, lookup: lookup)
                TopicsCard(topics: report.areas.topTopics(limit: 8), lookup: lookup, subtitle: "The topics with the most time")
            }
            InsightsCard(insights: insights.insights, workDays: insights.workDayCount)
            if !insights.isEmpty {
                CardRow {
                    WorkWindowCard(insights: insights, axis: axis)
                    HourProfileCard(insights: insights)
                }
                CardRow {
                    FocusCard(insights: insights, axis: axis, period: period)
                    DistractionSourcesCard(sources: insights.distractionSources, pauseThreshold: pauseThreshold)
                }
            }
        }
    }
}

/// The calendar days of a period for the x axes (one band per tracking day, named after its start date).
struct DayAxis {
    let days: [Date]
    let domain: ClosedRange<Date>
    /// Days that get an axis label.
    let labelDays: [Date]

    /// Up to ten days: every day is labelled with its weekday.
    var isShort: Bool { days.count <= 10 }
    /// Relative bar width.
    var barWidth: MarkDimension { .ratio(isShort ? 0.5 : 0.7) }

    init(range: DateInterval) {
        let calendar = Format.calendar
        var days: [Date] = []
        var day = calendar.startOfDay(for: range.start)
        // The last tracking day starts about a day before the range ends (at the day boundary).
        let last = calendar.startOfDay(for: max(range.start, range.end.addingTimeInterval(-86_399)))
        while day <= last {
            days.append(day)
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        if days.isEmpty { days = [calendar.startOfDay(for: range.start)] }
        let end = calendar.date(byAdding: .day, value: 1, to: days[days.count - 1]) ?? range.end
        self.days = days
        self.domain = days[0] ... end
        if days.count <= 10 {
            labelDays = days
        } else if days.count <= 45 {
            labelDays = days.filter { calendar.component(.weekday, from: $0) == 2 }
        } else {
            labelDays = days.filter { calendar.component(.day, from: $0) == 1 }
        }
    }

    /// Band position of a tracking day.
    func position(of day: DateInterval) -> Date {
        Format.calendar.startOfDay(for: day.start)
    }

    func label(_ date: Date) -> String {
        if isShort { return Format.weekdayShort(date) }
        if days.count <= 45 { return InsightsFormat.dayMonth(date, calendar: Format.calendar) }
        return String(Format.month(date).prefix(3))
    }

    /// One mark per day start; a label is centered in its day's band (`centered: true` centers it between this
    /// mark and the next one), exactly under the bar (bars use `unit: .day`). Only `labelDays` get text.
    /// (An anchor such as `.top` is ignored by Swift Charts on macOS: the label would start at the mark.)
    @AxisContentBuilder
    var axisMarks: some AxisContent {
        AxisMarks(values: .stride(by: .day)) { value in
            AxisValueLabel(centered: true) {
                if let date = value.as(Date.self), isLabelled(date) {
                    Text(label(date))
                }
            }
        }
    }

    private func isLabelled(_ date: Date) -> Bool {
        let calendar = Format.calendar
        return labelDays.contains { calendar.isDate($0, inSameDayAs: date) }
    }
}

// MARK: Key figures

private struct KeyFigures: View {
    let insights: PeriodInsights
    let period: HistoryPeriod

    var body: some View {
        let comparison = insights.comparison.flatMap { $0.isReliable ? $0 : nil }
        MetricRow {
            MetricTile(
                title: "Work Time",
                systemImage: "clock.fill",
                tint: Palette.accent,
                value: Format.durationOrDash(insights.totals.totalWork),
                detail: "on \(Format.count(insights.workDayCount, "workday", "workdays"))"
            )
            MetricTile(
                title: "Avg. per Workday",
                systemImage: "chart.bar.fill",
                tint: Palette.accent,
                value: Format.durationOrDash(insights.averageWorkPerWorkDay),
                detail: averageDetail(comparison),
                trend: Trend.relative(comparison?.workTimeChange, meaning: .neutral)
            )
            MetricTile(
                title: "Avg. Work Start",
                systemImage: "sunrise.fill",
                value: insights.averageWorkStart.map { Format.clock(minutes: $0) } ?? "–",
                detail: startDetail(comparison)
            )
            MetricTile(
                title: "Avg. Distraction",
                systemImage: "bolt.fill",
                tint: Palette.color(for: TimeState.distraction),
                value: Format.durationOrDash(insights.averageDistractionPerWorkDay),
                detail: "per workday",
                trend: Trend.relative(comparison?.distractionTimeChange, meaning: .lowerIsBetter)
            )
        }
    }

    /// What the average is based on: the previous period's value, or whether the running day is left out
    /// (it is, once a complete work day exists) or is all there is so far. Nothing for completed periods.
    private func averageDetail(_ comparison: PeriodComparison?) -> String? {
        if let comparison { return "\(period.previousName): \(Format.duration(comparison.previousAverageWorkPerWorkDay))" }
        let running = insights.days.contains { $0.isWorkDay && !$0.isComplete }
        guard running else { return nil }
        let complete = insights.days.contains { $0.isWorkDay && $0.isComplete }
        return complete ? "excluding today" : "only the current day"
    }

    private func startDetail(_ comparison: PeriodComparison?) -> String {
        if let delta = comparison?.averageStartDeltaMinutes, abs(delta) >= 1 {
            return "\(InsightsFormat.duration(delta * 60)) \(delta < 0 ? "earlier" : "later") than \(period == .custom ? "before" : "the \(period.previousName.lowercased())")"
        }
        if let end = insights.averageWorkEnd { return "Avg. end \(Format.clock(minutes: end))" }
        return " "
    }
}

// MARK: Insights

private struct InsightsCard: View {
    let insights: [Insight]
    let workDays: Int

    var body: some View {
        Card("Insights", subtitle: "Calculated locally from your data") {
            if insights.isEmpty {
                EmptyHint(text: "Not enough data yet – patterns appear after three workdays.", systemImage: "sparkles")
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(insights) { insight in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: insight.systemImage)
                                .foregroundStyle(Palette.color(for: insight.tone))
                                .frame(width: 20)
                            Text(insight.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}

// MARK: Areas per day

/// Stacked bars per day by area (all active time), hover shows the day's areas.
private struct AreasPerDayCard: View {
    let overview: AreaOverview
    let axis: DayAxis
    let lookup: AreaLookup
    @State private var selection: Date?
    @Environment(\.colorScheme) private var colorScheme

    private struct Bar: Identifiable {
        var day: Date
        var areaID: Int64?
        var hours: Double
        var id: String { "\(day.timeIntervalSince1970)-\(areaID ?? -1)" }
    }

    var body: some View {
        let order = overview.areaTimes()
        let bars = overview.dayAreaTimes().map { Bar(day: axis.position(of: DateInterval(start: $0.day, duration: 1)), areaID: $0.areaID, hours: Format.hours($0.time)) }
        let selectedDay = selection.flatMap { date in bars.first { Format.calendar.isDate($0.day, inSameDayAs: date) }?.day }
        let days = Set(bars.map(\.day)).count
        let total = order.reduce(0) { $0 + $1.time }
        Card("Time per Day", subtitle: days > 0 ? "Avg. \(Format.duration(total / Double(days))) of active time per day with data" : nil) {
            ChartLegend(entries: lookup.legend(order.map(\.areaID)))
        } content: {
            if bars.isEmpty {
                EmptyHint(text: "No active time in this period", systemImage: "chart.bar")
            } else {
                Chart {
                    ForEach(bars) { bar in
                        BarMark(
                            x: .value("Day", bar.day, unit: .day),
                            y: .value("Hours", bar.hours),
                            width: axis.barWidth
                        )
                        .foregroundStyle(Palette.fill(for: lookup.area(bar.areaID), in: colorScheme))
                        .opacity(selectedDay == nil || selectedDay == bar.day ? 1 : 0.45)
                        .accessibilityLabel(Text("\(Format.weekday(bar.day)), \(lookup.name(bar.areaID))"))
                        .accessibilityValue(Text(Format.duration(bar.hours * 3600)))
                    }
                    if let selectedDay {
                        RuleMark(x: .value("Day", selectedDay, unit: .day))
                            .foregroundStyle(.clear)
                            .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                                ChartTooltip {
                                    Text("\(Format.weekday(selectedDay)), \(Format.dayMonth(selectedDay))")
                                        .fontWeight(.semibold)
                                    ForEach(bars.filter { $0.day == selectedDay }) { bar in
                                        HStack(spacing: 6) {
                                            LegendDot(color: lookup.color(bar.areaID), unassigned: bar.areaID == nil)
                                            Text(lookup.name(bar.areaID))
                                            Spacer(minLength: 12)
                                            Text(Format.duration(bar.hours * 3600)).monospacedDigit()
                                        }
                                    }
                                }
                            }
                    }
                }
                .chartXScale(domain: axis.domain)
                .chartXAxis { axis.axisMarks }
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
                .frame(height: 220)
            }
        }
    }
}

// MARK: Area totals

/// Areas with their projects in the period, with the change against the period before.
private struct AreaTotalsCard: View {
    let current: AreaOverview
    let previous: AreaOverview
    let period: HistoryPeriod
    let lookup: AreaLookup
    private let projectLimit = 3

    private var comparisonName: String {
        switch period {
        case .week: "with the previous week"
        case .month: "with the previous month"
        case .custom: "with the period before"
        }
    }

    var body: some View {
        let areas = current.areaTimes()
        // Compared per day with data, so a running week is not "less" than the complete week before.
        let days = Double(Set(current.entries.map(\.day)).count)
        let previousDays = Double(Set(previous.entries.map(\.day)).count)
        Card("Areas", subtitle: "With projects · Arrow: time per day compared \(comparisonName)") {
            if areas.isEmpty {
                EmptyHint(text: "No active time", systemImage: "square.stack.3d.up")
            } else {
                let largest = areas.map(\.time).max() ?? 1
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(areas) { area in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                if let model = lookup.area(area.areaID) {
                                    AreaSymbol(symbol: model.symbol, color: Palette.color(for: model), size: 22)
                                } else {
                                    AreaSymbol(symbol: "questionmark", color: .secondary, size: 22)
                                }
                                Text(lookup.name(area.areaID))
                                    .fontWeight(.medium)
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                if days > 0, previousDays > 0, let trend = Trend.relative(
                                    AreaOverview.change(
                                        from: previous.time(area: area.areaID) / previousDays, to: area.time / days, minimum: 5 * 60
                                    ),
                                    meaning: .neutral
                                ) {
                                    TrendBadge(trend: trend, help: "Time per day with data compared with the previous period")
                                }
                                Text(Format.duration(area.time))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .font(.callout)
                            ProportionBar(fraction: area.time / max(1, largest), color: lookup.color(area.areaID))
                            let projects = current.projectTimes(area: area.areaID).filter { $0.name != nil }
                            if !projects.isEmpty {
                                VStack(alignment: .leading, spacing: 3) {
                                    ForEach(Array(projects.prefix(projectLimit).enumerated()), id: \.offset) { _, project in
                                        HStack(spacing: 6) {
                                            Circle()
                                                .fill(lookup.projectColor(project.name, area: area.areaID))
                                                .frame(width: 6, height: 6)
                                            Text(lookup.projectName(project.name) ?? "")
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                            Spacer(minLength: 8)
                                            Text(Format.duration(project.time))
                                                .monospacedDigit()
                                        }
                                    }
                                    if projects.count > projectLimit {
                                        Text("and \(projects.count - projectLimit) more")
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 30)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: Work window

/// One floating bar per day from work start to work end (shows how regular the days are).
private struct WorkWindowCard: View {
    let insights: PeriodInsights
    let axis: DayAxis

    private struct Window: Identifiable {
        var day: Date
        var start: Double
        var end: Double
        var isComplete: Bool
        var id: Date { day }
    }

    var body: some View {
        let windows = insights.days.compactMap { stats -> Window? in
            guard let start = stats.workStartMinute else { return nil }
            let end = stats.workEndMinute ?? Self.minute(of: Date(), dayStart: stats.day.start)
            return Window(day: axis.position(of: stats.day), start: start, end: max(start + 10, end), isComplete: stats.isComplete)
        }
        let low = (windows.map(\.start).min() ?? 480) / 60
        let high = (windows.map(\.end).max() ?? 1080) / 60
        let lowHour = floor(low)
        let span = max(2, ceil(high) - lowHour)
        let step = span > 12 ? 3.0 : 2.0
        // The domain ends on a labelled mark, so the latest end never runs past the last label.
        let highHour = lowHour + (span / step).rounded(.up) * step
        let marks = stride(from: lowHour, through: highHour, by: step).map { -$0 * 60 }
        let running = windows.contains { !$0.isComplete }

        Card("Work Window", subtitle: windowSubtitle) {
            if running {
                ChartLegend(entries: [
                    .init(name: "completed", color: Palette.accent.opacity(0.9)),
                    .init(name: "running", color: Palette.accent.opacity(0.4)),
                ])
            }
        } content: {
            Chart {
                ForEach(windows) { window in
                    BarMark(
                        x: .value("Day", window.day, unit: .day),
                        yStart: .value("Start", -window.start),
                        yEnd: .value("End", -window.end),
                        width: axis.barWidth
                    )
                    .foregroundStyle(Palette.accent.opacity(window.isComplete ? 0.9 : 0.4))
                    .cornerRadius(4)
                    .accessibilityLabel(Text(Format.dayMonth(window.day)))
                    .accessibilityValue(Text("\(Format.clock(minutes: window.start)) to \(Format.clock(minutes: window.end))"))
                }
                if let start = insights.averageWorkStart {
                    RuleMark(y: .value("Avg. start", -start))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .foregroundStyle(Palette.guide)
                }
                if let end = insights.averageWorkEnd {
                    RuleMark(y: .value("Avg. end", -end))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .foregroundStyle(Palette.guide)
                }
            }
            .chartXScale(domain: axis.domain)
            .chartYScale(domain: -highHour * 60 ... -lowHour * 60)
            .chartXAxis { axis.axisMarks }
            .chartYAxis {
                AxisMarks(position: .leading, values: marks) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let minutes = value.as(Double.self) { Text(Format.clock(minutes: -minutes)) }
                    }
                }
            }
            .environment(\.calendar, Format.calendar)
            .frame(height: 200)
        }
    }

    private var windowSubtitle: String {
        guard let start = insights.averageWorkStart else { return "Work start to end" }
        let end = insights.averageWorkEnd.map { Format.clock(minutes: $0) } ?? "–"
        return "Avg. \(Format.clock(minutes: start))–\(end)"
    }

    /// Wall-clock minutes of `date` after midnight of the day `dayStart` falls on (same scale as ``DayStats``).
    static func minute(of date: Date, dayStart: Date) -> Double {
        let midnight = Format.calendar.startOfDay(for: dayStart)
        return date.timeIntervalSince(midnight) / 60
    }
}

// MARK: Hours of the day

private struct HourProfileCard: View {
    let insights: PeriodInsights
    @State private var selection: Double?

    var body: some View {
        let hours = insights.hourlyWork.count == 24 ? insights.hourlyWork : Array(repeating: 0, count: 24)
        let best = insights.bestHours
        let selectedHour = selection.map { min(23, max(0, Int($0))) }
        Card("Strongest Time of Day", subtitle: best.map { "Strongest \(InsightsFormat.hourRange($0))" } ?? "Avg. work minutes per hour") {
            Chart {
                ForEach(0 ..< 24, id: \.self) { hour in
                    RectangleMark(
                        xStart: .value("Hour", Double(hour) + 0.15),
                        xEnd: .value("Hour", Double(hour) + 0.85),
                        yStart: .value("Minutes", 0),
                        yEnd: .value("Minutes", hours[hour])
                    )
                    .foregroundStyle(best?.contains(hour: hour) == true ? Palette.accent : Palette.accent.opacity(0.35))
                    .cornerRadius(2)
                    .opacity(selectedHour == nil || selectedHour == hour ? 1 : 0.6)
                    .accessibilityLabel(Text("\(hour):00"))
                    .accessibilityValue(Text("\(Int(hours[hour].rounded())) minutes"))
                }
                if let hour = selectedHour {
                    RuleMark(x: .value("Hour", Double(hour) + 0.5))
                        .foregroundStyle(.clear)
                        .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                            ChartTooltip {
                                Text("\(hour):00–\((hour + 1) % 24):00").fontWeight(.semibold)
                                Text("Avg. \(Int(hours[hour].rounded())) min of work").foregroundStyle(.secondary)
                            }
                        }
                }
            }
            .chartXScale(domain: 0 ... 24)
            .chartYScale(domain: 0 ... 60)
            .chartXAxis {
                // Ticks at the hour boundaries every 3 h; the label of an hour sits centered under its own bar
                // (`centered: true` between this and the next hourly mark), so "6:00" names the 6–7 bar.
                AxisMarks(values: stride(from: 0.0, through: 24.0, by: 3.0).map { $0 }) { _ in
                    AxisTick(length: 3)
                }
                AxisMarks(values: stride(from: 0.0, through: 24.0, by: 1.0).map { $0 }) { value in
                    AxisValueLabel(centered: true) {
                        if let hour = value.as(Double.self), Int(hour) % 6 == 0, hour < 24 {
                            Text("\(Int(hour)):00")
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: [0.0, 30.0, 60.0]) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let minutes = value.as(Double.self) { Text("\(Int(minutes)) min") }
                    }
                }
            }
            .chartXSelection(value: $selection)
            .frame(height: 200)
        }
    }
}

// MARK: Focus

private struct FocusCard: View {
    let insights: PeriodInsights
    let axis: DayAxis
    let period: HistoryPeriod

    var body: some View {
        let focus = insights.focus
        Card("Focus", subtitle: "Longest session per day · Number = focus sessions") {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 20) {
                    figure(
                        "Longest Session",
                        Format.durationOrDash(focus.longest),
                        detail: focus.longestDay.map { period == .week ? Format.weekday($0.start) : Format.day($0.start) }
                    )
                    figure("Focus Sessions", "\(focus.sessionCount)", detail: "Avg. \(InsightsFormat.decimal(focus.averageSessionsPerWorkDay)) per day")
                    figure("Time in Focus", Format.durationOrDash(focus.sessionTime), detail: share(focus.sessionTime))
                }
                Chart {
                    ForEach(insights.days) { stats in
                        BarMark(
                            x: .value("Day", axis.position(of: stats.day), unit: .day),
                            y: .value("Longest Session", stats.longestFocus / 3600),
                            width: axis.barWidth
                        )
                        .foregroundStyle(Palette.accent.opacity(stats.focusSessionCount > 0 ? 0.9 : 0.4))
                        .cornerRadius(3)
                        .annotation(position: .top, spacing: 3) {
                            if axis.isShort, stats.focusSessionCount > 0 {
                                Text(InsightsFormat.count(stats.focusSessionCount))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityLabel(Text(Format.dayMonth(stats.day.start)))
                        .accessibilityValue(Text("Longest session \(Format.duration(stats.longestFocus)), \(stats.focusSessionCount) focus sessions"))
                    }
                    RuleMark(y: .value("25 min", 25.0 / 60))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        .foregroundStyle(Palette.guide)
                        .annotation(position: .top, alignment: .trailing, spacing: 1) {
                            Text("25 min")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                }
                .chartXScale(domain: axis.domain)
                .chartXAxis { axis.axisMarks }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let hours = value.as(Double.self) { Text(Format.axisDuration(hours)) }
                        }
                    }
                }
                .environment(\.calendar, Format.calendar)
                .frame(height: 150)
            }
        }
    }

    private func figure(_ title: String, _ value: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func share(_ time: TimeInterval) -> String? {
        let work = insights.totals.work
        guard work > 0 else { return nil }
        return "\(InsightsFormat.percent(min(1, time / work))) of work"
    }
}

// MARK: Distraction sources

private struct DistractionSourcesCard: View {
    let sources: [DistractionSource]
    let pauseThreshold: TimeInterval
    private let limit = 6

    var body: some View {
        Card("Sources of Distraction", subtitle: "By time, with count") {
            if sources.isEmpty {
                EmptyHint(text: "No distractions in this period", systemImage: "checkmark.circle")
            } else {
                let largest = sources.first?.time ?? 1
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(sources.prefix(limit)) { source in
                        RankedBarRow(
                            title: source.label,
                            subtitle: source.domain != nil ? source.appName : nil,
                            value: "\(Format.duration(source.time)) · \(InsightsFormat.count(source.count))",
                            fraction: source.time / max(1, largest),
                            color: Palette.color(for: TimeState.distraction).opacity(0.75)
                        ) {
                            if source.domain != nil {
                                SymbolIcon(systemImage: "globe", size: 22)
                            } else {
                                AppIconView(bundleID: source.bundleID, size: 22)
                            }
                        }
                    }
                }
            }
            Text("Distractions of \(Format.duration(pauseThreshold)) or more count as breaks and are not listed here.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }
}
