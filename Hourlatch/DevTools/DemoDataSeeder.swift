import Foundation
import TrackerClassification
import TrackerCore
import TrackerStorage
import TrackerTimeModel

/// Development only (docs/10, section 6): fills a *separate, empty* database with three weeks of synthetic
/// tracking data that follows a typical made-up workday – early starts, client projects, meetings with preparation and
/// follow-up, short and long distractions, locked breaks, Claude Code running while nobody types, evening
/// free time – so every screen can be looked at with realistic content.
///
/// - Deterministic: each calendar day is generated from its own seeded generator, so the same date always
///   gets the same data. Only today depends on the time of the run (it is cut at "now").
/// - Purely fictional: client names, titles, paths and addresses are made up; no personal names or e-mails.
/// - Written through the public `TrackerDatabase` API like the engine does: segments with classifications,
///   24 h details only for the last 24 h (older details would have been purged), presence intervals.
/// - Refuses the real database (`TrackerDatabase.defaultURL()`) and never touches a database with segments.
///
/// Started by ``DevTools`` only (`PTT_DEMO_DATA=1` together with a separate `PTT_DATABASE_PATH`).
enum DemoDataSeeder {
    /// Tracking days generated, including today.
    static let dayCount = 21

    struct Result {
        var activeDays: Int
        var segments: Int
        var presenceIntervals: Int
        var rules: Int
    }

    enum SeedError: Error, CustomStringConvertible {
        case realDatabase

        var description: String { "Demo data only in a separate database (PTT_DATABASE_PATH)" }
    }

    /// Seeds `database` if it has no segments yet; returns `nil` when it already had data.
    static func seedIfEmpty(_ database: TrackerDatabase, settings: TrackerSettings, now: Date = Date()) throws -> Result? {
        guard !isRealDatabase(database) else { throw SeedError.realDatabase }
        guard try database.latestSegment() == nil else { return nil }

        let days = DemoPlan(settings: settings, now: now).build(dayCount: dayCount)
        let hobbys = try database.area(named: "Personal Hobbies")?.id
        let consumption = try database.area(named: Area.consumptionAreaName)?.id
        try database.insertProject(Project(
            name: DemoProjects.guitar, areaID: hobbys, keywords: ["guitar", "music theory"],
            notes: "Learning guitar: music theory, songs, technique", createdAt: now.addingTimeInterval(-30 * 86_400)
        ))
        var result = Result(activeDays: 0, segments: 0, presenceIntervals: 0, rules: 0)
        for day in days {
            if !day.segments.isEmpty { result.activeDays += 1 }
            for var segment in day.segments {
                // Areas as the rule engine sets them (docs/11): entertainment goes to "Personal Media",
                // work follows its organization / project (resolved by storage).
                if segment.classification.categoryID == BuiltInCategory.entertainment.id, segment.classification.projectName == nil {
                    segment.classification.areaID = consumption
                    segment.classification.activityType = .consumption
                }
                try database.insertSegment(segment)
            }
            for interval in day.presence {
                try database.insertPresence(interval)
            }
            result.segments += day.segments.count
            result.presenceIntervals += day.presence.count
        }
        result.rules = try seedLearnedRules(database, now: now)
        try seedProjectHints(database)
        return result
    }

