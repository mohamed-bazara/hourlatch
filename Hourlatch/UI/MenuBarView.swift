import AppKit
import SwiftUI
import TrackerClassification
import TrackerCore
import TrackerSystem
import TrackerTimeModel

/// Symbol in the menu bar (template image: ring + check-mark hands), optionally with today's work time.
/// Paused: ring with pause bars; required permission missing: warning triangle.
struct MenuBarLabel: View {
    let model: AppModel

    var body: some View {
        if let engine = model.engine {
            let status = engine.status
            HStack(spacing: 4) {
                if status.isPaused {
                    Image(.menuBarIconPaused)
                } else if !engine.permissions.hasRequiredPermissions {
                    Image(systemName: "exclamationmark.triangle")
                } else {
                    Image(.menuBarIcon)
                }
                if engine.settings.showWorkTimeInMenuBar {
                    Text(Format.hoursMinutes(engine.today?.summary.totalWork ?? 0))
                        .monospacedDigit()
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText(engine))
        } else {
            Image(systemName: "exclamationmark.triangle")
                .accessibilityLabel("Time tracking: error")
        }
    }

    private func accessibilityText(_ engine: TrackerEngine) -> String {
        let work = "work today \(Format.duration(engine.today?.summary.totalWork ?? 0))"
        if engine.status.isPaused { return "Time tracking paused, \(work)" }
        if !engine.permissions.hasRequiredPermissions { return "Time tracking limited: Accessibility permission missing, \(work)" }
        return "Time tracking, \(work)"
    }
}

/// Panel shown when the menu bar symbol is clicked (docs/10, section 4).
struct MenuBarView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let engine = model.engine {
                MenuBarContent(engine: engine, model: model)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Time tracking could not start", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .foregroundStyle(Palette.warning)
                    Text(model.startupError ?? "Unknown error")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Divider()
                .padding(.vertical, 12)
            MenuBarFooter(model: model)
        }
        .padding(16)
        .frame(width: 336)
    }
}

private struct MenuBarContent: View {
    let engine: TrackerEngine
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let summary = engine.today?.summary ?? .empty
        let lookup = AreaLookup(engine: engine)
        VStack(alignment: .leading, spacing: 14) {
            header

            if !engine.status.isPaused, engine.status.currentAppName != nil {
                CurrentAreaCard(engine: engine, lookup: lookup)
            }

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Work today")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text(Format.duration(summary.totalWork))
                        .font(.system(size: 34, weight: .semibold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
                if let today = engine.today {
                    DayStrip(timeline: today)
                } else {
                    DayStrip(timeline: DayTimeline(day: engine.dayInterval(offset: 0), evaluatedUntil: Date(), blocks: [], summary: .empty))
                }
            }

            if let today = engine.today {
                AreaTotalsList(timeline: today, engine: engine, lookup: lookup)
            }

            HStack(alignment: .top, spacing: 8) {
                SmallFigure(title: "Longest Focus", value: Format.durationOrDash(summary.longestFocus))
                SmallFigure(title: "Distractions", value: countAndTime(summary.distractionCount, summary.distractionTime))
                SmallFigure(title: "Breaks", value: countAndTime(summary.pauseCount, summary.pauseTime))
            }

            hints
        }
        .tracksVisibility(of: engine)
        .onAppear { engine.menuBarPanelOpened() }
        .onDisappear { engine.menuBarPanelClosed() }
    }

    // MARK: Header

