import AppKit
import SwiftUI
import TrackerCore
import TrackerTimeModel

/// The app's colors (docs/10, section 2) – defined here once and used everywhere.
///
/// Character comes from three things only: the accent ("sage teal", also the color of work), the app icon
/// and this calm state palette. Everything else stays system colors.
enum Palette {
    /// "sage teal" from the asset catalog (`#12806C` light, `#3CC4A4` dark). Always this teal, independent
    /// of the system accent color, so work looks the same in every chart.
    static let accent = Color(.accent)

    /// Color of a final time state (fills of bars and strips).
    static func color(for state: TimeState) -> Color {
        switch state {
        case .work: accent
        case .meeting: .indigo
        case .distraction: .red
        case .personal: .purple
        case .pause: .yellow
        case .away: .gray
        case .offDuty: Color.secondary.opacity(0.25)
        case .offline: .clear
        }
    }

    /// A state color used as a *foreground* (symbols, dots, badges). Free time's 25% fill would be almost
    /// invisible there, so it uses plain `.secondary`.
    static func foreground(for state: TimeState) -> Color {
        switch state {
        case .offDuty, .offline: .secondary
        default: color(for: state)
        }
    }

    /// Fill of a state in the day bar and the menu bar strip. Free time gets a diagonal hatch on its 25% fill,
    /// so it never looks like the empty track behind the bar.
    static func fill(for state: TimeState, in scheme: ColorScheme) -> AnyShapeStyle {
        state == .offDuty ? AnyShapeStyle(OffDutyHatch.paint(scheme)) : AnyShapeStyle(color(for: state))
    }

    // MARK: Areas and projects (docs/11)

    /// Color of time without area ("Unassigned").
    static let unassigned = Color.gray

    /// Fill of an area in bars and the day's area lane. Time without area gets a grey hatch, so it reads as
    /// "still open" rather than as one more area.
    static func fill(for area: Area?, in scheme: ColorScheme) -> AnyShapeStyle {
        area == nil ? AnyShapeStyle(UnassignedHatch.paint(scheme)) : AnyShapeStyle(color(for: area))
    }

    /// An area's own color.
    static func color(for area: Area?) -> Color {
        guard let area else { return unassigned }
        return color(hex: area.colorHex) ?? unassigned
    }

    /// A project's own color, else its area's.
    static func color(for project: Project, area: Area?) -> Color {
        project.colorHex.flatMap(color(hex:)) ?? color(for: area)
    }

    /// "#RRGGBB" → color (sRGB), or nil.
    static func color(hex: String) -> Color? {
        let digits = hex.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return Color(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    /// States shown in legends, in reading order (only the ones that occur are listed).
    static let legendStates: [TimeState] = [.work, .meeting, .distraction, .pause, .personal, .away, .offDuty]

    /// Kind of work inside a project. Every color differs clearly from the others in light and dark
    /// (CIEDE2000 ≥ 15); meeting preparation and follow-up share one color next to the meeting's indigo.
    static func color(for activity: ActivityType) -> Color {
        switch activity {
        case .implementation: accent
        case .meeting: .indigo
        case .meetingPrep, .meetingFollowUp: .purple
        case .communication: communication
        case .research: .orange
        case .planning: .pink
        case .admin: .brown
        case .learning: .teal
        case .consumption: .red
        case .other: .gray
        }
    }

    /// Blue in light mode; in dark mode system blue is too close to indigo, so a lighter cyan.
    private static let communication = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .systemCyan : .systemBlue
    })

    /// Activities as they appear in legends: preparation and follow-up share a color, so they share one entry.
    static func legendActivity(_ activity: ActivityType) -> ActivityType {
        activity == .meetingFollowUp ? .meetingPrep : activity
    }

    /// Name of a legend entry ("Vor-/Nachbereitung" for the shared meeting preparation color).
    static func legendName(_ activity: ActivityType) -> String {
        activity == .meetingPrep || activity == .meetingFollowUp
            ? "Prep/Follow-up"
            : TimeModelLabels.name(of: activity)
    }

    /// Tint of an insight sentence's symbol.
    static func color(for tone: Insight.Tone) -> Color {
        switch tone {
        case .positive: accent
        case .neutral: .secondary
        case .attention: .orange
        case .distraction: color(for: TimeState.distraction)
        }
    }

    /// Neutral bars (apps, websites).
    static let neutralBar = Color.secondary.opacity(0.45)
    /// Guide lines in charts (averages, thresholds).
    static let guide = Color.primary.opacity(0.4)
    /// Track behind bars and strips.
    static let track = Color.secondary.opacity(0.12)
    /// Warnings (missing permission, failed backup).
    static let warning = Color.orange
    /// Opacity of the time that is not work in "Work time per day" (distraction, pause on top of the bars).
    static let mutedOpacity = 0.35
}

/// The hatch of time without area ("Unassigned"): grey fill with denser lines in the other direction than
/// free time's hatch, so the two never look alike.
enum UnassignedHatch {
    private static let light = HatchTile.make(fill: CGColor(gray: 0.55, alpha: 0.35), line: CGColor(gray: 0.45, alpha: 0.75), size: 4, rising: true)
    private static let dark = HatchTile.make(fill: CGColor(gray: 0.6, alpha: 0.3), line: CGColor(gray: 0.72, alpha: 0.7), size: 4, rising: true)

    static func image(_ scheme: ColorScheme) -> Image {
        guard let tile = scheme == .dark ? dark : light else { return Image(systemName: "circle") }
        return Image(decorative: tile, scale: CGFloat(HatchTile.scale))
    }

    static func paint(_ scheme: ColorScheme) -> ImagePaint {
        ImagePaint(image: image(scheme), scale: 1)
    }
}

