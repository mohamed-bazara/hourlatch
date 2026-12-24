import AppKit
import SwiftUI
import TrackerCore

/// Tabs of the settings window (docs/10, section 4).
enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case detection
    case privacy
    case permissions

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .detection: "Detection"
        case .privacy: "Privacy"
        case .permissions: "Permissions"
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .detection: "wand.and.stars"
        case .privacy: "hand.raised"
        case .permissions: "lock.shield"
        }
    }
}

/// The settings window (⌘, and the gear menu in the menu bar panel).
struct SettingsView: View {
    static let windowID = "settings"

    let model: AppModel
    @State private var tab: SettingsTab = .general

    var body: some View {
        Group {
            if let engine = model.engine {
                TabView(selection: $tab) {
                    ForEach(SettingsTab.allCases) { item in
                        content(for: item, engine: engine)
                            .tabItem { Label(item.title, systemImage: item.systemImage) }
                            .tag(item)
                    }
                }
            } else {
                ContentUnavailableView(
                    "Time tracking could not start",
                    systemImage: "exclamationmark.triangle",
                    description: Text(model.startupError ?? "Unknown error")
                )
            }
        }
        .frame(width: 680, height: 640)
        .onAppear {
            applyRequestedTab()
            WindowPresence.opened(Self.windowID)
        }
        .onDisappear {
            WindowPresence.closed(Self.windowID)
        }
        .onChange(of: model.requestedSettingsTab) { applyRequestedTab() }
        .background {
            // A menu bar app's settings window must come to the front, above the app that was active.
            WindowAccessor { window in
                guard !DevTools.isSnapshotRun else { return }
                window.orderFrontRegardless()
                window.makeKey()
            }
        }
    }

    private func applyRequestedTab() {
        guard let requested = model.requestedSettingsTab else { return }
        tab = requested
        model.requestedSettingsTab = nil
    }

    @ViewBuilder
    private func content(for tab: SettingsTab, engine: TrackerEngine) -> some View {
        switch tab {
        case .general: GeneralSettingsTab(engine: engine)
        case .detection: DetectionSettingsTab(engine: engine)
        case .privacy: PrivacySettingsTab(engine: engine)
        case .permissions: PermissionsSettingsTab(engine: engine)
        }
    }
}

extension TrackerEngine {
    /// A binding to one setting; changes are saved and applied right away.
    func settingBinding<Value>(_ keyPath: WritableKeyPath<TrackerSettings, Value>) -> Binding<Value> {
        Binding(
            get: { self.settings[keyPath: keyPath] },
            set: { value in self.updateSettings { $0[keyPath: keyPath] = value } }
        )
    }
}

// MARK: - Shared rows

/// A stepper for a duration setting ("Distraction after 60 s").
struct DurationStepper: View {
    enum Unit {
        case seconds
        case minutes

        var factor: Double { self == .seconds ? 1 : 60 }
        var label: String { self == .seconds ? "s" : "min" }
    }

    let title: String
    @Binding var seconds: TimeInterval
    let unit: Unit
    let range: ClosedRange<Int>
    var step: Int = 1

    var body: some View {
        let value = Int((seconds / unit.factor).rounded())
        LabeledContent(title) {
            HStack(spacing: 6) {
                Text("\(value) \(unit.label)")
                    .monospacedDigit()
                Stepper(
                    title,
                    value: Binding(get: { value }, set: { seconds = TimeInterval($0) * unit.factor }),
                    in: range,
                    step: step
                )
                .labelsHidden()
            }
        }
    }
}

/// A list entry with a remove button.
struct RemovableRow<Content: View>: View {
    let remove: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(spacing: 8) {
            content()
            Spacer(minLength: 8)
            Button(role: .destructive, action: remove) {
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Remove")
            .accessibilityLabel("Remove")
        }
    }
}

func nonEmpty(_ value: String) -> String? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}
