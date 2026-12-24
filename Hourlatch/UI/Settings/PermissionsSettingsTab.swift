import SwiftUI
import TrackerCore
import TrackerIntelligence
import TrackerStorage
import TrackerSystem
import TrackerTimeModel

/// "Berechtigungen": permission status with request buttons, local AI availability, the live view
/// "What the App Sees Right Now" and the engine's counters (formerly "Diagnostics").
struct PermissionsSettingsTab: View {
    let engine: TrackerEngine
    @State private var live: LiveSnapshot?

    var body: some View {
        Form {
            permissionsSection
            aiSection
            liveSection
            engineSection
        }
        .formStyle(.grouped)
        .onAppear { engine.permissions.refresh() }
        .task {
            // The live view is read every 2 s while this tab is visible, never stored.
            while !Task.isCancelled {
                live = engine.liveSnapshot()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    // MARK: Permissions

    private var permissionsSection: some View {
        Section {
            PermissionRow(title: "Accessibility", detail: "Required: window title, document path, browser profile", kind: .accessibility, engine: engine)
            PermissionRow(title: "Automation → Safari", detail: "Recommended: address of the active tab", kind: .automationSafari, engine: engine)
            PermissionRow(title: "Automation → Google Chrome", detail: "Recommended: address and Incognito detection – without it, Chrome titles are withheld", kind: .automationChrome, engine: engine)
            PermissionRow(title: "Screen Recording", detail: "Optional: text recognition (OCR) of the active window, in memory only", kind: .screenRecording, engine: engine)
            PermissionRow(title: "Calendar", detail: "Optional: current event → project", kind: .calendar, engine: engine)
            backupAccessRow
        } header: {
            HStack {
                Text("Permissions")
                Spacer()
                Button("Check Again") { engine.permissions.refresh() }
                    .buttonStyle(.link)
                    .font(.callout)
            }
        }
    }

    /// "Dokumente" (Files & Folders) cannot be queried without touching the folder, so the row shows the
    /// result of the last backup instead.
    private var backupAccessRow: some View {
        let diagnostics = engine.diagnostics
        let failed = diagnostics.lastBackupError != nil
        let done = diagnostics.lastBackupAt != nil
        return HStack(spacing: 10) {
            StatusSymbol(state: failed ? .problem : (done ? .ok : .open))
            VStack(alignment: .leading, spacing: 2) {
                Text("Documents (Backup)")
                Text(diagnostics.lastBackupError
                    ?? "For the daily backup without details in the “Documents” folder. macOS asks at the first backup.")
                    .font(.caption)
                    .foregroundStyle(failed ? Palette.warning : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if !engine.settings.backupEnabled {
                Text("Backup off").foregroundStyle(.secondary)
            } else if failed || !done {
                Button("Create Backup") { engine.runMaintenance(forceBackup: true) }
            } else {
                Text(Format.dateTime(diagnostics.lastBackupAt))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    // MARK: AI

    private var aiSection: some View {
        let diagnostics = engine.diagnostics
        let availability = diagnostics.llmAvailability ?? LocalLLMClassifier.availability
        return Section("Local AI and Text Recognition") {
            HStack(spacing: 10) {
                StatusSymbol(state: availability.isAvailable ? .ok : .problem)
                Text(availability.displayDescription)
            }
            LabeledContent("AI in Settings", value: engine.settings.llmEnabled ? "on" : "off")
            LabeledContent("Queue") {
                Text("\(diagnostics.llmQueueLength)" + (diagnostics.llmBusy ? " · request running" : "")).monospacedDigit()
            }
            LabeledContent("Requests / errors") {
                Text("\(diagnostics.llmRequests) / \(diagnostics.llmErrors)").monospacedDigit()
            }
            LabeledContent("Last duration") {
                Text(diagnostics.llmLastDuration.map { String(format: "%.1f s", $0) } ?? "–").monospacedDigit()
            }
            LabeledContent("Text recognition", value: engine.settings.ocrEnabled ? "on" : "off")
            LabeledContent("Screen recording allowed", value: ScreenTextReader.hasScreenCapturePermission ? "yes" : "no")
            LabeledContent("Text recognitions so far") {
                Text("\(diagnostics.ocrCaptures)").monospacedDigit()
            }
        }
    }

    // MARK: Live

    private var liveSection: some View {
        Section {
            if let live, live.trackingPaused {
                LabeledContent("Status", value: "paused – nothing is being read")
            } else if let live {
                LabeledContent("App") {
                    HStack(spacing: 6) {
                        AppIconView(bundleID: live.bundleID, size: 16)
                        Text(live.appName ?? "– (locked / no app)")
                    }
                }
                LabeledContent("Window title") {
                    Text(live.windowTitle ?? withheldText(live))
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
                LabeledContent("Address (host only)", value: live.urlHost ?? "–")
                LabeledContent("Document", value: live.documentName ?? "–")
                LabeledContent("Browser profile", value: live.browserProfile ?? "–")
                LabeledContent("Private window / privacy zone", value: "\(yesNo(live.isPrivateWindow)) / \(yesNo(live.isPrivacyZone))")
                LabeledContent("Domain / project hint", value: "\(live.domain ?? "–") / \(live.projectHint ?? "–")")
                if let classification = live.classification {
                    LabeledContent("Classification") {
                        Text(classificationText(classification) + (live.shouldAskLLM ? " · AI will be asked" : ""))
                            .lineLimit(2)
                    }
                }
                LabeledContent("No input for", value: Format.duration(live.idleSeconds))
                LabeledContent("Locked / Secure Input", value: "\(yesNo(live.screenLocked)) / \(yesNo(live.secureInput))")
                LabeledContent("Microphone / camera", value: "\(yesNo(live.microphoneInUse)) / \(yesNo(live.cameraInUse))")
                LabeledContent("Meeting", value: yesNo(live.inMeeting) + (live.calendarEventRunning ? " · event running" : ""))
                LabeledContent("Background work", value: live.backgroundWork.isEmpty ? "–" : live.backgroundWork.joined(separator: ", "))
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
            }
        } header: {
            Text("What the App Sees Right Now")
        } footer: {
            Text("Read again every 2 seconds while this section is open, and never stored.")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Engine

    private var engineSection: some View {
        let diagnostics = engine.diagnostics
        return Section("Tracking and Storage") {
            LabeledContent("Status", value: engine.status.isTracking ? "recording" : (engine.status.isPaused ? "paused" : "stopped"))
            LabeledContent("Last sample", value: Format.dateTime(engine.sampling.lastSampleAt))
            LabeledContent("Samples / new segments") {
                Text("\(engine.sampling.samples) / \(engine.sampling.segmentsStarted)").monospacedDigit()
            }
            LabeledContent("Database errors") {
                Text("\(diagnostics.databaseErrors)").monospacedDigit()
            }
            LabeledContent("Monitor") {
                let monitor = engine.monitor.diagnostics
                Text("running: \(yesNo(monitor.isRunning)) · background work: \(monitor.backgroundWorkCount) · slow apps: \(monitor.unresponsiveAppCount)")
            }
            LabeledContent("Database") {
                Text(engine.database.fileURL?.path(percentEncoded: false) ?? "in memory")
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            LabeledContent("Last backup", value: Format.dateTime(diagnostics.lastBackupAt) + (diagnostics.lastBackupFile.map { " (\($0))" } ?? ""))
            LabeledContent("Details last deleted", value: Format.dateTime(diagnostics.lastPurgeAt))
            if let error = diagnostics.lastMaintenanceError {
                LabeledContent("Maintenance") { Text(error).foregroundStyle(.red) }
            }
            if let error = engine.lastError {
                LabeledContent("Last error (\(Format.time(engine.lastErrorAt)))") { Text(error).foregroundStyle(.red) }
            }
        }
    }

    private func yesNo(_ value: Bool) -> String { value ? "yes" : "no" }

    private func withheldText(_ live: LiveSnapshot) -> String {
        if live.contentPending { return "(withheld, reading address)" }
        if live.contentWithheld { return "(withheld: address unknown or private window not ruled out)" }
        return "–"
    }

    private func classificationText(_ classification: Classification) -> String {
        let areaID = engine.liveAreaID(for: classification)
        var parts = [engine.areas.first { $0.id == areaID }?.name ?? "Unassigned"]
        if let project = engine.projectDisplayName(classification.projectName, areaID: areaID) { parts.append(project) }
        parts.append(classification.activityType.displayName)
        parts.append(TimeModelLabels.name(of: classification.scope))
        parts.append(String(format: "%.0f %%", classification.confidence * 100))
        parts.append(TimeModelLabels.name(of: classification.source))
        return parts.joined(separator: " · ")
    }
}

/// Green check / orange warning / open circle.
private struct StatusSymbol: View {
    enum State {
        case ok
        case problem
        case open
    }

    let state: State

    var body: some View {
        Group {
            switch state {
            case .ok:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.accent)
            case .problem:
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Palette.warning)
            case .open:
                Image(systemName: "circle.dashed").foregroundStyle(.secondary)
            }
        }
        .font(.title3)
        .frame(width: 22)
        .accessibilityLabel(state == .ok ? "granted" : (state == .problem ? "missing" : "open"))
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let kind: PermissionKind
    let engine: TrackerEngine

    var body: some View {
        let status = engine.permissions.status(for: kind)
        HStack(spacing: 10) {
            StatusSymbol(state: status.isGranted ? .ok : (kind == .accessibility ? .problem : .open))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if status.isGranted {
                Text("granted").foregroundStyle(.secondary)
            } else {
                Text(statusText(status))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Menu("Allow") {
                    Button("Request") { request() }
                    Button("Open System Settings") { engine.permissions.openSystemSettings(for: kind) }
                } primaryAction: {
                    request()
                }
                .fixedSize()
            }
        }
    }

    private func statusText(_ status: PermissionStatus) -> String {
        switch status {
        case .granted: "granted"
        case .denied: "not allowed"
        case .notDetermined: "not requested"
        case .restricted: "limited"
        case .targetNotRunning: "Browser not running"
        }
    }

    private func request() {
        let permissions = engine.permissions
        switch kind {
        case .accessibility:
            permissions.requestAccessibility()
        case .screenRecording:
            permissions.requestScreenRecording()
        case .automationSafari, .automationChrome:
            guard let target = kind.automationTarget else { return }
            Task { await permissions.requestAutomation(bundleID: target) }
        case .calendar:
            Task { await permissions.requestCalendar() }
        }
    }
}
