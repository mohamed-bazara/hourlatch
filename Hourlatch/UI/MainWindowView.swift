import AppKit
import SwiftUI
import TrackerClassification
import TrackerCore
import TrackerSystem

/// The four sections of the overview window (docs/10, section 4).
enum SidebarItem: String, CaseIterable, Identifiable {
    case today
    case history
    case projects
    case review

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: "Today"
        case .history: "Week"
        case .projects: "Areas & Projects"
        case .review: "Train"
        }
    }

    var systemImage: String {
        switch self {
        case .today: "calendar.day.timeline.left"
        case .history: "calendar"
        case .projects: "square.stack.3d.up"
        case .review: "graduationcap"
        }
    }
}

/// The overview window ("Overview"). While it is open the app shows a Dock icon (see ``WindowPresence``).
struct MainWindowView: View {
    static let windowID = "main"

    let model: AppModel
    @State private var selection: SidebarItem? = .today
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Group {
            if let engine = model.engine {
                NavigationSplitView {
                    List(SidebarItem.allCases, selection: $selection) { item in
                        Label(item.title, systemImage: item.systemImage)
                            .badge(item == .review ? engine.training.groups.count : 0)
                            .tag(item)
                    }
                    .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        SidebarStatus(engine: engine, model: model)
                    }
                } detail: {
                    detail(for: selection ?? .today, engine: engine)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .tracksVisibility(of: engine)
                .sheet(isPresented: Binding(get: { model.isExportPresented }, set: { model.isExportPresented = $0 })) {
                    ExportView(engine: engine)
                }
            } else {
                ContentUnavailableView(
                    "Time tracking could not start",
                    systemImage: "exclamationmark.triangle",
                    description: Text(model.startupError ?? "Unknown error")
                )
            }
        }
        .frame(minWidth: 860, minHeight: 560)
        .onAppear {
            WindowPresence.opened(Self.windowID)
            showRequestedSection()
            if model.opensSetupAtLaunch, model.requestedSettingsTab != nil {
                WindowPresence.showSettings(model: model, openSettings: openSettings)
            }
        }
        .onChange(of: model.requestedSection) {
            showRequestedSection()
        }
        .onDisappear {
            WindowPresence.closed(Self.windowID)
        }
    }

    private func showRequestedSection() {
        guard let requested = model.requestedSection else { return }
        selection = requested
        model.requestedSection = nil
    }

    @ViewBuilder
    private func detail(for item: SidebarItem, engine: TrackerEngine) -> some View {
        switch item {
        case .today: TodayView(engine: engine)
        case .history: HistoryView(engine: engine, model: model)
        case .projects: AreasView(engine: engine, model: model)
        case .review: TrainView(engine: engine)
        }
    }
}

/// Small status line at the bottom of the sidebar: "Tracking" / "Paused until 15:30", with pause/resume.
private struct SidebarStatus: View {
    let engine: TrackerEngine
    let model: AppModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let status = engine.status
        HStack(spacing: 8) {
            Circle()
                .fill(color(status))
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title(status))
                    .font(.callout)
                    .lineLimit(1)
                if let detail = detail(status) {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if !engine.permissions.hasRequiredPermissions {
                Button {
                    WindowPresence.showSettings(.permissions, model: model, openSettings: openSettings)
                } label: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Palette.warning)
                }
                .buttonStyle(.borderless)
                .help("Accessibility permission missing – open Settings")
            }
            Button {
                if status.isPaused { engine.resume() } else { engine.pause(for: nil) }
            } label: {
                Image(systemName: status.isPaused ? "play.fill" : "pause.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help(status.isPaused ? "Resume tracking" : "Pause tracking until you resume")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .accessibilityElement(children: .contain)
    }

    private func title(_ status: EngineStatus) -> String {
        if status.isPaused { return "Paused" }
        return status.isTracking ? "Tracking" : "Not tracking"
    }

    private func detail(_ status: EngineStatus) -> String? {
        if let until = status.pausedUntil { return "until \(Format.time(until))" }
        if status.pausedIndefinitely { return "until you resume" }
        if !engine.permissions.hasRequiredPermissions { return "limited" }
        return nil
    }

    private func color(_ status: EngineStatus) -> Color {
        if status.isPaused { return Palette.color(for: .pause) }
        if !status.isTracking { return .gray }
        return engine.permissions.hasRequiredPermissions ? Palette.accent : Palette.warning
    }
}