    private var header: some View {
        let status = engine.status
        return HStack(spacing: 8) {
            if status.isPaused {
                StateBadge(state: .pause, title: "Paused")
                Text(status.pausedUntil.map { "until \(Format.time($0))" } ?? "until you resume")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else if let state = status.liveState {
                StateBadge(state: state)
                Spacer(minLength: 4)
                if let since = status.currentSince {
                    Text("since \(Format.time(since))")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            } else {
                StateBadge(state: .away, title: status.isTracking ? "Tracking…" : "Not tracking")
                Spacer(minLength: 0)
            }
        }
        .font(.callout)
    }

    private func countAndTime(_ count: Int, _ time: TimeInterval) -> String {
        count == 0 ? "–" : "\(count) · \(Format.duration(time))"
    }

    // MARK: Hints (only when needed)

    @ViewBuilder
    private var hints: some View {
        let reviewCount = engine.training.groups.count
        let permissionMissing = !engine.permissions.hasRequiredPermissions
        let backupError = engine.diagnostics.lastBackupError
        if reviewCount > 0 || permissionMissing || backupError != nil || engine.lastError != nil {
            VStack(alignment: .leading, spacing: 4) {
                if reviewCount > 0 {
                    HintRow(
                        systemImage: "graduationcap",
                        tint: Palette.accent,
                        text: reviewCount == 1 ? "Train 1 context" : "Train \(reviewCount) contexts"
                    ) {
                        model.requestedSection = .review
                        openWindow(id: MainWindowView.windowID)
                        NSApp.activate()
                    }
                }
                if permissionMissing {
                    HintRow(
                        systemImage: "exclamationmark.triangle.fill",
                        tint: Palette.warning,
                        text: "Accessibility permission missing – titles and projects are not recognized"
                    ) {
                        WindowPresence.showSettings(.permissions, model: model, openSettings: openSettings)
                    }
                }
                if let backupError {
                    HintRow(systemImage: "externaldrive.badge.exclamationmark", tint: Palette.warning, text: "Backup failed: \(backupError)") {
                        WindowPresence.showSettings(.privacy, model: model, openSettings: openSettings)
                    }
                }
                if let error = engine.lastError {
                    Label("\(error) (\(Format.time(engine.lastErrorAt)))", systemImage: "xmark.octagon.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                        .padding(.horizontal, 8)
                }
            }
            .padding(.horizontal, -8)
        }
    }
}

/// The current context, large: area (symbol and name in its color), below the project and "activity · App", and the
/// quick switch "Belongs to…" (manual override for the open context, retroactive for today, becomes a rule).
private struct CurrentAreaCard: View {
    let engine: TrackerEngine
    let lookup: AreaLookup

    var body: some View {
        let status = engine.status
        let area = lookup.area(status.currentAreaID)
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: area?.symbol ?? "questionmark.circle")
                .font(.title2)
                .foregroundStyle(lookup.color(status.currentAreaID))
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(lookup.name(status.currentAreaID))
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                DetailLine(
                    project: status.currentProject,
                    activity: status.currentActivity?.displayName,
                    app: status.currentAppName
                )
            }
            .help(detail(status))
            Spacer(minLength: 4)
            Menu {
                AssignMenuContent(engine: engine) { target in
                    engine.assignCurrentContext(to: target)
                }
            } label: {
                Text("Belongs to…")
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            .disabled(!status.canAssignCurrent)
            .help("This belongs to… – applies to the current context and becomes a rule where possible")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Current: \(lookup.name(status.currentAreaID)), \(detail(status))")
    }

    private func detail(_ status: EngineStatus) -> String {
        [status.currentProject, status.currentActivity?.displayName, status.currentAppName]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}

/// Project and "activity · App" below the area name. The project gets its own line (middle-truncated, the column
/// is narrow); activity and app are separate texts so the activity always stays whole and only the app name can
/// shorten (tail) when both together do not fit.
private struct DetailLine: View {
    let project: String?
    let activity: String?
    let app: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let project {
                Text(project)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if activity != nil || app != nil {
                HStack(spacing: 4) {
                    if let activity {
                        Text(activity)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    if let app {
                        if activity != nil { Text("·").fixedSize() }
                        Text(app)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

/// Today's time per area as small bars (largest first, "Unassigned" last; at most four rows, the unassigned
/// row is always kept).
private struct AreaTotalsList: View {
    let timeline: DayTimeline
    let engine: TrackerEngine
    let lookup: AreaLookup

    var body: some View {
        let totals = Self.totals(timeline, projects: engine.projects, areas: engine.areas)
        if !totals.isEmpty {
            let largest = totals.map(\.time).max() ?? 1
            VStack(alignment: .leading, spacing: 5) {
                ForEach(totals, id: \.id) { total in
                    HStack(spacing: 8) {
                        Text(lookup.name(total.areaID))
                            .font(.caption)
                            .lineLimit(1)
                            .frame(width: 104, alignment: .leading)
                        GeometryReader { proxy in
                            Capsule()
                                .fill(lookup.color(total.areaID))
                                .frame(width: max(3, proxy.size.width * total.time / max(largest, 1)))
                        }
                        .frame(height: 6)
                        Text(Format.hoursMinutes(total.time))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(lookup.name(total.areaID)): \(Format.duration(total.time))")
                }
            }
        }
    }

    /// Area totals of the day, computed exactly like the tree in "Today" (same `AreaOverview`), at least one
    /// minute each. At most four rows so the panel stays short ("Today" has the full tree); "Unassigned" is
    /// never crowded out by named areas (see `AreaOverview.shortList`).
    static func totals(_ timeline: DayTimeline, projects: [Project], areas: [Area]) -> [AreaTime] {
        let overview = AreaOverview(timelines: [timeline], projects: projects, areas: areas)
        return AreaOverview.shortList(overview.areaTimes())
    }
}

/// Title above a value, for the three small figures.
private struct SmallFigure: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A clickable hint line ("Review 3 segments →").
private struct HintRow: View {
    let systemImage: String
    let tint: Color
    let text: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .foregroundStyle(tint)
                    .frame(width: 18)
                Text(text)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .font(.callout)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovering ? Color.primary.opacity(0.07) : .clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Pause menu / "Resume", "Open Overview" (⌘O) and the gear menu (Settings…, Quit).
private struct MenuBarFooter: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        HStack(spacing: 8) {
            if let engine = model.engine {
                // Both states look alike (same symbol spacing, same width), so the footer does not shift; the
                // pause button shows its menu arrow, because a click opens the choice of durations.
                if engine.status.isPaused {
                    Button {
                        engine.resume()
                    } label: {
                        FooterLabel(title: "Resume", systemImage: "play.fill")
                    }
                } else {
                    Menu {
                        Button("15 Minutes") { engine.pause(for: 15 * 60) }
                        Button("1 Hour") { engine.pause(for: 60 * 60) }
                        Divider()
                        Button("Until I Resume") { engine.pause(for: nil) }
                    } label: {
                        FooterLabel(title: "Pause", systemImage: "pause.fill")
                    }
                    .menuIndicator(.visible)
                    .fixedSize()
                    .help("Pause tracking: 15 minutes, 1 hour or until you resume")
                }
            }
            Spacer(minLength: 4)
            Button {
                openWindow(id: MainWindowView.windowID)
                NSApp.activate()
            } label: {
                Text("Open Overview")
            }
            .keyboardShortcut("o")
            .disabled(model.engine == nil)

            Menu {
                Button("Settings…") { showSettings() }
                    .keyboardShortcut(",")
                Divider()
                Button("Quit") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            } label: {
                Image(systemName: "gearshape")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Settings and Quit")
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .background {
            // ⌘, and ⌘Q also work while the panel is open, without opening the gear menu.
            Group {
                Button("") { showSettings() }.keyboardShortcut(",")
                Button("") { NSApp.terminate(nil) }.keyboardShortcut("q")
            }
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }

    private func showSettings() {
        WindowPresence.showSettings(model: model, openSettings: openSettings)
    }
}

/// Symbol and title of the pause/resume control, drawn the same way in both states.
private struct FooterLabel: View {
    let title: String
    let systemImage: String

    var body: some View {
        Text("\(Image(systemName: systemImage)) \(title)")
    }
}
