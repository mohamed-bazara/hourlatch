import AppKit
import SwiftUI
import TrackerCore
import UniformTypeIdentifiers

/// "Privacy": privacy zones, local AI / OCR / calendar, retention, backup, deleting all data.
struct PrivacySettingsTab: View {
    let engine: TrackerEngine
    @State private var confirmDelete = false

    var body: some View {
        Form {
            PrivacyZonesSection(engine: engine)

            Section {
                Toggle(isOn: engine.settingBinding(\.llmEnabled)) {
                    Text("Local AI")
                    Text("Apple Intelligence on this Mac, without the internet.")
                }
                DurationStepper(title: "Ask AI only after", seconds: engine.settingBinding(\.llmMinContextDuration), unit: .seconds, range: 5 ... 300, step: 5)
                    .disabled(!engine.settings.llmEnabled)
                Toggle(isOn: engine.settingBinding(\.ocrEnabled)) {
                    Text("Text recognition (OCR) of the active window")
                    Text("Only when the AI is unsure; the text stays in memory.")
                }
                DurationStepper(title: "OCR at most every", seconds: engine.settingBinding(\.ocrMinInterval), unit: .seconds, range: 30 ... 1800, step: 30)
                    .disabled(!engine.settings.ocrEnabled)
                Toggle(isOn: engine.settingBinding(\.calendarEnabled)) {
                    Text("Read calendar")
                    Text("The current event helps assign meetings to a project.")
                }
            } header: {
                Text("Local AI, Text Recognition, Calendar")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("AI use: balanced").fontWeight(.medium)
                    Text("Every new context that is in front for at least \(Format.duration(engine.settings.llmMinContextDuration)) and is not settled by a custom, learned or project rule is evaluated once locally (area, project, activity, short topic) and cached per context. Built-in rules are only a suggestion. Nothing is evaluated while the screen is locked, while you are away, or on battery below 20%.")
                }
                .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Details (titles, addresses, paths, raw topics)") {
                    Text("deleted after \(Int((engine.settings.detailRetention / 3600).rounded())) hours")
                }
                LabeledContent("Last deleted", value: Format.dateTime(engine.diagnostics.lastPurgeAt))
            } header: {
                Text("Retention")
            } footer: {
                Text("Only the app, domain, area, project, activity, a short sanitized AI topic (at most 5 words, without email addresses, web addresses and long numbers; the AI is told not to mention names) and times are kept long-term.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Daily backup (without details)", isOn: engine.settingBinding(\.backupEnabled))
                LabeledContent("Backups to keep") {
                    HStack(spacing: 6) {
                        Text("\(engine.settings.backupKeepCount)").monospacedDigit()
                        Stepper("Backups to keep", value: engine.settingBinding(\.backupKeepCount), in: 1 ... 60)
                            .labelsHidden()
                    }
                }
                LabeledContent("Folders") {
                    Text(engine.backupDirectory.path(percentEncoded: false))
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                LabeledContent("Last backup", value: Format.dateTime(engine.diagnostics.lastBackupAt))
                if let error = engine.diagnostics.lastBackupError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Palette.warning)
                }
                HStack {
                    Spacer()
                    Button("Create Backup Now") { engine.runMaintenance(forceBackup: true) }
                }
            } header: {
                Text("Backup")
            }

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Delete all data")
                        Text("Times, details, projects, rules, AI cache and backups. Settings are kept.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Delete…", role: .destructive) { confirmDelete = true }
                }
            } header: {
                Text("Data")
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Delete all data?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Everything", role: .destructive) { engine.deleteAllData() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deletes all recorded times, details, projects, learned rules, the AI cache and all backups. Settings are kept. This cannot be undone.")
        }
    }
}

// MARK: - Privacy zones

private struct PrivacyZonesSection: View {
    let engine: TrackerEngine
    @State private var appName = ""
    @State private var domain = ""
    @State private var keyword = ""
    @State private var showsApps = false
    @State private var showsDomains = false
    @State private var showsKeywords = false