    /// True when `database` is the real tracker database (also through a symlink).
    static func isRealDatabase(_ database: TrackerDatabase) -> Bool {
        guard let url = database.fileURL else { return false }
        func canonical(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
        return canonical(url) == canonical(TrackerDatabase.defaultURL())
    }

    /// Detection hints, notes and a color for some projects, so "Areas & Projects" shows what they look like.
    private static func seedProjectHints(_ database: TrackerDatabase) throws {
        let hints: [String: (keywords: [String], folders: [String], domains: [String], calendar: [String], notes: String?)] = [
            "client-alpha": (["bookings", "client alpha"], ["\(DemoContent.home)/Developer/client-alpha"], ["github.com/client-alpha"],
                            ["Client Alpha"], "Booking portal with a calendar for a client"),
            "client-beta": (["checkout", "shop"], ["\(DemoContent.home)/Developer/client-beta"], ["github.com/client-beta"],
                           ["Shop-Checkout"], "Online shop: checkout, product filters, emails"),
            "studio-north": (["studio north"], ["\(DemoContent.home)/Developer/studio-north"], [], ["Studio North"], nil),
        ]
        for (name, hint) in hints {
            guard var project = try database.project(named: name) else { continue }
            project.keywords = hint.keywords
            project.folders = hint.folders
            project.domains = hint.domains
            project.calendarKeywords = hint.calendar
            project.notes = hint.notes
            try database.updateProject(project)
        }
    }

    /// A few rules "learned" from earlier reviews, so the settings show what learning looks like.
    private static func seedLearnedRules(_ database: TrackerDatabase, now: Date) throws -> Int {
        let rules: [(ClassificationRule, hits: Int)] = [
            (ClassificationRule(
                matcher: .domain("foerderdatenbank.de"), categoryID: BuiltInCategory.research.id, scope: .work,
                projectName: "client-beta", organization: "Agency", activityType: .research, needsReview: false,
                priority: RuleLearner.defaultPriority, origin: .learned, createdAt: now.addingTimeInterval(-12 * 86_400)
            ), 9),
            (ClassificationRule(
                matcher: .domain("reddit.com"), categoryID: BuiltInCategory.entertainment.id, scope: .personal,
                needsReview: false, priority: RuleLearner.defaultPriority, origin: .learned,
                createdAt: now.addingTimeInterval(-8 * 86_400)
            ), 4),
            (ClassificationRule(
                matcher: .projectHint("studio-north"), scope: .work, projectName: "studio-north", organization: "Products",
                needsReview: false, priority: RuleLearner.defaultPriority, origin: .learned,
                createdAt: now.addingTimeInterval(-15 * 86_400)
            ), 17),
        ]
        for (rule, hits) in rules {
            let id = try database.upsertLearnedRule(rule)
            for _ in 0..<hits {
                try database.incrementRuleHits(ids: [id])
            }
        }
        return rules.count
    }
}

// MARK: - Plan of the three weeks

/// Generates the days (oldest first) and the sleep between them.
private struct DemoPlan {
    let settings: TrackerSettings
    let now: Date
    let calendar = Calendar.current

    func build(dayCount: Int) -> [DemoDay] {
        let today = DayBoundary.interval(containing: now, boundaryHour: settings.dayBoundaryHour, calendar: calendar)
        var days: [DemoDay] = []
        for offset in stride(from: -(dayCount - 1), through: 0, by: 1) {
            let reference = calendar.date(byAdding: .day, value: offset, to: today.start) ?? today.start
            let day = DayBoundary.interval(containing: reference, boundaryHour: settings.dayBoundaryHour, calendar: calendar)
            days.append(buildDay(day, offset: offset))
        }
        // The Mac sleeps from the last activity of one day to the first of the next active day.
        var previousEnd: Date?
        for index in days.indices {
            guard let first = days[index].segments.first?.start else { continue }
            if let previousEnd, first > previousEnd {
                days[index].presence.insert(PresenceInterval(kind: .asleep, start: previousEnd, end: first), at: 0)
            }
            previousEnd = days[index].lastActivity
        }
        return days
    }

    private func buildDay(_ day: DateInterval, offset: Int) -> DemoDay {
        let isToday = offset == 0
        let projects = DemoProjects(settings: settings)
        var builder = DayBuilder(
            rng: SplitMix64(seed: Self.seed(for: day.start, calendar: calendar)),
            cursor: day.start,
            projects: projects,
            reviewsGetResolved: offset <= -2,
            weekOfYear: calendar.component(.weekOfYear, from: day.start)
        )
        /// `hour`:00 on the day's date plus `minute` minutes (may exceed 59).
        func at(_ hour: Int, _ minute: Int) -> Date {
            let base = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day.start) ?? day.start
            return base.addingTimeInterval(TimeInterval(minute * 60))
        }

        switch calendar.component(.weekday, from: day.start) {
        case 7: builder.saturday(at: at)
        case 1: builder.sunday(at: at)
        case let weekday:
            builder.weekday(weekday, isToday: isToday, now: now, at: at)
        }

        var result = DemoDay(segments: builder.segments, presence: builder.presence, lastActivity: builder.cursor)
        if isToday {
            // The open segment runs a moment past "now", like the engine's last sample, so the timeline built
            // a few seconds later does not end with an "offline" sliver.
            result.clip(to: now.addingTimeInterval(120))
        }
        result.dropDetails(before: now.addingTimeInterval(-settings.detailRetention + 60))
        return result
    }

    private static func seed(for date: Date, calendar: Calendar) -> UInt64 {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let key = (parts.year ?? 0) * 10_000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
        return 0x5EED_7AC0_0000_0000 ^ UInt64(key)
    }
}

