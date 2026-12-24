import Foundation
import TrackerCore
@testable import TrackerTimeModel

/// Fixed calendar and reference day for deterministic tests (Monday, 19 Oct 2026, Europe/Berlin).
enum Fixture {
    static let timeZone = TimeZone(identifier: "Europe/Berlin")!

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.firstWeekday = 2
        return calendar
    }()

    /// A local date/time.
    static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    /// "HH:mm" or "HH:mm:ss" on the reference day; hours < 3 belong to the next calendar day (tracking day 03:00–03:00).
    static func t(_ time: String) -> Date {
        let parts = time.split(separator: ":").map { Int($0)! }
        let hour = parts[0]
        let day = hour < 3 ? 20 : 19
        return date(2026, 10, day, hour, parts.count > 1 ? parts[1] : 0, parts.count > 2 ? parts[2] : 0)
    }

    static let day = DayBoundary.interval(containing: t("12:00"), boundaryHour: 3, calendar: calendar)

    // MARK: - Apps

    struct App {
        var bundleID: String
        var name: String
        var domain: String?
    }

    static let vsCode = App(bundleID: "com.microsoft.VSCode", name: "Code")
    static let terminal = App(bundleID: "com.apple.Terminal", name: "Terminal")
    static let notion = App(bundleID: "notion.id", name: "Notion")
    static let zoom = App(bundleID: "us.zoom.xos", name: "zoom.us")
    static let mail = App(bundleID: "com.apple.mail", name: "Mail")
    static let whatsApp = App(bundleID: "net.whatsapp.WhatsApp", name: "WhatsApp")
    static let spotify = App(bundleID: "com.spotify.client", name: "Spotify")
    static let finder = App(bundleID: "com.apple.finder", name: "Finder")
    static let youTube = App(bundleID: "com.apple.Safari", name: "Safari", domain: "youtube.com")
    static let gmail = App(bundleID: "com.google.Chrome", name: "Google Chrome", domain: "google.com")

    // MARK: - Classifications

    static func work(
        _ category: CategoryDefinition = BuiltInCategory.coding,
        project: String? = nil,
        organization: String? = "Agency",
        activity: ActivityType = .implementation
    ) -> Classification {
        Classification(
            categoryID: category.id, scope: .work, projectName: project, organization: organization,
            activityType: activity, confidence: 0.9, source: .builtInRule
        )
    }

    static let entertainment = Classification(
        categoryID: BuiltInCategory.entertainment.id, scope: .personal, confidence: 0.95, source: .contextRule
    )

    static let privateUse = Classification(
        categoryID: BuiltInCategory.communication.id, scope: .personal, confidence: 0.9, source: .contextRule
    )

    // MARK: - Factories

    static func segment(
        _ from: String, _ to: String, _ app: App, _ classification: Classification, id: Int64? = nil
    ) -> ActivitySegment {
        ActivitySegment(
            id: id, start: t(from), end: t(to), bundleID: app.bundleID, appName: app.name,
            domain: app.domain, classification: classification
        )
    }

    static func presence(_ kind: PresenceKind, _ from: String, _ to: String, label: String? = nil) -> PresenceInterval {
        PresenceInterval(kind: kind, start: t(from), end: t(to), label: label)
    }

    static func build(
        _ segments: [ActivitySegment],
        _ presence: [PresenceInterval] = [],
        now: Date? = nil,
        settings: TrackerSettings = TrackerSettings()
    ) -> DayTimeline {
        DayTimelineBuilder(settings: settings).build(day: day, segments: segments, presence: presence, now: now ?? day.end)
    }
}

extension DayTimeline {
    /// The block covering `date`.
    func block(at date: Date) -> TimelineBlock? {
        blocks.first { $0.start <= date && date < $0.end }
    }

    /// Compact description "HH:mm-HH:mm state" for readable failures.
    var outline: [String] {
        let formatter = DateFormatter()
        formatter.timeZone = Fixture.timeZone
        formatter.dateFormat = "HH:mm:ss"
        return blocks.map { "\(formatter.string(from: $0.start))-\(formatter.string(from: $0.end)) \($0.state.rawValue)" }
    }
}

extension TimeInterval {
    static func minutes(_ value: Double) -> TimeInterval { value * 60 }
    static func hours(_ value: Double) -> TimeInterval { value * 3600 }
}
