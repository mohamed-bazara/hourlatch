import AppKit
import SwiftUI
import TrackerCore

// MARK: - Area sheet

/// Add or edit an area: name, color, symbol, work/personal and how its time counts.
struct AreaEditorSheet: View {
    let engine: TrackerEngine
    /// `nil` = new area.
    let area: Area?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var colorHex = Area.palette[0]
    @State private var symbol = "briefcase"
    @State private var kind: Scope = .work
    @State private var productivity: Productivity = .productive
    @State private var error: String?
    @State private var confirmsDelete = false

    static let colors = [
        "#12806C", "#3B82F6", "#6366F1", "#8B5CF6", "#EC4899", "#EF4444",
        "#F97316", "#F59E0B", "#84CC16", "#14B8A6", "#64748B", "#A16207",
    ]
    static let symbols = [
        "briefcase", "building.2", "chart.line.uptrend.xyaxis", "hammer", "laptopcomputer", "graduationcap",
        "book", "paintpalette", "music.note", "camera", "gamecontroller", "figure.run",
        "heart", "house", "leaf", "play.tv", "cart", "star",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("e.g. Music"))
                    Picker("Type", selection: $kind) {
                        Text("Work").tag(Scope.work)
                        Text("Personal").tag(Scope.personal)
                    }
                    .pickerStyle(.segmented)
                    Picker("Counts as", selection: $productivity) {
                        ForEach(Productivity.allCases, id: \.self) { value in
                            Text(AreaFormat.productivityName(value).capitalized).tag(value)
                        }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text(footer)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Color") {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 10), count: 12), alignment: .leading, spacing: 10) {
                        ForEach(Self.colors, id: \.self) { hex in
                            let color = Palette.color(hex: hex) ?? .gray
                            Button {
                                colorHex = hex
                            } label: {
                                Circle()
                                    .fill(color)
                                    .frame(width: 22, height: 22)
                                    .overlay {
                                        if hex == colorHex {
                                            Image(systemName: "checkmark")
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(.white)
                                        }
                                    }
                                    .padding(2)
                                    .overlay(Circle().strokeBorder(hex == colorHex ? color : .clear, lineWidth: 1.5))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Color \(hex)")
                        }
                    }
                    .padding(.vertical, 2)
                }