/// One generated tracking day.
private struct DemoDay {
    var segments: [ActivitySegment]
    var presence: [PresenceInterval]
    /// End of the last recorded activity (start of the night's sleep).
    var lastActivity: Date

    /// Cuts everything at `now` (today: the open segment ends at the last sample).
    mutating func clip(to now: Date) {
        segments = segments.compactMap { segment in
            guard segment.start < now else { return nil }
            var clipped = segment
            clipped.end = min(segment.end, now)
            return clipped
        }
        presence = presence.compactMap { interval in
            guard interval.start < now else { return nil }
            var clipped = interval
            clipped.end = min(interval.end, now)
            return clipped
        }
        lastActivity = min(lastActivity, now)
    }

    /// Details (titles, URLs, paths) exist only for the last 24 h – older ones were purged. The short sanitized
    /// topic is permanent (docs/11) and stays.
    mutating func dropDetails(before cutoff: Date) {
        for index in segments.indices where segments[index].start < cutoff {
            segments[index].detail = nil
        }
    }
}

// MARK: - Fictional apps, projects and contents

private struct DemoApp {
    let bundleID: String
    let name: String

    static let code = DemoApp(bundleID: "com.microsoft.VSCode", name: "Code")
    static let terminal = DemoApp(bundleID: "com.apple.Terminal", name: "Terminal")
    static let claude = DemoApp(bundleID: "com.anthropic.claudefordesktop", name: "Claude")
    static let safari = DemoApp(bundleID: "com.apple.Safari", name: "Safari")
    static let chrome = DemoApp(bundleID: "com.google.Chrome", name: "Google Chrome")
    static let zoom = DemoApp(bundleID: "us.zoom.xos", name: "zoom.us")
    static let notion = DemoApp(bundleID: "notion.id", name: "Notion")
    static let mail = DemoApp(bundleID: "com.apple.mail", name: "Mail")
    static let whatsApp = DemoApp(bundleID: "net.whatsapp.WhatsApp", name: "WhatsApp")
    static let spotify = DemoApp(bundleID: "com.spotify.client", name: "Spotify")
}

private struct DemoProject {
    let name: String
    let organization: String?
    var files: [String] = []
    var repository: String?
    var localhostURL: String?
    var localhostTitle: String?
    var chatTitles: [String] = []
    /// Short topics as the local AI would name them (permanent, no names).
    var topics: [String] = []
}

private struct DemoProjects {
    let alpha = DemoProject(
        name: "client-alpha", organization: "Agency",
        files: ["BookingForm.tsx", "CalendarView.tsx", "api/bookings.ts", "lib/timezones.ts"],
        repository: "client-alpha/web",
        localhostURL: "http://localhost:5173/buchungen", localhostTitle: "Bookings – Client Alpha (Dev)",
        chatTitles: ["Simplify booking logic", "Time zones in the calendar", "Tests for the booking API"],
        topics: ["Booking form", "Calendar view", "Time zones in the calendar", "Booking API tests"]
    )
    let beta = DemoProject(
        name: "client-beta", organization: "Agency",
        files: ["checkout.ts", "ProductGrid.tsx", "schema.prisma", "emails/order-confirmation.tsx"],
        repository: "client-beta/shop",
        localhostURL: "http://localhost:3000/checkout", localhostTitle: "Checkout – Client Beta (Dev)",
        chatTitles: ["Checkout errors with vouchers", "Plan the Prisma migration", "Speed up product filters"],
        topics: ["Checkout with vouchers", "Database migration", "Product filters", "Order confirmation"]
    )
    let nord = DemoProject(
        name: "studio-north", organization: "Products",
        files: ["index.astro", "components/Hero.astro", "tailwind.config.mjs", "content/projekte.md"],
        repository: "studio-nord/website",
        localhostURL: "http://localhost:4321/", localhostTitle: "Studio North – Home page (Dev)",
        chatTitles: ["Make the hero section responsive", "Astro image optimization", "Copy for the project page"],
        topics: ["Responsive home page", "Image optimization", "Project page copy"]
    )
    let tracker = DemoProject(
        name: "hourlatch", organization: "Products",
        files: ["DayTimelineBuilder.swift", "TodayView.swift", "RuleEngine.swift", "TrackerEngine.swift"],
        repository: "demo-dev/eigenzeit",
        chatTitles: ["Time model: breaks between work sessions", "SwiftUI charts for the history"],
        topics: ["Time model breaks", "History charts", "Managing areas"]
    )
    let agencyGeneral = DemoProject(name: "Agency – General", organization: "Agency")
    let productGeneral = DemoProject(name: "Products – General", organization: "Products")
    /// The engine's catch-all for unclear work research ("Other", Agency).
    let agencyCatchAll: DemoProject
    /// The private hobby project (area "Personal Hobbies").
    static let guitar = "Guitar"

