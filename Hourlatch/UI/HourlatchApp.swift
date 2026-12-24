import AppKit
import Observation
import SwiftUI
import TrackerSystem

/// Holds the engine (or the reason it could not start) and the navigation requests between the menu bar,
/// the overview and the settings window. One instance per process.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let engine: TrackerEngine?
    let startupError: String?
    /// The required Accessibility permission was missing at launch: the overview opens together with the
    /// settings on "Berechtigungen".
    let opensSetupAtLaunch: Bool
    /// Section the overview window should show next (set before opening it).
    var requestedSection: SidebarItem?
    /// Tab the settings window should show next (set before opening it).
    var requestedSettingsTab: SettingsTab?
    /// The export sheet of the overview (toolbar button, "Ablage → Exportieren …").
    var isExportPresented = false
    /// Period the "Week" screen should switch to next.
    var requestedHistoryPeriod: HistoryPeriod?
    /// Project whose detail "Areas & Projects" should open next.
    var requestedProject: ProjectRequest?

    private init() {
        do {
            engine = try TrackerEngine.makeDefault()
            startupError = nil
        } catch {
            engine = nil
            startupError = engineErrorText(error)
        }
        // A snapshot run (DevTools) renders offscreen only and must not open the window.
        opensSetupAtLaunch = !DevTools.isSnapshotRun && (engine.map { !$0.permissions.hasRequiredPermissions } ?? false)
        requestedSettingsTab = opensSetupAtLaunch ? .permissions : nil
    }
}

/// Which project detail to open.
enum ProjectRequest: Equatable {
    /// The project with the most time in the shown period.
    case largest
    case named(String)
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Development: demo data and offscreen snapshots, only with a separate database (see DevTools).
        if DevTools.handleLaunch(model: AppModel.shared) { return }
        // Two instances (e.g. a debug build and the login item) must not write into the same database.
        if !TrackerEngine.usesCustomDatabase, Self.anotherInstanceIsRunning {
            NSApp.terminate(nil)
            return
        }
        AppModel.shared.engine?.start()
    }

    /// Back from System Settings (or the menu bar panel opened): permissions may have changed.
    func applicationDidBecomeActive(_ notification: Notification) {
        AppModel.shared.engine?.permissions.refresh()
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.engine?.shutdown()
    }

    /// A menu bar app keeps running when its last window closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    private static var anotherInstanceIsRunning: Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .contains { $0.processIdentifier != me && !$0.isTerminated }
    }
}

@main
struct HourlatchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(model: model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Window("Overview", id: MainWindowView.windowID) {
            MainWindowView(model: model)
        }
        .defaultSize(width: 1040, height: 740)
        // Without the required permission the overview opens at launch (and with it the settings on
        // "Berechtigungen"), so the degraded tracking (no titles, projects or addresses) is visible right away.
        .defaultLaunchBehavior(model.opensSetupAtLaunch ? .presented : .suppressed)
        .restorationBehavior(.disabled)
        .commands {
            AppCommands(model: model)
        }

        Settings {
            SettingsView(model: model)
        }
    }
}

/// Menu commands: "Ablage → Exportieren …" (⌘E) and the four sections (⌘1–⌘4) in "Darstellung".
struct AppCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .importExport) {
            Button("Export…") {
                model.isExportPresented = true
                openOverview()
            }
            .keyboardShortcut("e")
            .disabled(model.engine == nil)
        }
        CommandGroup(before: .sidebar) {
            ForEach(Array(SidebarItem.allCases.enumerated()), id: \.element) { index, item in
                Button(item.title) {
                    model.requestedSection = item
                    openOverview()
                }
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
            Divider()
        }
    }

    private func openOverview() {
        openWindow(id: MainWindowView.windowID)
        NSApp.activate()
    }
}

/// While the overview or the settings window is open the app shows a Dock icon and a main menu (regular
/// activation policy); when the last of them closes it becomes a pure menu bar app again.
@MainActor
enum WindowPresence {
    private static var openWindows: Set<String> = []

    static func opened(_ id: String) {
        guard !DevTools.isSnapshotRun else { return }
        openWindows.insert(id)
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate()
    }

    static func closed(_ id: String) {
        guard !DevTools.isSnapshotRun else { return }
        openWindows.remove(id)
        if openWindows.isEmpty {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    /// Opens (or brings back) the settings window in front of other apps, on `tab` if given.
    static func showSettings(_ tab: SettingsTab? = nil, model: AppModel, openSettings: OpenSettingsAction) {
        if let tab { model.requestedSettingsTab = tab }
        if !DevTools.isSnapshotRun {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
        }
        openSettings()
    }
}

/// Gives access to the hosting `NSWindow` (to bring the settings window of this menu bar app to the front).
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            if let window = view?.window { onWindow(window) }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
