import AppKit
import SwiftUI
import TrackerClassification
import TrackerCore
import TrackerTimeModel

/// One screen that `scripts/snapshots.sh` renders to `<name>-light.png` and `<name>-dark.png`
/// (see ``SnapshotRenderer``). Development only.
///
/// ```swift
/// SnapshotScene("menubar") { model in MenuBarView(model: model) }                 // fitting size, no chrome
/// SnapshotScene("main-today", size: CGSize(width: 1040, height: 740), chrome: .window(title: "Overview"),
///               prepare: { $0.requestedSection = .today }) { model in MainWindowView(model: model) }
/// ```
struct SnapshotScene {
    enum Chrome {
        /// Just the view on the window background (menu bar panel, popovers, single cards).
        case none
        /// A normal titled window with unified toolbar; the image includes title bar and toolbar.
        case window(title: String)
    }

    /// File stem, e.g. "main-today". Also what `PTT_SNAPSHOT_SCENES` filters on.
    let name: String
    /// Content size in points; `nil` uses the view's fitting size (give the view a fixed width then).
    let size: CGSize?
    let chrome: Chrome
    /// Minimum time to let the view settle (loads in `.task`, list layout) before the image may be taken.
    /// The renderer then waits until two consecutive captures are identical (at most `maximumSettle`).
    let minimumSettle: TimeInterval
    let maximumSettle: TimeInterval
    /// Runs before each image (light and dark) is rendered: select a sidebar section, put the engine into a state …
    let prepare: @MainActor (AppModel) -> Void
    /// Runs after each image: undo what `prepare` changed, the model is shared by all scenes.
    let cleanup: @MainActor (AppModel) -> Void
    let makeView: @MainActor (AppModel) -> AnyView

    init<Content: View>(
        _ name: String,
        size: CGSize? = nil,
        chrome: Chrome = .none,
        minimumSettle: TimeInterval = 1.0,
        maximumSettle: TimeInterval = 5.0,
        prepare: @escaping @MainActor (AppModel) -> Void = { _ in },
        cleanup: @escaping @MainActor (AppModel) -> Void = { _ in },
        @ViewBuilder content: @escaping @MainActor (AppModel) -> Content
    ) {
        self.name = name
        self.size = size
        self.chrome = chrome
        self.minimumSettle = minimumSettle
        self.maximumSettle = maximumSettle
        self.prepare = prepare
        self.cleanup = cleanup
        self.makeView = { model in AnyView(content(model)) }
    }
}

/// Engine status saved by a scene's `prepare` and restored by its `cleanup`.
@MainActor
private enum SavedStatus {
    static var value: EngineStatus?
}

/// The registry of screens for visual checks. Add a scene for every new screen or state worth looking at.
enum SnapshotScenes {
    static let mainWindowSize = CGSize(width: 1040, height: 740)
    /// `MainWindowView`'s minimum frame.
    static let minimumWindowSize = CGSize(width: 860, height: 560)