    init(settings: TrackerSettings) {
        agencyCatchAll = DemoProject(name: settings.catchAllProjectName(for: "Agency"), organization: "Agency")
    }

    var clients: [DemoProject] { [alpha, beta, nord] }
}

/// An unclear page that lands in "Review".
private struct ReviewTopic {
    var domain: String
    var title: String
    var topic: String
    var url: String
    var usesChrome = false

    static let solar = ReviewTopic(
        domain: "energie-experten.org", title: "Comparing solar storage – cost and capacity",
        topic: "Research: solar storage", url: "https://www.energie-experten.org/photovoltaik/stromspeicher-vergleich"
    )
    static let funding = ReviewTopic(
        domain: "foerderdatenbank.de", title: "Funding programs for small businesses",
        topic: "Research: funding programs", url: "https://www.foerderdatenbank.de/suche", usesChrome: true
    )
    static let invoicing = ReviewTopic(
        domain: "heise.de", title: "E-invoicing: what becomes mandatory in 2027",
        topic: "Research: e-invoicing", url: "https://www.heise.de/ratgeber/e-rechnung-2027"
    )
    static let accessibility = ReviewTopic(
        domain: "wikipedia.org", title: "Web accessibility – Wikipedia",
        topic: "Research: accessibility", url: "https://en.wikipedia.org/wiki/Web_accessibility"
    )
    static let dashboards = ReviewTopic(
        domain: "medium.com", title: "Designing calm dashboards",
        topic: "Article: calm dashboards", url: "https://medium.com/@design-notes/designing-calm-dashboards",
        usesChrome: true
    )
    static let hosting = ReviewTopic(
        domain: "t3n.de", title: "Comparing hosting providers",
        topic: "Comparison: hosting providers", url: "https://t3n.de/news/hosting-vergleich"
    )

    static let pool: [ReviewTopic] = [solar, funding, invoicing, accessibility, dashboards, hosting]
}

private enum DemoContent {
    static let home = "/Users/demo"

    static let videos = [
        "Lo-Fi Beats for Concentration", "The History of the Silk Road", "10-Minute Mobility Routine",
        "Formula 1: Highlights from Mexico", "How Does a Heat Exchanger Work?", "Lentil Dal in 20 Minutes",
        "Documentary: A Year on the Space Station", "The Best Goals of the Week", "Minimalist Desk Setup",
    ]
    static let mailSubjects = [
        "Inbox – Agency", "Website relaunch proposal (draft)", "Invoice October", "Re: Staging credentials",
    ]
    static let notionPages = ["Roadmap Q4", "Ideas backlog", "Client list", "Processes: onboarding"]
    static let meetings: [Int: (project: KeyPath<DemoProjects, DemoProject>, title: String)] = [
        2: (\.agencyGeneral, "Agency Weekly"),
        3: (\.alpha, "Sprint review Client Alpha"),
        4: (\.beta, "Shop checkout sync"),
        5: (\.nord, "Studio North website sync"),
    ]
}

private enum DemoClassification {
    static func work(
        _ category: CategoryDefinition, _ project: DemoProject?, _ activity: ActivityType,
        source: ClassificationSource, confidence: Double = 0.9
    ) -> Classification {
        Classification(
            categoryID: category.id, scope: .work, projectName: project?.name, organization: project?.organization,
            activityType: activity, confidence: confidence, source: source
        )
    }

    static func personal(_ category: CategoryDefinition, source: ClassificationSource = .builtInRule) -> Classification {
        Classification(categoryID: category.id, scope: .personal, activityType: .other, confidence: 0.95, source: source)
    }

    /// Unclear work context: the engine's fallback / a doubtful LLM answer, flagged "review".
    static func unclear(
        _ category: CategoryDefinition, _ project: DemoProject, topic: String, source: ClassificationSource
    ) -> Classification {
        Classification(
            categoryID: category.id, scope: .work, projectName: project.name, organization: project.organization,
            activityType: .research, confidence: 0.45, source: source, topic: topic, needsReview: true
        )
    }
}

// MARK: - Day builder

