import AppKit
import SwiftUI
import TrackerCore
import TrackerTimeModel

/// "Erkennung": default work area, browser profiles, Google accounts, project folders, learned rules.
/// Areas and projects themselves are managed on "Areas & Projects".
struct DetectionSettingsTab: View {
    let engine: TrackerEngine

    var body: some View {
        Form {
            DefaultsSection(engine: engine)
            BrowserProfilesSection(engine: engine)
            AccountRulesSection(engine: engine)
            ProjectRootsSection(engine: engine)
            Section {
                Text("Manage areas, projects and their detection hints (keywords, folders, domains, calendar) under “Areas & Projects”.")
                    .foregroundStyle(.secondary)
            } header: {
                Text("Projects")
            }
            LearnedRulesSection(engine: engine)
        }
        .formStyle(.grouped)
    }
}

// MARK: - Defaults

/// Default work area (stored by name as `defaultWorkOrganization`, kept in sync on renames) and the catch-all
/// project for unclear research.
private struct DefaultsSection: View {
    let engine: TrackerEngine
    @State private var fallbackProject = ""
    @FocusState private var focused: Bool

    var body: some View {
        Section {
            Picker("Default work area", selection: Binding(
                get: { engine.settings.defaultWorkOrganization },
                set: { name in engine.updateSettings { $0.defaultWorkOrganization = name } }
            )) {
                ForEach(workAreaNames(including: engine.settings.defaultWorkOrganization), id: \.self) { name in
                    Text(name).tag(name)
                }
            }
            TextField("Catch-all project for unclear research", text: $fallbackProject)
                .focused($focused)
                .onSubmit { commit() }
        } header: {
            Text("Default")
        } footer: {
            Text("New projects from folders and work without a recognized project go to the default work area.")
                .foregroundStyle(.secondary)
        }
        .onAppear { fallbackProject = engine.settings.fallbackProjectName }
        // Applied like every macOS setting: also when the field loses focus, the tab changes or the window closes.
        .onChange(of: focused) { commit() }
        .onDisappear { commit() }
    }

    /// Active work areas; a stored name without a matching area stays selectable so nothing changes silently.
    private func workAreaNames(including current: String) -> [String] {
        var names = engine.activeAreas.filter { $0.kind == .work }.map(\.name)
        if !current.isEmpty, !names.contains(where: { $0.caseInsensitiveCompare(current) == .orderedSame }) {
            names.append(current)
        }
        return names
    }

    private func commit() {
        let project = fallbackProject.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !project.isEmpty, project != engine.settings.fallbackProjectName else { return }
        engine.updateSettings { $0.fallbackProjectName = project }
    }
}

// MARK: - Browser profiles

private struct BrowserProfilesSection: View {
    let engine: TrackerEngine
    @State private var adding = false