/// One repeating tile of a diagonal hatch (2 px per point).
enum HatchTile {
    static let scale = 2

    /// - Parameter rising: Lines from bottom left to top right (else top left to bottom right).
    static func make(fill: CGColor, line: CGColor, size points: Int, rising: Bool) -> CGImage? {
        let pixels = points * scale
        guard let context = CGContext(
            data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let size = CGFloat(pixels)
        context.setFillColor(fill)
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        context.setStrokeColor(line)
        context.setLineWidth(CGFloat(scale))
        for offset in [-size, 0, size] {
            context.move(to: CGPoint(x: offset, y: rising ? 0 : size))
            context.addLine(to: CGPoint(x: offset + size, y: rising ? size : 0))
        }
        context.strokePath()
        return context.makeImage()
    }
}

/// The diagonal hatch of free time: the 25% `.secondary` fill of docs/10 plus thin diagonal lines.
/// Drawn with fixed colors per appearance (two cached tiles), so it is right in light and dark.
enum OffDutyHatch {
    /// Tile edge in points; drawn at 2 px per point.
    private static let tileSize = 5
    private static let scale = 2
    private static let light = makeTile(white: 0, secondaryAlpha: 0.5)
    private static let dark = makeTile(white: 1, secondaryAlpha: 0.55)

    static func image(_ scheme: ColorScheme) -> Image {
        guard let tile = scheme == .dark ? dark : light else { return Image(systemName: "circle") }
        return Image(decorative: tile, scale: CGFloat(scale))
    }

    static func paint(_ scheme: ColorScheme) -> ImagePaint {
        ImagePaint(image: image(scheme), scale: 1)
    }

    /// One tile: the fill (secondary label color at 25%) and a diagonal line that continues across tiles.
    private static func makeTile(white: CGFloat, secondaryAlpha: CGFloat) -> CGImage? {
        let pixels = tileSize * scale
        guard let context = CGContext(
            data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let size = CGFloat(pixels)
        context.setFillColor(CGColor(gray: white, alpha: secondaryAlpha * 0.25))
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        context.setStrokeColor(CGColor(gray: white, alpha: secondaryAlpha * 0.7))
        context.setLineWidth(CGFloat(scale))
        for offset in [-size, 0, size] {
            context.move(to: CGPoint(x: offset, y: 0))
            context.addLine(to: CGPoint(x: offset + size, y: size))
        }
        context.strokePath()
        return context.makeImage()
    }
}

// MARK: - State badge and legend

/// Capsule with a colored dot and the name of a time state ("● Work").
struct StateBadge: View {
    let state: TimeState
    var title: String?
    /// Smaller variant for lists.
    var compact = false

    var body: some View {
        HStack(spacing: compact ? 4 : 5) {
            StateDot(state: state, size: compact ? 6 : 7)
            Text(title ?? Format.stateName(state))
                .font(compact ? .caption.weight(.medium) : .callout.weight(.medium))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, compact ? 7 : 9)
        .padding(.vertical, compact ? 2 : 3)
        .background(Palette.foreground(for: state).opacity(0.16), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// Small filled circle in a state color (free time: hatched with a ring, as in the day bar).
struct StateDot: View {
    let state: TimeState
    var size: CGFloat = 7

    var body: some View {
        LegendDot(color: Palette.color(for: state), hatched: state == .offDuty, size: size)
    }
}

/// The dot of a legend entry.
struct LegendDot: View {
    let color: Color
    var hatched = false
    /// The grey hatch of "Unassigned".
    var unassigned = false
    var size: CGFloat = 7
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if unassigned {
                Circle().fill(UnassignedHatch.paint(colorScheme))
            } else if hatched {
                Circle()
                    .fill(OffDutyHatch.paint(colorScheme))
                    .overlay(Circle().strokeBorder(.secondary, lineWidth: 1))
            } else {
                Circle().fill(color)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Dots with names for charts colored by state or activity. Wraps onto further lines when space is short.
struct ChartLegend: View {
    struct Entry: Identifiable {
        var name: String
        var color: Color
        var hatched = false
        var unassigned = false
        var id: String { name }
    }

    let entries: [Entry]

    init(entries: [Entry]) {
        self.entries = entries
    }

    init(states: [TimeState]) {
        entries = states.map { Entry(name: Format.stateName($0), color: Palette.color(for: $0), hatched: $0 == .offDuty) }
    }

    /// One entry per legend color (preparation and follow-up share one), in the given order.
    init(activities: [ActivityType]) {
        var seen: Set<ActivityType> = []
        entries = activities.compactMap { activity in
            let shown = Palette.legendActivity(activity)
            guard seen.insert(shown).inserted else { return nil }
            return Entry(name: Palette.legendName(shown), color: Palette.color(for: shown))
        }
    }

    var body: some View {
        FlowLayout(spacing: 12, lineSpacing: 4) {
            ForEach(entries) { entry in
                HStack(spacing: 4) {
                    LegendDot(color: entry.color, hatched: entry.hatched, unassigned: entry.unassigned)
                    Text(entry.name)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

/// Lays its children out left to right and starts a new line when the next one does not fit.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = arrange(subviews, width: proposal.width ?? .infinity)
        let width = lines.map(\.width).max() ?? 0
        let height = lines.reduce(0) { $0 + $1.height } + lineSpacing * CGFloat(max(0, lines.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in line.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (line.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += line.height + lineSpacing
        }
    }

    private struct Line {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Line] {
        var lines: [Line] = []
        var current = Line()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if !current.indices.isEmpty, needed > width {
                lines.append(current)
                current = Line()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { lines.append(current) }
        return lines
    }
}