/// Appends segments and presence intervals one after the other, starting at `cursor`.
private struct DayBuilder {
    var rng: SplitMix64
    var cursor: Date
    let projects: DemoProjects
    /// Older days: most "review" segments were already corrected in the review.
    let reviewsGetResolved: Bool
    let weekOfYear: Int
    var segments: [ActivitySegment] = []
    var presence: [PresenceInterval] = []
    /// Distractions of 2–4 min (→ "Distraction") and > 5 min (→ "Break") still allowed today.
    var mediumDistractions = 2
    var longDistractions = 0

    init(rng: SplitMix64, cursor: Date, projects: DemoProjects, reviewsGetResolved: Bool, weekOfYear: Int) {
        self.rng = rng
        self.cursor = cursor
        self.projects = projects
        self.reviewsGetResolved = reviewsGetResolved
        self.weekOfYear = weekOfYear
        longDistractions = chance(0.45) ? 1 : 0
    }

    // MARK: Day templates

    mutating func weekday(_ weekday: Int, isToday: Bool, now: Date, at: (Int, Int) -> Date) {
        // Today in the evening is one of the late days: started later, back at the desk until now.
        let late = isToday ? Calendar.current.component(.hour, from: now) >= 18 : chance(0.2)
        let startMinute = late ? int(465...570) : int(270...390)   // 07:45–09:30, usually 04:30–06:30
        cursor = at(0, 0).addingTimeInterval(TimeInterval(startMinute * 60 + int(0...59)))

        let clients = projects.clients
        let main = pick(clients)
        let second = pick(clients.filter { $0.name != main.name })
        var meeting: (project: DemoProject, title: String)?
        if let entry = DemoContent.meetings[weekday], isToday || weekday != 4 || chance(0.5) {
            meeting = (projects[keyPath: entry.project], entry.title)
        }
        var topics: [ReviewTopic] = [.solar, .invoicing, .accessibility]
        if !isToday {
            topics = [pick(ReviewTopic.pool)]
            if chance(0.5) { topics.append(pick(ReviewTopic.pool)) }
        }

        communication(minutes: 4...9)
        focus(main, minutes: 70...125)
        lock(minutes(15...35))                                     // breakfast
        if let meeting { self.meeting(meeting.project, title: meeting.title) }
        focus(second, minutes: 45...95)
        for topic in topics {
            review(topic)
            if chance(0.6) { focusStep(second) }
        }
        if isToday { unclearChat() }
        lock(minutes(40...70))                                     // lunch
        focus(chance(0.5) ? main : pick(clients), minutes: 55...110)
        communication(minutes: 15...35)
        if chance(0.45) { focus(projects.tracker, minutes: 25...60) }

        if isToday {
            // Today runs up to "now": a quiet afternoon, then back at the desk until now.
            let resume = now.addingTimeInterval(-TimeInterval(int(75...110) * 60))
            if resume > cursor.addingTimeInterval(20 * 60) {
                sleep(until: resume)
                review(.hosting)
                focus(projects.tracker, minutes: 120...150)
            }
        } else if late {
            sleep(until: max(cursor.addingTimeInterval(90 * 60), at(19, int(0...45))))
            focus(pick([projects.tracker, main]), minutes: 100...170)
            freeTime(minutes: 10...25)
        } else if chance(0.65) {
            sleep(until: max(cursor.addingTimeInterval(2 * 3600), at(19, int(0...90))))
            if chance(0.35) { hobby(minutes: 20...40) }
            freeTime(minutes: 20...70)
        }
    }

    mutating func saturday(at: (Int, Int) -> Date) {
        if chance(0.55) {
            cursor = at(7, int(0...150))
            whatsApp(seconds(40...150))
            youtube(minutes(8...15))
            focus(projects.tracker, minutes: 60...120)
            sleep(until: max(cursor.addingTimeInterval(2 * 3600), at(15, int(0...60))))
            hobby(minutes: 30...70)
            if chance(0.5) {
                sleep(until: max(cursor.addingTimeInterval(3 * 3600), at(20, int(0...60))))
                freeTime(minutes: 30...80)
            }
        } else if chance(0.6) {
            cursor = at(10, int(0...90))
            hobby(minutes: 25...50)
            freeTime(minutes: 20...45)
        }
    }