                Section("Symbol") {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 6), count: 9), alignment: .leading, spacing: 6) {
                        ForEach(Self.symbols, id: \.self) { name in
                            let selected = name == symbol
                            let color = Palette.color(hex: colorHex) ?? .gray
                            Button {
                                symbol = name
                            } label: {
                                Image(systemName: name)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(selected ? color : .secondary)
                                    .frame(width: 32, height: 32)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(selected ? color.opacity(0.15) : Color.primary.opacity(0.04))
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(name)
                        }
                    }
                    .padding(.vertical, 2)
                }

                if let area, area.id != nil {
                    Section {
                        HStack {
                            Button("Archive") {
                                engine.setArchived(true, for: area)
                                dismiss()
                            }
                            Spacer()
                            Button("Delete…", role: .destructive) { confirmsDelete = true }
                                .disabled(engine.hasRecordedTime(area))
                                .help(engine.hasRecordedTime(area)
                                    ? "Time has already been recorded for this area – archive it instead."
                                    : "Delete area")
                        }
                    } footer: {
                        Text("Archived areas keep their time and can be restored. New time for their projects goes to “Unassigned”.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)

            SheetFooter(error: error, confirmTitle: area == nil ? "Create" : "Save", canConfirm: !trimmedName.isEmpty) {
                dismiss()
            } confirm: {
                save()
            }
        }
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: fill)
        .onChange(of: kind) { _, newKind in
            // A sensible default; the user can still pick anything.
            if area == nil { productivity = newKind == .work ? .productive : .neutral }
        }
        .confirmationDialog("Delete “\(area?.name ?? "")”?", isPresented: $confirmsDelete) {
            Button("Delete", role: .destructive) { delete() }
        } message: {
            Text("Projects in this area become “\(Area.unassignedName)”.")
        }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var footer: String {
        switch (kind, productivity) {
        case (.work, .distracting): "Time here counts as work, but as distracting."
        case (.work, _): "Time here counts as work time."
        case (_, .distracting): "Time here counts as distraction."
        default: "Time here counts as personal time."
        }
    }

    private func fill() {
        guard let area else { return }
        name = area.name
        colorHex = area.colorHex
        symbol = area.symbol
        kind = area.kind == .work ? .work : .personal
        productivity = area.productivity
    }

    private func save() {
        do {
            if var changed = area {
                changed.name = trimmedName
                changed.colorHex = colorHex
                changed.symbol = symbol
                changed.kind = kind
                changed.productivity = productivity
                try engine.updateArea(changed)
            } else {
                try engine.createArea(name: trimmedName, colorHex: colorHex, symbol: symbol, kind: kind, productivity: productivity)
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func delete() {
        guard let area else { return }
        do {
            try engine.deleteArea(area)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Project sheet

/// Add or edit a project: name and area are enough; detection hints are optional and collapsed.
struct ProjectEditorSheet: View {
    let engine: TrackerEngine
    /// `nil` = new project.
    let project: Project?
    let areaID: Int64?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var selectedArea: Int64?
    @State private var showsDetection = false
    @State private var keywords = ""
    @State private var folders: [String] = []
    @State private var domains = ""
    @State private var calendarKeywords = ""
    @State private var notes = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    if let project, project.isCatchAll {
                        LabeledContent("Name", value: project.displayName)
                        LabeledContent("Area", value: engine.area(id: project.areaID)?.name ?? Area.unassignedName)
                    } else {
                        TextField("Name", text: $name, prompt: Text("e.g. Client Portal"))
                        Picker("Area", selection: $selectedArea) {
                            ForEach(engine.activeAreas) { area in
                                Label(area.name, systemImage: area.symbol).tag(area.id)
                            }
                            // The project's current area, if it was archived meanwhile.
                            if let current = engine.area(id: project?.areaID), current.isArchived {
                                Label("\(current.name) (archived)", systemImage: current.symbol).tag(current.id)
                            }
                            Divider()
                            Text(Area.unassignedName).tag(Int64?.none)
                        }
                    }
                } footer: {
                    if project?.isCatchAll == true {
                        Text("Collects all time in the area that has no project of its own. It is a fixed part of the area.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if project != nil, selectedArea != project?.areaID {
                        Text("Time already recorded for the project moves to the new area with it.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    DisclosureGroup("Detection", isExpanded: $showsDetection) {
                        VStack(alignment: .leading, spacing: 12) {
                            HintField(title: "Keywords", text: $keywords, prompt: "portal, client portal",
                                      help: "In the window title or file path")
                            FolderList(folders: $folders)
                            HintField(title: "Domains", text: $domains, prompt: "client.com, github.com/client",
                                      help: "Websites that belong to the project")
                            HintField(title: "Calendar Keywords", text: $calendarKeywords, prompt: "Portal weekly",
                                      help: "Events with this title count as meetings of the project")
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Short description for the AI")
                                    .font(.callout)
                                TextField("Description", text: $notes, prompt: Text("What is it about? (stays on this Mac)"), axis: .vertical)
                                    .lineLimit(2 ... 4)
                                    .textFieldStyle(.roundedBorder)
                                    .labelsHidden()
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .padding(.top, 8)
                    }
                } footer: {
                    if !showsDetection {
                        Text("Optional: how the app recognizes the project. Separate multiple entries with commas.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)

            SheetFooter(
                error: error,
                confirmTitle: project == nil ? "Create" : "Save",
                canConfirm: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ) {
                dismiss()
            } confirm: {
                save()
            }
        }
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: fill)
    }

    private func fill() {
        selectedArea = areaID ?? (project == nil ? engine.activeAreas.first?.id : nil)
        guard let project else { return }
        name = project.name
        selectedArea = project.areaID
        keywords = project.keywords.joined(separator: ", ")
        folders = project.folders
        domains = project.domains.joined(separator: ", ")
        calendarKeywords = project.calendarKeywords.joined(separator: ", ")
        notes = project.notes ?? ""
        showsDetection = project.hasDetectionHints
    }

    private func save() {
        var changed = project ?? Project(name: "", createdAt: Date())
        changed.name = name
        changed.areaID = selectedArea
        changed.keywords = Self.list(keywords)
        changed.folders = folders
        changed.domains = Self.list(domains)
        changed.calendarKeywords = Self.list(calendarKeywords)
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        changed.notes = trimmedNotes.isEmpty ? nil : trimmedNotes
        do {
            if project == nil {
                try engine.createProject(changed)
            } else {
                try engine.saveProject(changed)
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// "a, b ,c" → ["a", "b", "c"]
    static func list(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}

private struct HintField: View {
    let title: String
    @Binding var text: String
    let prompt: String
    let help: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.callout)
                Spacer()
                Text(help)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            TextField(title, text: $text, prompt: Text(prompt))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity)
        }
    }
}

/// Project folders: chosen with the system folder panel (paths stay on this Mac).
private struct FolderList: View {
    @Binding var folders: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("Folders").font(.callout)
                Spacer()
                Button("Add Folder…", action: pick)
                    .buttonStyle(.borderless)
                    .font(.callout)
            }
            if folders.isEmpty {
                Text("Files in these folders belong to the project.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(folders, id: \.self) { folder in
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                        .foregroundStyle(.secondary)
                    Text((folder as NSString).abbreviatingWithTildeInPath)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button {
                        folders.removeAll { $0 == folder }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Remove folder")
                }
            }
        }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose folders whose files belong to this project"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !folders.contains(url.path) {
            folders.append(url.path)
        }
    }
}

/// Error line and Cancel / confirm buttons at the bottom of a sheet.
struct SheetFooter: View {
    let error: String?
    let confirmTitle: String
    let canConfirm: Bool
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(Palette.warning)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Cancel", action: cancel)
                .keyboardShortcut(.cancelAction)
            Button(confirmTitle, action: confirm)
                .keyboardShortcut(.defaultAction)
                .disabled(!canConfirm)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
        .padding(.top, 4)
    }
}
