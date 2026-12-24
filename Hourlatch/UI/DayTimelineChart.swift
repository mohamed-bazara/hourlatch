import Charts
import SwiftUI
import TrackerCore
import TrackerTimeModel

/// The visible part of a day: from the first to the last active moment (offline time at the edges is cut).
enum DaySpan {
    /// - Parameters:
    ///   - padToHours: Round outwards to full hours (axis with hour marks).
    ///   - extendToNow: For the running day, end at "now" instead of the last activity (menu bar strip).
    static func range(of timeline: DayTimeline, padToHours: Bool, extendToNow: Bool = false) -> DateInterval? {
        let active = timeline.blocks.filter { $0.state != .offline && $0.state != .offDuty && $0.duration > 0 }
        let starts = [timeline.summary.computerFirstActive, active.first?.start].compactMap { $0 }
        var ends = [timeline.summary.computerLastActive, active.last?.end].compactMap { $0 }
        if extendToNow, !timeline.isComplete { ends.append(timeline.evaluatedUntil) }
        guard var start = starts.min(), var end = ends.max(), end > start else { return nil }
        start = max(start, timeline.day.start)
        end = min(end, timeline.day.end)
        if padToHours {
            let calendar = Format.calendar
            start = calendar.dateInterval(of: .hour, for: start)?.start ?? start
            if let hour = calendar.dateInterval(of: .hour, for: end), hour.start < end { end = hour.end }
            if end.timeIntervalSince(start) < 2 * 3600 { end = start.addingTimeInterval(2 * 3600) }
        }
        return DateInterval(start: start, end: end)
    }

    /// Blocks inside `range` that have a color (offline time stays empty).
    static func blocks(of timeline: DayTimeline, in range: DateInterval) -> [TimelineBlock] {
        timeline.blocks.filter { $0.state != .offline && $0.end > range.start && $0.start < range.end && $0.duration > 0 }
    }

    /// "9:05–10:40 · Work · Xcode · client-portal".
    static func describe(_ block: TimelineBlock, projectName: (String?) -> String? = { $0 }) -> String {
        var parts = [Format.timeRange(block.start, block.end), Format.stateName(block.state)]
        if let app = block.appName { parts.append(block.domain.map { "\(app) · \($0)" } ?? app) }
        if let project = projectName(block.projectName) { parts.append(project) }
        return parts.joined(separator: " · ")
    }
}