    mutating func sunday(at: (Int, Int) -> Date) {
        if chance(0.35) {
            cursor = at(9, int(0...120))
            focus(projects.tracker, minutes: 30...60)
            sleep(until: max(cursor.addingTimeInterval(2 * 3600), at(16, int(0...60))))
            hobby(minutes: 20...45)
        } else if chance(0.4) {
            cursor = at(20, int(0...60))
            freeTime(minutes: 25...60)
        }
    }

    // MARK: Blocks

    /// Deep work on one project: editor, terminal, Claude, local preview, GitHub – with the usual interruptions.
    mutating func focus(_ project: DemoProject, minutes range: ClosedRange<Int>) {
        let end = cursor.addingTimeInterval(minutes(range))
        while cursor < end {
            focusStep(project)
        }
    }

    enum FocusStep {
        case code, terminal, claude, localhost, github
        case shortVideo, spotify, mediumVideo, longVideo, whatsApp
        case shortIdle, agentIdle, awayIdle
    }

    mutating func focusStep(_ project: DemoProject) {
        let step = weighted([
            (FocusStep.code, 30), (.terminal, 12), (.claude, 12),
            (.localhost, project.localhostURL == nil ? 0 : 8), (.github, 7),
            (.shortVideo, 3), (.spotify, 2), (.mediumVideo, mediumDistractions > 0 ? 2 : 0),
            (.longVideo, longDistractions > 0 ? 1 : 0), (.whatsApp, 3),
            (.shortIdle, 4), (.agentIdle, 3), (.awayIdle, 1),
        ])
        switch step {
        case .code:
            let file = pick(project.files)
            record(
                .code, minutes(4...16),
                topic(DemoClassification.work(BuiltInCategory.coding, project, .implementation, source: .projectRule), project),
                title: "\(file) — \(project.name)", path: "\(DemoContent.home)/Developer/\(project.name)/\(file)"
            )
        case .terminal:
            record(
                .terminal, seconds(40...240), DemoClassification.work(BuiltInCategory.coding, project, .implementation, source: .projectRule),
                title: "\(project.name) — zsh — 120×36", path: "\(DemoContent.home)/Developer/\(project.name)"
            )
        case .claude:
            record(
                .claude, minutes(1...7),
                topic(DemoClassification.work(BuiltInCategory.ai, project, .implementation, source: .contextRule, confidence: 0.8), project),
                title: pick(project.chatTitles.isEmpty ? ["New chat"] : project.chatTitles)
            )
        case .localhost:
            record(
                chance(0.6) ? .safari : .chrome, seconds(40...240), domain: "localhost",
                DemoClassification.work(BuiltInCategory.coding, project, .implementation, source: .contextRule, confidence: 0.85),
                title: project.localhostTitle, url: project.localhostURL
            )
        case .github:
            let repository = project.repository ?? "demo-dev/\(project.name)"
            let number = int(12...140)
            record(
                chance(0.6) ? .safari : .chrome, seconds(60...300), domain: "github.com",
                DemoClassification.work(BuiltInCategory.coding, project, .implementation, source: .projectRule, confidence: 0.85),
                title: pick(["Pull Request #\(number) · \(repository)", "Issues · \(repository)", "Actions · \(repository)"]),
                url: "https://github.com/\(repository)/pull/\(number)"
            )
        case .shortVideo:
            youtube(seconds(15...55))                               // absorbed into the surrounding work
        case .spotify:
            record(.spotify, seconds(20...110), DemoClassification.personal(BuiltInCategory.entertainment), title: "Spotify")
        case .mediumVideo:
            mediumDistractions -= 1
            youtube(seconds(120...240))                             // "Distraction"
        case .longVideo:
            longDistractions -= 1
            youtube(seconds(360...660))                             // > 5 min: "Break"
        case .whatsApp:
            whatsApp(seconds(30...150))
        case .shortIdle:
            idle(seconds(40...150), agent: false)                   // reading, thinking: still work
        case .agentIdle:
            idle(seconds(450...720), agent: true)                   // Claude Code works, nobody types
        case .awayIdle:
            idle(seconds(210...480), agent: false)                  // > 3 min without input: away
        }
    }

