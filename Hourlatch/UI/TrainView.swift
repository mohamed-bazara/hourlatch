import SwiftUI
import TrackerClassification
import TrackerCore
import TrackerTimeModel

/// "Train": uncertain time grouped by context, biggest first. One click on an area (optionally a project)
/// assigns all segments of the group retroactively and becomes a rule (docs/11, "Anlernen").
struct TrainView: View {
    let engine: TrackerEngine
    /// Reload the list when the view appears (off only for development snapshots of the empty state).
    var refreshesOnAppear = true

    var body: some View {
        let summary = engine.training
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ProgressHeader(summary: summary, period: engine.trainingPeriod)
                if summary.groups.isEmpty {
                    ContentUnavailableView(
                        "Everything assigned",
                        systemImage: "checkmark.circle",
                        description: Text("There is no uncertain time in this period.")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                } else {
                    Text("Clicking an area assigns all segments to its “Other” project; the arrow picks a different project. Where possible, this becomes a rule.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                    ForEach(summary.groups) { group in
                        TrainCard(engine: engine, group: group)
                    }
                }
            }
            .padding(24)
        }
        .navigationTitle("Train")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Period", selection: Binding(get: { engine.trainingPeriod }, set: { engine.trainingPeriod = $0 })) {
                    ForEach(TrainingPeriod.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    engine.refreshReview()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Reload list")
            }
        }
        .onAppear { if refreshesOnAppear { engine.refreshReview() } }
    }

    private var subtitle: String {
        let count = engine.training.groups.count
        return count == 0 ? "" : Format.count(count, "context", "contexts")
    }
}

/// "87% of this week reliably assigned" with a thin bar and the hours left to train.
private struct ProgressHeader: View {
    let summary: TrainingSummary
    let period: TrainingPeriod

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(percent)% \(period.genitive) reliably assigned")
                    .font(.headline)
                    .monospacedDigit()
                Spacer(minLength: 12)
                Text(remaining)
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            ProportionBar(fraction: summary.certainFraction, height: 6)
        }
        .padding(16)
        .background(CardBackground())
        .accessibilityElement(children: .combine)
    }

    private var percent: Int {
        // Never show 100% while something is left.
        let value = Int((summary.certainFraction * 100).rounded(.down))
        return summary.uncertainTime > 0 ? min(value, 99) : value
    }

    private var remaining: String {
        summary.uncertainTime > 0 ? "\(Format.duration(summary.uncertainTime)) left to train" : "nothing left"
    }
}

private struct TrainCard: View {
    let engine: TrackerEngine
    let group: TrainingGroup
    @State private var activity: ActivityType?

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            AppIconView(bundleID: group.bundleID, size: 36)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(group.title)
                            .font(.headline)
                            .lineLimit(2)
                            .truncationMode(.tail)
                        Text(subtitle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(guessText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if !RuleLearner.learnsRule(fromAreaAssignmentOf: group.representative) {
                            Label(notLearnedText, systemImage: "info.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .help("Applies to past time only. The local AI, if enabled, keeps estimating new segments.")
                        }
                    }
                    Spacer(minLength: 12)
                    VStack(alignment: .trailing, spacing: 6) {
                        Text(Format.duration(group.total))
                            .font(.callout)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            Picker("Activity", selection: $activity) {
                                Text("Activity").tag(ActivityType?.none)
                                Divider()
                                ForEach(AssignableActivities.all, id: \.self) { activity in
                                    Text(activity.displayName).tag(Optional(activity))
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                            .help("Activity for the assignment (optional, otherwise automatic)")
                            Menu {
                                Button("Distraction") { assign(.verdict(.distraction)) }
                                Button("Break") { assign(.verdict(.pause)) }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                                    .imageScale(.large)
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help("Classify as distraction or break")
                        }
                    }
                }
                if engine.activeAreas.isEmpty {
                    Text("Create an area under “Areas & Projects” to assign time.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                FlowLayout(spacing: 6) {
                    ForEach(engine.activeAreas) { area in
                        AreaAssignButton(engine: engine, area: area) { project in
                            assign(.area(area, project: project, activity: activity))
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(CardBackground())
    }

    private var subtitle: String {
        var parts: [String] = []
        if group.appName != group.title { parts.append(group.appName) }
        if let domain = group.domain, domain != group.title { parts.append(domain) }
        parts.append(Format.count(group.segmentIDs.count, "segment", "segments"))
        return parts.joined(separator: " · ")
    }

    private var notLearnedText: String {
        group.domain == nil ? "Not learned" : "Not learned – generic page"
    }

    private var guessText: String {
        let guess = group.guess
        var parts = ["So far: \(engine.area(id: guess.areaID)?.name ?? Area.unassignedName)"]
        if let project = engine.projectDisplayName(guess.projectName, areaID: guess.areaID) { parts.append(project) }
        if guess.activityType != .other { parts.append(guess.activityType.displayName) }
        return parts.joined(separator: " · ")
    }

    private func assign(_ target: TrainingTarget) {
        withAnimation(.snappy) {
            engine.assign(segmentIDs: group.segmentIDs, to: target)
        }
    }
}

/// An area as a split button: click = its project "Other", the arrow lists all its projects.
private struct AreaAssignButton: View {
    let engine: TrackerEngine
    let area: Area
    /// The chosen project (nil = the area's "Other").
    let action: (Project?) -> Void

    var body: some View {
        let projects = engine.activeProjects.filter { $0.areaID == area.id }
        Group {
            if projects.allSatisfy(\.isCatchAll) {
                Button { action(nil) } label: { label }
                    .buttonStyle(.bordered)
            } else {
                Menu {
                    ForEach(projects) { project in
                        Button(project.displayName) { action(project) }
                    }
                } label: {
                    label
                } primaryAction: {
                    action(nil)
                }
                .menuStyle(.button)
                .buttonStyle(.bordered)
                .fixedSize()
            }
        }
        .help("Assign “\(area.name)” → “Other” and learn from it where possible")
    }

    private var label: some View {
        HStack(spacing: 5) {
            Image(systemName: area.symbol)
                .foregroundStyle(Palette.color(for: area))
            Text(area.name)
        }
    }
}

/// Activities offered in pickers (meeting preparation/follow-up are derived from the calendar, not chosen).
enum AssignableActivities {
    static let all: [ActivityType] = [
        .implementation, .meeting, .communication, .research, .planning, .admin, .learning, .consumption, .other,
    ]
}

/// "Belongs to…": active areas, each with its active projects (shared by Today's context menu). Only projects can
/// be chosen; an area with nothing but "Other" is a plain button for it.
struct AssignMenuContent: View {
    let engine: TrackerEngine
    let action: (TrainingTarget) -> Void

    var body: some View {
        ForEach(engine.activeAreas) { area in
            let projects = engine.activeProjects.filter { $0.areaID == area.id }
            if projects.allSatisfy(\.isCatchAll) {
                Button(area.name) { action(.area(area, project: nil, activity: nil)) }
            } else {
                Menu(area.name) {
                    ForEach(projects) { project in
                        Button(project.displayName) { action(.area(area, project: project, activity: nil)) }
                    }
                }
            }
        }
        Divider()
        Button("Distraction") { action(.verdict(.distraction)) }
        Button("Break") { action(.verdict(.pause)) }
    }
}