/// "Day bar" (Today): one horizontal bar from the first to the last active moment, blocks in state
/// colors, hour marks below. The pointer shows time, state and app/project of the block under it.
struct DayTimelineChart: View {
    let timeline: DayTimeline
    @State private var selection: Date?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let range = DaySpan.range(of: timeline, padToHours: true) {
            let blocks = DaySpan.blocks(of: timeline, in: range)
            let hovered = selection.flatMap { date in blocks.first { $0.start <= date && date < $0.end } }
            VStack(alignment: .leading, spacing: 10) {
                VStack(spacing: 4) {
                    Chart {
                        ForEach(blocks) { block in
                            RectangleMark(
                                xStart: .value("Start", max(block.start, range.start)),
                                xEnd: .value("End", min(block.end, range.end)),
                                y: .value("Day", "Day"),
                                height: .ratio(1)
                            )
                            .foregroundStyle(Palette.fill(for: block.state, in: colorScheme))
                            .opacity(hovered == nil || hovered?.id == block.id ? 1 : 0.4)
                            .accessibilityLabel(Text(Format.stateName(block.state)))
                            .accessibilityValue(Text(DaySpan.describe(block)))
                        }
                    }
                    .chartXScale(domain: range.start ... range.end)
                    // Both axes hidden: the plot spans the full width, so ``HourAxis`` below lines up with it.
                    .chartXAxis(.hidden)
                    .chartYAxis(.hidden)
                    .chartPlotStyle { plot in
                        plot
                            .background(Palette.track)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .chartXSelection(value: $selection)
                    .frame(height: 34)
                    .help("Point at the bar: time, state and app of the segment")

                    HourAxis(range: range, marks: Self.hourMarks(in: range))
                }

                Group {
                    if let hovered {
                        HStack(spacing: 6) {
                            StateDot(state: hovered.state)
                            Text(DaySpan.describe(hovered))
                        }
                    } else {
                        Text(Self.summaryLine(timeline))
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            }
        }
    }

    /// "Mac active 7:58–18:10 · Work 8:05–17:40".
    static func summaryLine(_ timeline: DayTimeline) -> String {
        let summary = timeline.summary
        var parts: [String] = []
        if let first = summary.computerFirstActive {
            parts.append(timeline.isComplete
                ? "Mac active \(Format.time(first))–\(Format.time(summary.computerLastActive))"
                : "Mac active since \(Format.time(first))")
        }
        if let start = summary.workStart {
            parts.append(timeline.isComplete
                ? "Work \(Format.time(start))–\(Format.time(summary.workEnd))"
                : "Work started \(Format.time(start))")
        }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }

    /// Full hours, every 1, 2 or 3 hours depending on the length of the day.
    static func hourMarks(in range: DateInterval) -> [Date] {
        let hours = range.duration / 3600
        let step = hours <= 8 ? 1 : (hours <= 16 ? 2 : 3)
        var marks: [Date] = []
        var date = range.start
        let calendar = Format.calendar
        while date <= range.end {
            if calendar.component(.hour, from: date) % step == 0 { marks.append(date) }
            guard let next = calendar.date(byAdding: .hour, value: 1, to: date) else { break }
            date = next
        }
        return marks
    }
}

/// Ticks and clock times under the day bar. Each time is centered on its tick; the times at the two ends are
/// aligned inwards (left end: starts at the tick, right end: ends at it), so none is cut off or dropped.
/// Drawn by hand: Swift Charts on macOS ignores a label's anchor and puts it right of its mark.
struct HourAxis: View {
    let range: DateInterval
    let marks: [Date]
    private let labelWidth: CGFloat = 56

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ForEach(marks, id: \.self) { mark in
                let x = width * CGFloat(mark.timeIntervalSince(range.start) / max(1, range.duration))
                let alignment: Alignment = x < labelWidth / 2 ? .leading : (x > width - labelWidth / 2 ? .trailing : .center)
                let center = alignment == .leading ? x + labelWidth / 2 : (alignment == .trailing ? x - labelWidth / 2 : x)
                Rectangle()
                    .fill(.secondary.opacity(0.5))
                    .frame(width: 1, height: 4)
                    .position(x: min(max(x, 0.5), width - 0.5), y: 2)
                Text(Format.time(mark))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: labelWidth, alignment: alignment)
                    .position(x: center, y: 13)
            }
        }
        .frame(height: 20)
        .accessibilityHidden(true)
    }
}

/// The narrow strip of today's blocks in the menu bar panel (Canvas: cheap, no axes).
struct DayStrip: View {
    let timeline: DayTimeline
    var height: CGFloat = 8
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let range = DaySpan.range(of: timeline, padToHours: false, extendToNow: true) {
            let blocks = DaySpan.blocks(of: timeline, in: range)
            VStack(spacing: 4) {
                Canvas { context, size in
                    let total = max(1, range.duration)
                    for block in blocks {
                        let start = max(block.start, range.start).timeIntervalSince(range.start) / total
                        let end = min(block.end, range.end).timeIntervalSince(range.start) / total
                        let rect = CGRect(
                            x: start * size.width,
                            y: 0,
                            width: max(0.5, (end - start) * size.width),
                            height: size.height
                        )
                        if block.state == .offDuty {
                            context.fill(Path(rect), with: .tiledImage(OffDutyHatch.image(colorScheme)))
                        } else {
                            context.fill(Path(rect), with: .color(Palette.color(for: block.state)))
                        }
                    }
                }
                .frame(height: height)
                .background(Palette.track)
                .clipShape(Capsule())

                HStack {
                    Text(Format.time(range.start))
                    Spacer()
                    Text(timeline.isComplete ? Format.time(range.end) : "now")
                }
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Day bar")
            .accessibilityValue("\(Format.time(range.start)) to \(timeline.isComplete ? Format.time(range.end) : "now")")
        } else {
            Capsule()
                .fill(Palette.track)
                .frame(height: height)
                .accessibilityHidden(true)
        }
    }
}