    mutating func communication(minutes range: ClosedRange<Int>) {
        enum Step { case mail, agencyMail, productMail, notion, whatsApp, idle }
        let end = cursor.addingTimeInterval(minutes(range))
        while cursor < end {
            switch weighted([(Step.mail, 4), (.agencyMail, 3), (.productMail, 1), (.notion, 2), (.whatsApp, 1), (.idle, 1)]) {
            case .mail:
                let mail = Classification(
                    categoryID: BuiltInCategory.communication.id, scope: .work, organization: "Agency",
                    activityType: .communication, confidence: 0.7, source: .builtInRule
                )
                record(.mail, seconds(90...420), mail, title: pick(DemoContent.mailSubjects))
            case .agencyMail:
                record(
                    .chrome, seconds(90...360), domain: "google.com",
                    DemoClassification.work(BuiltInCategory.communication, projects.agencyGeneral, .communication, source: .contextRule),
                    title: "Inbox (\(int(1...9))) – Agency – Gmail", url: "https://mail.google.com/mail/u/1/#inbox"
                )
            case .productMail:
                record(
                    .safari, seconds(60...240), domain: "google.com",
                    DemoClassification.work(BuiltInCategory.communication, projects.productGeneral, .communication, source: .contextRule),
                    title: "Inbox – Products – Gmail", url: "https://mail.google.com/mail/u/0/#inbox"
                )
            case .notion:
                let page = pick(DemoContent.notionPages + ["Weekly plan CW \(weekOfYear)"])
                record(
                    .notion, seconds(120...540),
                    DemoClassification.work(BuiltInCategory.planning, projects.agencyGeneral, .planning, source: .builtInRule, confidence: 0.75),
                    title: page
                )
            case .whatsApp:
                whatsApp(seconds(30...120))
            case .idle:
                idle(seconds(40...120), agent: false)
            }
        }
    }

    /// Preparation (work on the meeting's project right before), the call itself, follow-up.
    /// The time model derives "Vorbereitung" / "Nachbereitung" from the 30 min around the meeting.
    mutating func meeting(_ project: DemoProject, title: String) {
        let planning = DemoClassification.work(BuiltInCategory.planning, project, .planning, source: .projectRule, confidence: 0.75)
        record(.notion, minutes(4...10), planning, title: "\(title) – Agenda")
        if !project.files.isEmpty { focusStep(project) }

        let call = DemoClassification.work(BuiltInCategory.meetings, project, .meeting, source: .projectRule)
        let start = cursor
        record(.zoom, minutes(14...28), call, title: "Zoom Meeting")
        if chance(0.6) { record(.notion, minutes(1...3), planning, title: "\(title) – Notes") }
        record(.zoom, minutes(12...30), call, title: "Zoom Meeting")
        presence.append(PresenceInterval(kind: .meeting, start: start, end: cursor))

        record(.notion, minutes(4...9), planning, title: "\(title) – Notes")
        let followUp = DemoClassification.work(BuiltInCategory.communication, project, .communication, source: .projectRule, confidence: 0.7)
        record(.mail, minutes(2...5), followUp, title: "Re: \(title)")
    }

    /// An unclear page: work research without a project, flagged "review" (resolved on older days).
    mutating func review(_ topic: ReviewTopic) {
        var classification = DemoClassification.unclear(
            BuiltInCategory.research, projects.agencyCatchAll, topic: topic.topic, source: .fallback
        )
        var reviewed = false
        if reviewsGetResolved, chance(0.75) {
            classification = DemoClassification.work(
                BuiltInCategory.research, pick([projects.alpha, projects.beta]), .research, source: .manual, confidence: 1
            )
            reviewed = true
        }
        record(
            topic.usesChrome ? .chrome : .safari, minutes(2...7), domain: topic.domain, classification,
            title: topic.title, url: topic.url, reviewed: reviewed
        )
    }

    /// A Claude chat the local AI could not place (today's review list).
    mutating func unclearChat() {
        record(
            .claude, minutes(3...8),
            DemoClassification.unclear(BuiltInCategory.ai, projects.agencyCatchAll, topic: "Proposal: website relaunch", source: .llm),
            title: "Write a proposal for a website relaunch"
        )
    }

    /// Guitar practice: a music theory video and notes (area "Personal Hobbies", activity learning).
    mutating func hobby(minutes range: ClosedRange<Int>) {
        let end = cursor.addingTimeInterval(minutes(range))
        let topics = ["Music theory: cadences", "Practicing chord changes", "Fingerpicking technique", "Learning a song"]
        while cursor < end {
            let classification = Classification(
                categoryID: BuiltInCategory.personal.id, scope: .personal, projectName: DemoProjects.guitar,
                activityType: .learning, confidence: 0.85, source: .llm, topic: pick(topics)
            )
            if chance(0.65) {
                record(chance(0.5) ? .safari : .chrome, minutes(8...18), domain: "youtube.com", classification,
                       title: "Learn guitar – YouTube", url: "https://www.youtube.com/watch?v=demo")
            } else {
                record(.notion, minutes(3...8), classification, title: "Guitar – practice plan")
            }
        }
    }

