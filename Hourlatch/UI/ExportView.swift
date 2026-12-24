import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The export sheet: the four CSV files for a date range, written to a file chosen with the save panel.
/// Only long-term data is exported (no titles, URLs, paths or topics).
///
/// The dates name tracking days (which start at the day boundary, 03:00): "Today" is the tracking day that
/// is running now – between 00:00 and 03:00 that is the previous calendar date, as in "Today" and "Projects".
struct ExportView: View {
    let engine: TrackerEngine
    @Environment(\.dismiss) private var dismiss
    @State private var firstDay: Date
    @State private var lastDay: Date
    @State private var busy: ExportKind?
    @State private var message: String?
    @State private var failed = false

    init(engine: TrackerEngine) {
        self.engine = engine
        let range = Self.range(days: 7, engine: engine)
        _firstDay = State(initialValue: range.first)
        _lastDay = State(initialValue: range.last)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    DatePicker("From", selection: $firstDay, in: ...Date(), displayedComponents: .date)
                    DatePicker("To", selection: $lastDay, in: ...Date(), displayedComponents: .date)
                    HStack {
                        Spacer()
                        Button("Today") { setRange(days: 1) }
                        Button("7 Days") { setRange(days: 7) }
                        Button("30 Days") { setRange(days: 30) }
                    }
                    .controlSize(.small)
                } header: {
                    Text("Period")
                }
                Section {
                    ForEach(ExportKind.allCases) { kind in
                        HStack(spacing: 12) {
                            SymbolIcon(systemImage: symbol(kind), size: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(kind.title)
                                Text(description(kind))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            if busy == kind { ProgressView().controlSize(.small) }
                            Button("Save…") { export(kind) }
                                .disabled(busy != nil)
                        }
                    }
                } header: {
                    Text("CSV Files")
                } footer: {
                    Text("For Excel and Numbers. With area, project, activity and a short topic – without window titles, addresses or paths.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            HStack {
                if let message {
                    Label(message, systemImage: failed ? "xmark.octagon.fill" : "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(failed ? .red : .secondary)
                        .lineLimit(2)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .frame(width: 540)
        .navigationTitle("Export")
    }

    private func setRange(days: Int) {
        let range = Self.range(days: days, engine: engine)
        lastDay = range.last
        firstDay = range.first
    }

    /// Starts of the first and the current tracking day of the last `days` tracking days (including today).
    private static func range(days: Int, engine: TrackerEngine) -> (first: Date, last: Date) {
        let now = Date()
        let last = engine.dayInterval(offset: 0, now: now).start
        let first = engine.dayInterval(offset: -(max(1, days) - 1), now: now).start
        return (min(first, last), last)
    }

    private func symbol(_ kind: ExportKind) -> String {
        switch kind {
        case .segments: "list.bullet.rectangle"
        case .timeline: "calendar.day.timeline.left"
        case .daySummaries: "calendar"
        case .projectTotals: "folder"
        }
    }

    private func description(_ kind: ExportKind) -> String {
        switch kind {
        case .segments: "Every recorded segment: area, project, activity, topic, app, website, times"
        case .timeline: "Evaluated blocks per day: state, area, project, times"
        case .daySummaries: "One line per day: work time, start, end, breaks, distractions"
        case .projectTotals: "Totals per area and project for the period, by activity, with the most frequent topics"
        }
    }

    private func export(_ kind: ExportKind) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = TrackerEngine.exportFileName(kind, from: firstDay, to: lastDay)
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = kind
        message = nil
        Task {
            defer { busy = nil }
            do {
                let csv = try await engine.exportCSV(kind, from: firstDay, to: lastDay)
                try Data(csv.utf8).write(to: url, options: .atomic)
                failed = false
                message = "\(kind.title) saved: \(url.lastPathComponent)"
            } catch {
                failed = true
                message = "Export failed: " + engineErrorText(error)
            }
        }
    }
}
