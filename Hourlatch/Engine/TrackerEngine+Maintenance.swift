import Foundation
import ServiceManagement
import TrackerClassification
import TrackerCore
import TrackerIntelligence
import TrackerStorage
import TrackerSystem
import TrackerTimeModel

/// Result of one maintenance run (computed off the main actor).
nonisolated struct MaintenanceOutcome: Sendable {
    var purgedRows: Int?
    var backupFileName: String?
    /// Content-free reason when the backup failed (e.g. no access to "Dokumente").
    var backupError: String?
    var errors: [String] = []
}

// MARK: - 24 h purge, daily backup, launch at login

extension TrackerEngine {
    static let maintenanceInterval: TimeInterval = 60 * 60
    nonisolated static let backupInterval: TimeInterval = 24 * 60 * 60

    /// Hourly: purge expired details, back up when the last backup is older than 24 h.
    func startMaintenanceLoop() {
        maintenanceTask?.cancel()
        maintenanceTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(TrackerEngine.maintenanceInterval), tolerance: .seconds(120))
                guard !Task.isCancelled, let self else { return }
                self.runMaintenance()
            }
        }
    }

    /// Purges details older than `detailRetention` and makes the daily backup if due (or `forceBackup`).
    /// The database work runs on a background task; the database is thread-safe.
    /// - Parameter allowFirstBackup: false at launch, so a fresh install does not open the macOS
    ///   "Dokumente" access prompt before the user has seen the app; the first automatic backup then
    ///   happens with the next hourly run.
    func runMaintenance(forceBackup: Bool = false, allowFirstBackup: Bool = true) {
        guard !maintenanceRunning else { return }
        maintenanceRunning = true
        let now = Date()
        let database = self.database
        let retention = settings.detailRetention
        let keep = max(1, settings.backupKeepCount)
        let directory = backupDirectory
        let lastBackup = (try? database.date(forKey: TrackerDatabase.SettingsKey.lastBackupAt)) ?? nil
        let backupDue = forceBackup
            || (settings.backupEnabled && Self.isBackupDue(lastBackup: lastBackup, now: now) && (lastBackup != nil || allowFirstBackup))

        // RAM copies of detail data follow the same retention.
        pruneSegmentFeatures(olderThan: now.addingTimeInterval(-retention))
        forgetRememberedAnswers()

        // Leftovers of an interrupted backup are removed whether backups are enabled or not. The backup folder
        // ("Dokumente") is only touched once a backup was made, so a fresh install gets no access prompt here.
        let cleanBackupFolder = lastBackup != nil

        Task.detached(priority: .utility) { [weak self] in
            let outcome = TrackerEngine.performMaintenance(
                database: database, now: now, retention: retention,
                backup: backupDue, directory: directory, keep: keep, cleanBackupFolder: cleanBackupFolder
            )
            await self?.finishMaintenance(outcome)
        }
    }

    nonisolated static func isBackupDue(lastBackup: Date?, now: Date) -> Bool {
        guard let lastBackup else { return true }
        // A last backup "in the future" means the clock was changed: back up again.
        return now.timeIntervalSince(lastBackup) >= backupInterval || lastBackup > now
    }

    nonisolated static func performMaintenance(
        database: TrackerDatabase, now: Date, retention: TimeInterval,
        backup: Bool, directory: URL, keep: Int, cleanBackupFolder: Bool
    ) -> MaintenanceOutcome {
        var outcome = MaintenanceOutcome()
        // Leftovers of an interrupted backup may contain details.
        database.removeBackupLeftovers(backupDirectory: cleanBackupFolder ? directory : nil)
        do {
            outcome.purgedRows = try database.purgeExpiredDetails(now: now, retention: retention)
        } catch {
            outcome.errors.append("Deleting details: " + engineErrorText(error))
        }
        if backup {
            do {
                outcome.backupFileName = try database.backup(to: directory, keep: keep, now: now).lastPathComponent
            } catch {
                outcome.backupError = backupErrorText(error)
                outcome.errors.append("Backup: " + engineErrorText(error))
            }
        }
        return outcome
    }

    private func finishMaintenance(_ outcome: MaintenanceOutcome) {
        maintenanceRunning = false
        diagnostics.lastPurgeAt = (try? database.date(forKey: TrackerDatabase.SettingsKey.lastPurgeAt)) ?? nil
        diagnostics.lastBackupAt = (try? database.date(forKey: TrackerDatabase.SettingsKey.lastBackupAt)) ?? nil
        // A backup that finished just before "Delete Everything" was deleted with it (lastBackupAt is cleared then).
        if let file = outcome.backupFileName, diagnostics.lastBackupAt != nil { diagnostics.lastBackupFile = file }
        diagnostics.lastBackupError = outcome.backupError
        diagnostics.lastMaintenanceError = outcome.errors.isEmpty ? nil : outcome.errors.joined(separator: "; ")
        if outcome.errors.isEmpty {
            clearStaleError(at: Date())
        }
        if (outcome.purgedRows ?? 0) > 0 {
            refreshReview()
        }
    }

    /// German, content-free text for a failed backup. A missing "Dokumente" permission shows up as a
    /// file-system permission error (errno or Foundation's "no permission" codes).
    nonisolated static func backupErrorText(_ error: Error) -> String {
        let permissionCodes: Set<Int32> = [
            EPERM, EACCES, Int32(NSFileWriteNoPermissionError), Int32(NSFileReadNoPermissionError),
        ]
        if let error = error as? TrackerDatabaseError, error.kind == .fileSystem, permissionCodes.contains(error.code) {
            return "No access to the backup folder – allow “Documents” in System Settings → Privacy & Security → Files & Folders"
        }
        return engineErrorText(error)
    }

    // MARK: Launch at login

    func refreshLaunchAtLogin() {
        let enabled = SMAppService.mainApp.status == .enabled
        if launchAtLogin != enabled { launchAtLogin = enabled }
    }

    /// Whether the login item can be switched (the system finds the app).
    var launchAtLoginAvailable: Bool {
        SMAppService.mainApp.status != .notFound
    }

    /// German description of the login item state for the settings screen.
    var launchAtLoginStatusText: String {
        switch SMAppService.mainApp.status {
        case .enabled: "On"
        case .requiresApproval: "Must be allowed in System Settings (General → Login Items)"
        case .notRegistered: "Off"
        case .notFound: "Unavailable (app not found)"
        @unknown default: "Unknown"
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            showError("Could not change the login item (code \((error as NSError).code))")
        }
        refreshLaunchAtLogin()
    }
}