    /// The classification with a topic of the project (most of the time; the AI does not name every context).
    mutating func topic(_ classification: Classification, _ project: DemoProject) -> Classification {
        guard !project.topics.isEmpty, chance(0.8) else { return classification }
        var copy = classification
        copy.topic = pick(project.topics)
        return copy
    }

    /// Evening: YouTube and WhatsApp after work ("Freizeit").
    mutating func freeTime(minutes range: ClosedRange<Int>) {
        let end = cursor.addingTimeInterval(minutes(range))
        while cursor < end {
            if chance(0.7) {
                youtube(minutes(6...20))
            } else {
                whatsApp(seconds(40...200))
            }
        }
    }

    // MARK: Primitives

    mutating func youtube(_ duration: TimeInterval) {
        let alphabet = Array("abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var id = ""
        for _ in 0..<11 { id.append(pick(alphabet)) }
        record(
            chance(0.5) ? .safari : .chrome, duration, domain: "youtube.com",
            DemoClassification.personal(BuiltInCategory.entertainment, source: .contextRule),
            title: "\(pick(DemoContent.videos)) – YouTube", url: "https://www.youtube.com/watch?v=\(id)"
        )
    }

    mutating func whatsApp(_ duration: TimeInterval) {
        record(.whatsApp, duration, DemoClassification.personal(BuiltInCategory.personal), title: "WhatsApp")
    }

    mutating func record(
        _ app: DemoApp, _ duration: TimeInterval, domain: String? = nil, _ classification: Classification,
        title: String? = nil, url: String? = nil, path: String? = nil, reviewed: Bool = false
    ) {
        guard duration > 0 else { return }
        let end = cursor.addingTimeInterval(duration)
        var detail: SegmentDetail?
        if title != nil || url != nil || path != nil || classification.topic != nil {
            detail = SegmentDetail(windowTitle: title, url: url, documentPath: path, topic: classification.topic, createdAt: cursor)
        }
        segments.append(ActivitySegment(
            start: cursor, end: end, bundleID: app.bundleID, appName: app.name, domain: domain,
            classification: classification, reviewed: reviewed, detail: detail
        ))
        cursor = end
    }

    /// No input for `duration`: the frontmost segment continues, an idle interval starts at the last input.
    /// With `agent`, Claude Code runs in the background meanwhile.
    mutating func idle(_ duration: TimeInterval, agent: Bool) {
        guard let last = segments.indices.last, segments[last].end == cursor else { return }
        let end = cursor.addingTimeInterval(duration)
        segments[last].end = end
        presence.append(PresenceInterval(kind: .idle, start: cursor, end: end))
        if agent {
            presence.append(PresenceInterval(
                kind: .backgroundWork,
                start: cursor.addingTimeInterval(-seconds(60...240)),
                end: end.addingTimeInterval(-seconds(0...45)),
                label: "Claude Code"
            ))
        }
        cursor = end
    }

    mutating func lock(_ duration: TimeInterval) {
        let end = cursor.addingTimeInterval(duration)
        presence.append(PresenceInterval(kind: .locked, start: cursor, end: end))
        cursor = end
    }

    mutating func sleep(until end: Date) {
        guard end > cursor else { return }
        presence.append(PresenceInterval(kind: .asleep, start: cursor, end: end))
        cursor = end
    }

    // MARK: Random helpers

    mutating func int(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &rng) }
    mutating func seconds(_ range: ClosedRange<Int>) -> TimeInterval { TimeInterval(int(range)) }
    mutating func minutes(_ range: ClosedRange<Int>) -> TimeInterval { TimeInterval(int(range) * 60 + int(0...59)) }
    mutating func chance(_ probability: Double) -> Bool { Double.random(in: 0..<1, using: &rng) < probability }
    mutating func pick<T>(_ items: [T]) -> T { items[int(0...(items.count - 1))] }

    mutating func weighted<T>(_ options: [(T, Int)]) -> T {
        let total = options.reduce(0) { $0 + $1.1 }
        var roll = int(0...(total - 1))
        for (option, weight) in options {
            if roll < weight { return option }
            roll -= weight
        }
        return options[0].0
    }
}

/// Small deterministic generator (SplitMix64), so the demo days are the same on every run.
private struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
