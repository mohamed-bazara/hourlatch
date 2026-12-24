import SwiftUI
import TrackerCore

/// "General": start at login, menu bar, day boundary, thresholds of the time model.
struct GeneralSettingsTab: View {
    let engine: TrackerEngine

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { engine.launchAtLogin }, set: { engine.setLaunchAtLogin($0) })) {
                    Text("Start at login")
                    if engine.launchAtLogin == false, engine.launchAtLoginStatusText != "Off" {
                        Text(engine.launchAtLoginStatusText)
                    }
                }
                // Without a registrable app (e.g. a build outside "Programme") switching would only fail.
                .disabled(!engine.launchAtLoginAvailable)
                Toggle(isOn: engine.settingBinding(\.showWorkTimeInMenuBar)) {
                    Text("Show work time in the menu bar")
                    Text("Today's work time next to the icon, e.g. “3:25”.")
                }
                Toggle(isOn: Binding(
                    get: { engine.settings.trackingEnabled },
                    set: { $0 ? engine.resume() : engine.pause(for: nil) }
                )) {
                    Text("Time tracking on")
                    Text("Tracking is paused while this is off.")
                }
            } header: {
                Text("Startup and Menu Bar")
            }

            Section {
                Picker("New day starts at", selection: engine.settingBinding(\.dayBoundaryHour)) {
                    ForEach(0 ... 12, id: \.self) { hour in
                        Text("\(hour):00").tag(hour)
                    }
                }
            } header: {
                Text("Day Change")
            } footer: {
                Text("Until this time, work after midnight still counts toward the previous day.")
                    .foregroundStyle(.secondary)
            }

            Section {
                DurationStepper(title: "Distraction after", seconds: engine.settingBinding(\.distractionThreshold), unit: .seconds, range: 10 ... 600, step: 10)
                DurationStepper(title: "Distraction becomes a break after", seconds: engine.settingBinding(\.distractionToPauseThreshold), unit: .minutes, range: 1 ... 60)
                DurationStepper(title: "Personal after", seconds: engine.settingBinding(\.personalThreshold), unit: .seconds, range: 10 ... 600, step: 10)
                DurationStepper(title: "Away without input after", seconds: engine.settingBinding(\.idleAwayThreshold), unit: .minutes, range: 1 ... 60)
                DurationStepper(title: "… with background work after", seconds: engine.settingBinding(\.idleAwayThresholdWithBackgroundWork), unit: .minutes, range: 1 ... 120)
                DurationStepper(title: "Away becomes a break after", seconds: engine.settingBinding(\.awayToPauseThreshold), unit: .minutes, range: 1 ... 180)
                DurationStepper(title: "Locked/asleep becomes a break after", seconds: engine.settingBinding(\.lockToPauseThreshold), unit: .minutes, range: 1 ... 120)
            } header: {
                Text("Distraction, Break, Away")
            } footer: {
                Text("Thresholds apply retroactively: days are re-evaluated with the new values.")
                    .foregroundStyle(.secondary)
            }

            Section {
                DurationStepper(title: "Workday starts after working for", seconds: engine.settingBinding(\.workdayStartMinimumWork), unit: .minutes, range: 1 ... 60)
                DurationStepper(title: "Meeting prep and follow-up", seconds: engine.settingBinding(\.meetingPrepWindow), unit: .minutes, range: 0 ... 120, step: 5)
                DurationStepper(title: "localhost counts toward the code project of the last", seconds: engine.settingBinding(\.localhostAttributionWindow), unit: .minutes, range: 5 ... 240, step: 5)
                DurationStepper(title: "Fill gaps within the same project up to", seconds: engine.settingBinding(\.projectGapThreshold), unit: .minutes, range: 0 ... 30)
            } header: {
                Text("Workday and Projects")
            } footer: {
                Text("Unassigned time, e.g. in Finder, counts toward the project if you worked on it before and after. 0 turns this off.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { engine.refreshLaunchAtLogin() }
    }
}
