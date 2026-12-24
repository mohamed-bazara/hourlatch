import AppKit
import Foundation
import TrackerCore
import TrackerStorage

/// Development switches, read from the environment (docs/10, section 6). Both only work with a *separate*
/// database (`PTT_DATABASE_PATH` pointing elsewhere than `TrackerDatabase.defaultURL()`); the real database
/// is never seeded or rendered.
///
/// | Variable | Effect |
/// |---|---|
/// | `PTT_DEMO_DATA=1` | Fill an empty database with three weeks of synthetic data (``DemoDataSeeder``). Without `PTT_SNAPSHOT_DIR` the app then runs normally on that database, which also needs its own `PTT_BACKUP_DIR` (the daily backup must not rotate real backups away). |
/// | `PTT_SNAPSHOT_DIR=<dir>` | Do not capture anything (no monitor, no permission prompts, no LLM): render the ``SnapshotScenes`` to `<dir>/<scene>-light.png` / `-dark.png` and quit (exit code 0 = all fine). |
/// | `PTT_SNAPSHOT_SCENES=a,b` | Only scenes whose name starts with one of these. |
///
/// `scripts/snapshots.sh` sets everything up.
enum DevTools {
    private static var environment: [String: String] { ProcessInfo.processInfo.environment }

    /// This launch only renders snapshots (decided from the environment; checked again in `handleLaunch`).
    static var isSnapshotRun: Bool { snapshotDirectory != nil }

    static var snapshotDirectory: URL? {
        nonEmpty(environment["PTT_SNAPSHOT_DIR"]).map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    }

    static var demoDataRequested: Bool { environment["PTT_DEMO_DATA"] == "1" }

    /// Called first in `applicationDidFinishLaunching`. Returns true when the normal start (capturing) must not
    /// run, i.e. for a snapshot run.
    static func handleLaunch(model: AppModel) -> Bool {
        guard demoDataRequested || isSnapshotRun else { return false }

        guard let engine = model.engine else {
            log("DevTools: engine unavailable – \(model.startupError ?? "unknown error")")
            if isSnapshotRun { exit(2) }
            return false
        }
        guard TrackerEngine.usesCustomDatabase, !DemoDataSeeder.isRealDatabase(engine.database) else {
            log("DevTools: PTT_DEMO_DATA / PTT_SNAPSHOT_DIR need a separate database (PTT_DATABASE_PATH) – ignored.")
            // A snapshot run must neither touch the real database nor start capturing by accident.
            if isSnapshotRun { exit(2) }
            return false
        }

        if demoDataRequested {
            if isSnapshotRun || usesSeparateBackupDirectory {
                seedDemoData(engine)
            } else {
                log("DevTools: demo data also needs its own PTT_BACKUP_DIR (or demo backups would end up among the real ones) – not created.")
            }
        }

        guard let directory = snapshotDirectory else { return false }
        let filter = nonEmpty(environment["PTT_SNAPSHOT_SCENES"])
        applyDemoStatus(engine)
        Task { @MainActor in
            let code = await SnapshotRenderer.run(model: model, directory: directory, sceneFilter: filter)
            if code == 0 {
                NSApp.terminate(nil)
            } else {
                exit(code)
            }
        }
        return true
    }

    /// Content-free progress and error lines for the developer (stderr). Never titles, URLs or other details.
    static func log(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    // MARK: - Private

    private static var usesSeparateBackupDirectory: Bool {
        guard let path = nonEmpty(environment["PTT_BACKUP_DIR"]) else { return false }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        func canonical(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
        return canonical(url) != canonical(TrackerDatabase.defaultBackupDirectory())
    }

    private static func seedDemoData(_ engine: TrackerEngine) {
        do {
            if let result = try DemoDataSeeder.seedIfEmpty(engine.database, settings: engine.settings) {
                log("DevTools: demo data created – \(result.activeDays) days, \(result.segments) segments, "
                    + "\(result.presenceIntervals) presence intervals, \(result.rules) rules")
            } else {
                log("DevTools: the database already contains data – demo data skipped")
            }
        } catch {
            log("DevTools: demo data failed: \(engineErrorText(error))")
        }
        engine.reloadProjects()
        engine.reloadRules()
        engine.refreshToday()
        engine.refreshReview()
        engine.dataVersion += 1
    }

    /// The engine is not started in a snapshot run; show the menu bar state as if it were capturing the latest
    /// recorded segment.
    private static func applyDemoStatus(_ engine: TrackerEngine) {
        engine.refreshToday()
        engine.refreshReview()
        let now = Date()
        var status = EngineStatus()
        status.isTracking = true
        status.lastSampleAt = now
        if let latest = try? engine.database.latestSegment(), now.timeIntervalSince(latest.end) < 10 * 60 {
            let classification = latest.classification
            status.currentAppName = latest.appName
            status.currentProject = classification.projectName
            status.currentCategoryID = classification.categoryID
            status.currentAreaID = engine.liveAreaID(for: classification)
            status.currentActivity = classification.activityType
            status.canAssignCurrent = true
            status.currentSince = latest.start
            if classification.productivity == .distracting {
                status.liveState = .distraction
            } else if classification.scope == .personal {
                status.liveState = .personal
            } else if classification.activityType == .meeting {
                status.liveState = .meeting
            } else {
                status.liveState = .work
            }
        }
        engine.status = status
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