    static var all: [SnapshotScene] {
        var scenes: [SnapshotScene] = [
            SnapshotScene("menubar") { model in
                MenuBarView(model: model)
            },
            // The panel while paused (timed pause), and the status item's label on its own.
            SnapshotScene(
                "menubar-paused",
                prepare: { model in
                    guard let engine = model.engine else { return }
                    SavedStatus.value = engine.status
                    var paused = EngineStatus()
                    paused.pausedUntil = Date().addingTimeInterval(45 * 60)
                    engine.status = paused
                },
                cleanup: { model in
                    if let saved = SavedStatus.value { model.engine?.status = saved }
                }
            ) { model in
                MenuBarView(model: model)
            },
            SnapshotScene("menubar-label") { model in
                MenuBarLabel(model: model)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .frame(width: 120, height: 28)
            },
        ]

        // The overview window, with sidebar and toolbar: every section, plus Week per month and custom range and a project detail.
        func main(
            _ name: String,
            _ section: SidebarItem,
            size: CGSize = mainWindowSize,
            settle: TimeInterval = 1.5,
            prepare: @escaping @MainActor (AppModel) -> Void = { _ in },
            cleanup: @escaping @MainActor (AppModel) -> Void = { _ in }
        ) -> SnapshotScene {
            SnapshotScene(
                "main-\(name)",
                size: size,
                chrome: .window(title: "Overview"),
                minimumSettle: settle,
                maximumSettle: 8,
                prepare: { model in
                    model.requestedSection = section
                    prepare(model)
                },
                cleanup: cleanup
            ) { model in
                MainWindowView(model: model)
            }
        }
        scenes.append(main("today", .today))
        scenes.append(main("history-week", .history, settle: 2, prepare: { $0.requestedHistoryPeriod = .week }))
        scenes.append(main("history-month", .history, settle: 2.5, prepare: { $0.requestedHistoryPeriod = .month }))
        scenes.append(main("history-custom", .history, settle: 2.5, prepare: { $0.requestedHistoryPeriod = .custom }))
        scenes.append(main("projects", .projects, settle: 2))
        scenes.append(main("projects-detail", .projects, settle: 2.5, prepare: { $0.requestedProject = .largest }, cleanup: { $0.requestedProject = nil }))
        scenes.append(main("review", .review))
        // The smallest overview window (MainWindowView's minimum size): tiles and cards must still fit.
        scenes.append(main("today-min", .today, size: minimumWindowSize))
        scenes.append(main("history-week-min", .history, size: minimumWindowSize, settle: 2, prepare: { $0.requestedHistoryPeriod = .week }))

        // Single screens in a window without sidebar: states the demo's "now" does not show by itself.
        func screen(
            _ name: String,
            size: CGSize = CGSize(width: 820, height: 620),
            settle: TimeInterval = 2,
            prepare: @escaping @MainActor (AppModel) -> Void = { _ in },
            cleanup: @escaping @MainActor (AppModel) -> Void = { _ in },
            @ViewBuilder content: @escaping @MainActor (TrackerEngine, AppModel) -> some View
        ) -> SnapshotScene {
            SnapshotScene(
                "screen-\(name)",
                size: size,
                chrome: .window(title: "Overview"),
                minimumSettle: settle,
                maximumSettle: 8,
                prepare: prepare,
                cleanup: cleanup
            ) { model in
                if let engine = model.engine {
                    NavigationStack { content(engine, model) }
                }
            }
        }
        // Last week compared with the week before (both complete): trend arrows and "earlier than the previous week",
        // at the width of the smallest window's detail column.
        scenes.append(screen("history-lastweek-narrow", size: CGSize(width: 660, height: 620)) { engine, model in
            HistoryView(engine: engine, model: model, initialOffset: -1)
        })
        // Empty states (docs/10, section 6).
        scenes.append(screen("history-empty") { engine, model in
            HistoryView(engine: engine, model: model, initialOffset: -26)
        })
        scenes.append(screen("today-empty") { engine, _ in
            TodayView(engine: engine, initialDayOffset: -120)
        })
        scenes.append(screen(
            "review-empty",
            prepare: { model in model.engine?.training = TrainingSummary() },
            cleanup: { model in model.engine?.refreshReview() }
        ) { engine, _ in
            TrainView(engine: engine, refreshesOnAppear: false)
        })
        // Tall variants without window chrome: the whole scrolling content of the longer screens at once.
        func tall(
            _ name: String,
            prepare: @escaping @MainActor (AppModel) -> Void = { _ in },
            cleanup: @escaping @MainActor (AppModel) -> Void = { _ in },
            @ViewBuilder content: @escaping @MainActor (TrackerEngine, AppModel) -> some View
        ) -> SnapshotScene {
            SnapshotScene(
                "tall-\(name)",
                size: CGSize(width: 840, height: 2100),
                minimumSettle: 2.5,
                maximumSettle: 8,
                prepare: prepare,
                cleanup: cleanup
            ) { model in
                if let engine = model.engine {
                    NavigationStack { content(engine, model) }
                }
            }
        }
        scenes.append(tall("today") { engine, _ in TodayView(engine: engine, expandsBlocks: true) })
        // A complete day: ends with free time (hatched in the day bar and listed in the legend).
        scenes.append(tall("yesterday") { engine, _ in TodayView(engine: engine, expandsBlocks: true, initialDayOffset: -1) })
        scenes.append(tall("history-week", prepare: { $0.requestedHistoryPeriod = .week }) { engine, model in
            HistoryView(engine: engine, model: model)
        })
        scenes.append(tall("history-month", prepare: { $0.requestedHistoryPeriod = .month }) { engine, model in
            HistoryView(engine: engine, model: model)
        })
        scenes.append(tall("history-lastweek") { engine, model in
            HistoryView(engine: engine, model: model, initialOffset: -1)
        })
        scenes.append(tall("settings-detection") { engine, _ in
            DetectionSettingsTab(engine: engine).frame(width: 680)
        })
        scenes.append(tall("projects-detail", prepare: { $0.requestedProject = .largest }, cleanup: { $0.requestedProject = nil }) { engine, model in
            AreasView(engine: engine, model: model)
        })
        // "Areas & Projects": the editor sheets' content and an area detail.
        scenes.append(SnapshotScene("areas-new-project", chrome: .window(title: "New Project"), minimumSettle: 1.5) { model in
            if let engine = model.engine {
                ProjectEditorSheet(engine: engine, project: nil, areaID: engine.activeAreas.first?.id)
            }
        })
        scenes.append(SnapshotScene("areas-edit-project", chrome: .window(title: "Edit Project"), minimumSettle: 1.5) { model in
            if let engine = model.engine, let project = engine.projects.first(where: { $0.hasDetectionHints }) ?? engine.projects.first {
                ProjectEditorSheet(engine: engine, project: project, areaID: project.areaID)
            }
        })
        scenes.append(SnapshotScene("areas-edit-area", chrome: .window(title: "Edit Area"), minimumSettle: 1.5) { model in
            if let engine = model.engine, let area = engine.activeAreas.first {
                AreaEditorSheet(engine: engine, area: area)
            }
        })
        scenes.append(screen("areas-area-detail", size: CGSize(width: 820, height: 640), settle: 2.5) { engine, model in
            AreaDetailPreview(engine: engine)
        })

        // The export sheet's content.
        scenes.append(SnapshotScene("export", chrome: .window(title: "Export")) { model in
            if let engine = model.engine {
                ExportView(engine: engine)
            }
        })

        // Every tab of the settings window.
        for tab in SettingsTab.allCases {
            scenes.append(SnapshotScene(
                "settings-\(tab.rawValue)",
                chrome: .window(title: tab.title),
                minimumSettle: 3,
                prepare: { model in model.requestedSettingsTab = tab }
            ) { model in
                SettingsView(model: model)
            })
        }
        return scenes
    }

    /// Scenes selected by `PTT_SNAPSHOT_SCENES` (comma-separated names or name prefixes), or all.
    static func selected(filter: String?) -> [SnapshotScene] {
        let patterns = (filter ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !patterns.isEmpty else { return all }
        return all.filter { scene in patterns.contains { scene.name.hasPrefix($0) } }
    }
}

/// The detail of the first area with its overview loaded (snapshot only).
private struct AreaDetailPreview: View {
    let engine: TrackerEngine
    @State private var overview: AreaOverview?
    @State private var sheet: AreaSheet?
    @State private var path: [AreaRoute] = []

    var body: some View {
        AreaDetailView(engine: engine, areaID: engine.activeAreas.first?.id, overview: overview, sheet: $sheet, path: $path)
            .task { overview = try? await engine.areaOverview() }
    }
}