    var body: some View {
        Section {
            let zones = engine.settings.privacyZones
            DisclosureGroup(isExpanded: $showsApps) {
                ForEach(zones.bundleIDs, id: \.self) { bundleID in
                    RemovableRow {
                        engine.updateSettings { $0.privacyZones.bundleIDs.removeAll { $0 == bundleID } }
                    } content: {
                        AppIconView(bundleID: bundleID, size: 18)
                        Text(AppIconCache.name(for: bundleID) ?? bundleID)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if AppIconCache.name(for: bundleID) != nil {
                            Text(bundleID)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
                ForEach(zones.appNames, id: \.self) { name in
                    RemovableRow {
                        engine.updateSettings { $0.privacyZones.appNames.removeAll { $0 == name } }
                    } content: {
                        SymbolIcon(systemImage: "character.textbox", size: 18)
                        Text(name).lineLimit(1)
                        Text("App name").font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    TextField("App name", text: $appName, prompt: Text("App name"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { addAppName() }
                    Button("Add") { addAppName() }
                        .disabled(nonEmpty(appName) == nil)
                    Button("Choose App…") { chooseApp() }
                }
            } label: {
                zoneLabel("Apps", count: zones.bundleIDs.count + zones.appNames.count, systemImage: "app.badge.checkmark")
            }

            DisclosureGroup(isExpanded: $showsDomains) {
                ForEach(zones.domains, id: \.self) { zoneDomain in
                    RemovableRow {
                        engine.updateSettings { $0.privacyZones.domains.removeAll { $0 == zoneDomain } }
                    } content: {
                        SymbolIcon(systemImage: "globe", size: 18)
                        Text(zoneDomain).lineLimit(1).truncationMode(.middle)
                    }
                }
                HStack {
                    TextField("Domain", text: $domain, prompt: Text("Domain of your bank, e.g. mybank.com"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { addDomain() }
                    Button("Add") { addDomain() }
                        .disabled(nonEmpty(domain) == nil)
                }
            } label: {
                zoneLabel("Websites", count: zones.domains.count, systemImage: "globe")
            }

            DisclosureGroup(isExpanded: $showsKeywords) {
                ForEach(zones.domainKeywords, id: \.self) { zoneKeyword in
                    RemovableRow {
                        engine.updateSettings { $0.privacyZones.domainKeywords.removeAll { $0 == zoneKeyword } }
                    } content: {
                        SymbolIcon(systemImage: "textformat.abc", size: 18)
                        Text("Domain contains “\(zoneKeyword)”").lineLimit(1)
                    }
                }
                HStack {
                    TextField("Word", text: $keyword, prompt: Text("Word in the domain, e.g. creditunion"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { addKeyword() }
                    Button("Add") { addKeyword() }
                        .disabled(nonEmpty(keyword) == nil)
                }
            } label: {
                zoneLabel("Words in domains", count: zones.domainKeywords.count, systemImage: "text.magnifyingglass")
            }
        } header: {
            Text("Privacy Zones")
        } footer: {
            Text("Titles, addresses, screen content and AI requests are never read here – only the app or domain and the time. Add your own bank's online banking domain if it is missing. A word like “sparkasse” protects every domain containing it (sparkasse-musterstadt.de, berliner-sparkasse.de).")
                .foregroundStyle(.secondary)
        }
    }

    private func zoneLabel(_ title: String, count: Int, systemImage: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(title)
            Spacer()
            Text("\(count)")
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "As Privacy Zone"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let bundleID = Bundle(url: url)?.bundleIdentifier
        let name = url.deletingPathExtension().lastPathComponent
        engine.updateSettings { settings in
            if let bundleID, !settings.privacyZones.bundleIDs.contains(bundleID) {
                settings.privacyZones.bundleIDs.append(bundleID)
            }
            if !name.isEmpty, !settings.privacyZones.appNames.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                settings.privacyZones.appNames.append(name)
            }
        }
    }

    private func addAppName() {
        guard let name = nonEmpty(appName) else { return }
        engine.updateSettings { settings in
            if !settings.privacyZones.appNames.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                settings.privacyZones.appNames.append(name)
            }
        }
        appName = ""
    }

    /// "bank.de", "https://www.bank.de/login" → "bank.de"; browser pages keep their scheme
    /// ("chrome://password-manager").
    private func addDomain() {
        var value = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let scheme = URLComponents(string: value)?.scheme
        if let scheme, scheme != "http", scheme != "https", value.contains("://") {
            guard let host = PrivacyZones.host(of: value) else { return }
            value = "\(scheme)://\(host)"
        } else {
            if let host = PrivacyZones.host(of: value.contains("://") ? value : "https://" + value) { value = host }
            guard !value.isEmpty, value.contains(".") else { return }
        }
        engine.updateSettings { settings in
            if !settings.privacyZones.domains.contains(value) { settings.privacyZones.domains.append(value) }
        }
        domain = ""
    }

    private func addKeyword() {
        let value = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard value.count >= 3, value.allSatisfy({ $0.isLetter || $0.isNumber }) else { return }
        engine.updateSettings { settings in
            if !settings.privacyZones.domainKeywords.contains(value) { settings.privacyZones.domainKeywords.append(value) }
        }
        keyword = ""
    }
}