    var body: some View {
        Section {
            ForEach(Array(engine.settings.browserProfiles.enumerated()), id: \.element) { index, rule in
                RemovableRow {
                    engine.updateSettings { $0.browserProfiles.remove(at: index) }
                } content: {
                    Image(systemName: rule.scope == .work ? "briefcase" : "person")
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                    Text(rule.profileName)
                    Text(details(rule))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            HStack {
                Spacer()
                Button("Add Profile…") { adding = true }
                    .popover(isPresented: $adding, arrowEdge: .bottom) {
                        AddRuleForm(
                            title: "Add Browser Profile",
                            nameLabel: "Profile name",
                            namePrompt: "e.g. Agency",
                            showsProject: true,
                            workAreas: workAreaNames
                        ) { name, scope, organization, project in
                            let rule = BrowserProfileRule(
                                profileName: name,
                                scope: scope,
                                organization: scope == .work ? organization : nil,
                                defaultProject: scope == .work ? project : nil
                            )
                            engine.updateSettings { $0.browserProfiles.append(rule) }
                            adding = false
                        } cancel: {
                            adding = false
                        }
                    }
            }
        } header: {
            Text("Browser Profiles")
        } footer: {
            Text("The profile name from the Safari or Chrome toolbar (part of the name is enough).")
                .foregroundStyle(.secondary)
        }
    }

    private func details(_ rule: BrowserProfileRule) -> String {
        var parts = [TimeModelLabels.name(of: rule.scope)]
        if let organization = rule.organization { parts.append(organization) }
        if let project = rule.defaultProject { parts.append("→ \(project)") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Accounts

private struct AccountRulesSection: View {
    let engine: TrackerEngine
    @State private var adding = false

    var body: some View {
        Section {
            ForEach(Array(engine.settings.accountRules.enumerated()), id: \.element) { index, rule in
                RemovableRow {
                    engine.updateSettings { $0.accountRules.remove(at: index) }
                } content: {
                    Image(systemName: "at")
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                    Text(rule.emailPattern)
                    Text([TimeModelLabels.name(of: rule.scope), rule.organization].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Add Account…") { adding = true }
                    .popover(isPresented: $adding, arrowEdge: .bottom) {
                        AddRuleForm(
                            title: "Add Account",
                            nameLabel: "Email",
                            namePrompt: "name@company.com or @company.com",
                            showsProject: false,
                            workAreas: workAreaNames
                        ) { pattern, scope, organization, _ in
                            let rule = AccountRule(emailPattern: pattern, scope: scope, organization: scope == .work ? organization : nil)
                            engine.updateSettings { $0.accountRules.append(rule) }
                            adding = false
                        } cancel: {
                            adding = false
                        }
                    }
            }
        } header: {
            Text("Google Accounts")
        } footer: {
            Text("Accounts are only compared on this Mac; learned rules never store email addresses.")
                .foregroundStyle(.secondary)
        }
    }
}

/// Small form in a popover for a new browser profile or account rule.
private struct AddRuleForm: View {
    let title: String
    let nameLabel: String
    let namePrompt: String
    let showsProject: Bool
    /// Names of the active work areas (stored as the rule's organization).
    let workAreas: [String]
    let add: (_ name: String, _ scope: Scope, _ organization: String?, _ project: String?) -> Void
    let cancel: () -> Void

    @State private var name = ""
    @State private var scope: Scope = .work
    @State private var organization = ""
    @State private var project = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            Form {
                TextField(nameLabel, text: $name, prompt: Text(namePrompt))
                Picker("Type", selection: $scope) {
                    Text("Work").tag(Scope.work)
                    Text("Personal").tag(Scope.personal)
                }
                .pickerStyle(.segmented)
                if scope == .work {
                    Picker("Area", selection: $organization) {
                        Text("None").tag("")
                        ForEach(workAreas, id: \.self) { name in
                            Text(name).tag(name)
                        }
                    }
                    if showsProject {
                        TextField("Catch-all project", text: $project, prompt: Text("optional"))
                    }
                }
            }
            .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("Add") {
                    guard let value = nonEmpty(name) else { return }
                    add(value, scope, nonEmpty(organization), nonEmpty(project))
                }
                .keyboardShortcut(.defaultAction)
                .disabled(nonEmpty(name) == nil)
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}

// MARK: - Project roots

private struct ProjectRootsSection: View {
    let engine: TrackerEngine

    var body: some View {
        Section {
            ForEach(engine.settings.projectRoots, id: \.self) { root in
                RemovableRow {
                    engine.updateSettings { $0.projectRoots.removeAll { $0 == root } }
                } content: {
                    Image(systemName: "folder")
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                    Text(root)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            HStack {
                Spacer()
                Button("Add Folder…") { chooseFolder() }
            }
        } header: {
            Text("Project Folders")
        } footer: {
            Text("Every subfolder of a project folder is a project (e.g. ~/Documents/Agency/<Client>).")
                .foregroundStyle(.secondary)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = (url.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
        engine.updateSettings { settings in
            if !settings.projectRoots.contains(path) { settings.projectRoots.append(path) }
        }
    }
}

// MARK: - Learned rules

private struct LearnedRulesSection: View {
    let engine: TrackerEngine
    @State private var expanded = false

    var body: some View {
        Section {
            if engine.rules.isEmpty {
                Text("No rules yet. Assignments under “Train” become rules where possible.")
                    .foregroundStyle(.secondary)
            } else {
                DisclosureGroup("Show rules (\(engine.rules.count))", isExpanded: $expanded) {
                    ForEach(engine.rules) { rule in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(conditionText(rule)).lineLimit(1).truncationMode(.middle)
                                Text(resultText(rule))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Text("\(rule.hitCount)×")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .help("Times applied")
                            Button(role: .destructive) {
                                engine.deleteRule(rule)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help("Delete rule")
                            .accessibilityLabel("Delete rule")
                        }
                    }
                }
            }
        } header: {
            Text("Learned and Custom Rules")
        }
    }

    private func conditionText(_ rule: ClassificationRule) -> String {
        var condition = matcherText(rule.matcher)
        if let second = rule.andMatcher { condition += " + " + matcherText(second) }
        return condition
    }

    private func resultText(_ rule: ClassificationRule) -> String {
        var result: [String] = []
        if let area = rule.areaID.flatMap({ id in engine.areas.first { $0.id == id } }) {
            result.append(area.name)
        } else if let organization = rule.organization {
            result.append(organization)
        } else if let scope = rule.scope {
            result.append(TimeModelLabels.name(of: scope))
        }
        if let project = engine.projectDisplayName(rule.projectName, areaID: nil) { result.append(project) }
        if let activity = rule.activityType {
            result.append(activity.displayName)
        } else if let category = rule.categoryID, result.isEmpty {
            result.append(Format.categoryName(category))
        }
        let origin = rule.origin == .learned ? "learned" : "custom rule"
        return "→ \(result.joined(separator: ", ")) · \(origin)"
    }

    private func matcherText(_ matcher: RuleMatcher) -> String {
        switch matcher {
        case .bundleID(let value): "App \(value)"
        case .appName(let value): "App “\(value)”"
        case .domain(let value): "Domain \(value)"
        case .host(let value): "Host \(value)"
        case .projectHint(let value): "Folder “\(value)”"
        case .titleKeyword(let value): "Title contains “\(value)”"
        case .browserProfile(let value): "Profile \(value)"
        case .accountEmail(let value): "Account \(value)"
        }
    }
}

private extension BrowserProfilesSection {
    var workAreaNames: [String] { engine.activeAreas.filter { $0.kind == .work }.map(\.name) }
}

private extension AccountRulesSection {
    var workAreaNames: [String] { engine.activeAreas.filter { $0.kind == .work }.map(\.name) }
}
