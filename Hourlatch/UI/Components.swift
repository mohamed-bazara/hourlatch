import AppKit
import SwiftUI
import TrackerCore
import TrackerTimeModel

// Small building blocks shared by the screens: cards, key figures, trend arrows, ranked bars, app icons.

// MARK: - Card

/// A calm rounded box on the window background, optionally with a title row.
struct Card<Accessory: View, Content: View>: View {
    var title: String?
    var subtitle: String?
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    init(
        _ title: String? = nil,
        subtitle: String? = nil,
        @ViewBuilder accessory: @escaping () -> Accessory,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.accessory = accessory
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if title != nil || subtitle != nil {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let title {
                            Text(title).font(.headline)
                        }
                        if let subtitle {
                            Text(subtitle)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    // A taller accessory (segmented picker) must not push the title down: the titles of cards
                    // side by side stay on one line, with or without an accessory.
                    accessory()
                        .padding(.vertical, -4)
                }
            }
            content()
        }
        .padding(16)
        // Fills the height its row gives it (``CardRow``); in a plain stack that is just its own height.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CardBackground())
    }
}

/// Cards side by side with equal heights (top-aligned content, backgrounds down to the same bottom line).
struct CardRow<Content: View>: View {
    var spacing: CGFloat = 16
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(alignment: .top, spacing: spacing) {
            content()
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension Card where Accessory == EmptyView {
    init(_ title: String? = nil, subtitle: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title, subtitle: subtitle, accessory: { EmptyView() }, content: content)
    }
}

/// Fill of cards and tiles: a soft system fill that works on light and dark window backgrounds.
struct CardBackground: View {
    var cornerRadius: CGFloat = 12

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(.quinary)
    }
}

// MARK: - Key figures

/// A key figure: small title with symbol, a large number, a quiet detail line and an optional trend.
struct MetricTile: View {
    let title: String
    let systemImage: String
    /// Symbol color: quiet by default; the accent only for work figures, state colors for states.
    var tint: Color = .secondary
    let value: String
    var detail: String?
    var trend: Trend?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .foregroundStyle(tint)
                    .frame(width: 18, height: 16)
                Text(title)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .font(.callout)

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(value)
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let trend {
                    TrendBadge(trend: trend)
                }
            }

            // Two lines in narrow windows ("14 min earlier than the previous week") instead of cutting the comparison off.
            Text(detail ?? " ")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        // Tiles of a ``MetricRow`` share the height of the tallest one.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CardBackground())
        .accessibilityElement(children: .combine)
    }
}

/// A key figure inside a ``CompactMetricRow``: symbol and title, the number with its detail on one line.
struct CompactMetric: View {
    let title: String
    let systemImage: String
    var tint: Color = .secondary
    let value: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .foregroundStyle(tint)
                    .frame(width: 14)
                Text(title)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .font(.caption)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Up to four ``CompactMetric``s in one quiet card, separated by thin lines ("Today").
struct CompactMetricRow<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Group(subviews: content()) { subviews in
                ForEach(Array(subviews.enumerated()), id: \.offset) { index, subview in
                    if index > 0 { Divider().frame(height: 34) }
                    subview
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(CardBackground())
    }
}

/// Up to four key figures side by side, equally wide.
struct MetricRow<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            content()
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Trend

/// Change against the previous period ("↑ 12%").
struct Trend: Equatable {
    enum Meaning {
        /// More is better (e.g. focus sessions).
        case higherIsBetter
        /// Less is better (e.g. distraction).
        case lowerIsBetter
        /// Neither (e.g. work time, start time).
        case neutral
    }

    /// Positive = up.
    var delta: Double
    var text: String
    var meaning: Meaning

    /// Relative change ("12%"); nil if too small to mention (under 1 %).
    static func relative(_ change: Double?, meaning: Meaning) -> Trend? {
        guard let change, abs(change) >= 0.01 else { return nil }
        return Trend(delta: change, text: InsightsFormat.percent(change), meaning: meaning)
    }

    /// Difference in minutes of a clock time ("14 min").
    static func minutes(_ delta: Double?, meaning: Meaning) -> Trend? {
        guard let delta, abs(delta) >= 1 else { return nil }
        return Trend(delta: delta, text: InsightsFormat.duration(delta * 60), meaning: meaning)
    }

    var color: Color {
        switch meaning {
        case .neutral: .secondary
        case .higherIsBetter: delta > 0 ? Palette.accent : Palette.warning
        case .lowerIsBetter: delta < 0 ? Palette.accent : Palette.warning
        }
    }
}

struct TrendBadge: View {
    let trend: Trend
    var help = "Compared with the previous period (per workday)"

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: trend.delta > 0 ? "arrow.up" : "arrow.down")
                .fontWeight(.semibold)
            Text(trend.text)
                .monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(trend.color)
        .help(help)
        .accessibilityLabel("\(trend.delta > 0 ? "up" : "down") by \(trend.text)")
    }
}

// MARK: - Ranked bars

/// A row of a ranked list: icon, name, value and a thin bar proportional to the largest entry.
struct RankedBarRow<Icon: View>: View {
    let title: String
    var subtitle: String?
    let value: String
    /// 0...1 of the bar's full width.
    let fraction: Double
    var color: Color = Palette.accent
    @ViewBuilder var icon: () -> Icon

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            icon()
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Text(value)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .font(.callout)
                ProportionBar(fraction: fraction, color: color)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(subtitle.map { "\(title), \($0)" } ?? title)
        .accessibilityValue(value)
    }
}

extension RankedBarRow where Icon == EmptyView {
    init(title: String, subtitle: String? = nil, value: String, fraction: Double, color: Color = Palette.accent) {
        self.init(title: title, subtitle: subtitle, value: value, fraction: fraction, color: color, icon: { EmptyView() })
    }
}

/// Thin rounded bar on a quiet track.
struct ProportionBar: View {
    let fraction: Double
    var color: Color = Palette.accent
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track)
                Capsule()
                    .fill(color)
                    .frame(width: max(height, geometry.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// A thin bar split into colored parts (e.g. a project's activities), relative to `scale`.
struct StackedProportionBar: View {
    struct Part: Identifiable {
        var id: String
        var value: Double
        var color: Color
    }

    let parts: [Part]
    /// The value that fills the full width (largest entry of the list).
    let scale: Double
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geometry in
            let total = parts.reduce(0) { $0 + $1.value }
            let width = geometry.size.width * (scale > 0 ? min(1, total / scale) : 0)
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track)
                HStack(spacing: 1) {
                    ForEach(parts) { part in
                        Rectangle()
                            .fill(part.color)
                            .frame(width: total > 0 ? max(0, width * part.value / total - 1) : 0)
                    }
                }
                .frame(width: max(height, width), alignment: .leading)
                .clipShape(Capsule())
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

// MARK: - App icons

/// The icon of an installed app (cached), or a neutral symbol.
struct AppIconView: View {
    let bundleID: String?
    var size: CGFloat = 20

    var body: some View {
        if let bundleID, let image = AppIconCache.icon(for: bundleID) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            SymbolIcon(systemImage: "app.dashed", size: size)
        }
    }
}

/// An SF Symbol in a small rounded square, the same size as app icons (websites, projects …).
struct SymbolIcon: View {
    let systemImage: String
    var size: CGFloat = 20
    var color: Color = .secondary

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.5, weight: .medium))
            .foregroundStyle(color)
            .frame(width: size * 0.86, height: size * 0.86)
            .background(
                RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                    .fill(color.opacity(0.14))
            )
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// App icons by bundle ID via NSWorkspace (Launch Services, local). Looked up once per app.
@MainActor
enum AppIconCache {
    private static var icons: [String: NSImage?] = [:]

    private static var names: [String: String?] = [:]

    /// Display name of an installed app ("1Password"), nil if it is not installed.
    static func name(for bundleID: String) -> String? {
        if let cached = names[bundleID] { return cached }
        let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { FileManager.default.displayName(atPath: $0.path(percentEncoded: false)) }
            .map { $0.hasSuffix(".app") ? String($0.dropLast(4)) : $0 }
        names[bundleID] = name
        return name
    }

    static func icon(for bundleID: String) -> NSImage? {
        if let cached = icons[bundleID] { return cached }
        let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { NSWorkspace.shared.icon(forFile: $0.path(percentEncoded: false)) }
        icons[bundleID] = icon
        return icon
    }
}

// MARK: - Chart helpers

/// The small box shown while the pointer is over a chart.
struct ChartTooltip<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            content()
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(.separator, lineWidth: 0.5)
        )
        .fixedSize()
    }
}

/// A quiet line under a section when there is nothing to show.
struct EmptyHint: View {
    let text: String
    var systemImage: String = "circle.dashed"

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .center)
    }
}
