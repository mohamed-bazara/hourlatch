import Foundation
import TrackerCore

/// Default app and domain rules (docs/06-categories.md, docs/09 section 3 step 5).
///
/// Research rules (search engines, Wikipedia, google.com) mark *generic browsing*: the engine gives
/// them low confidence and asks the LLM. Entertainment/social rules are distractions in every profile.
public enum BuiltInRules {
    /// All default rules, origin `.builtIn`, without database IDs.
    public static func all(createdAt: Date) -> [ClassificationRule] {
        entries.map { $0.rule(createdAt: createdAt) }
    }

    /// Priorities: exact hosts beat domains, bundle IDs beat app names.
    static let hostPriority = 20
    static let domainPriority = 10
    static let bundleIDPriority = 10
    static let appNamePriority = 5

    struct Entry: Sendable {
        let matcher: RuleMatcher
        let category: CategoryDefinition
        var scope: Scope?
        var activityType: ActivityType?

        func rule(createdAt: Date) -> ClassificationRule {
            ClassificationRule(
                matcher: matcher,
                categoryID: category.id,
                scope: scope,
                activityType: activityType,
                priority: BuiltInRules.priority(of: matcher),
                origin: .builtIn,
                createdAt: createdAt
            )
        }
    }

    static func priority(of matcher: RuleMatcher) -> Int {
        switch matcher {
        case .host: hostPriority
        case .domain: domainPriority
        case .bundleID: bundleIDPriority
        default: appNamePriority
        }
    }

    // MARK: Table

    static let entries: [Entry] = appEntries + domainEntries

    private typealias C = BuiltInCategory

    private static func apps(_ ids: [String], _ category: CategoryDefinition, scope: Scope? = nil, activity: ActivityType? = nil) -> [Entry] {
        ids.map { Entry(matcher: .bundleID($0), category: category, scope: scope, activityType: activity) }
    }

    private static func names(_ names: [String], _ category: CategoryDefinition, scope: Scope? = nil, activity: ActivityType? = nil) -> [Entry] {
        names.map { Entry(matcher: .appName($0), category: category, scope: scope, activityType: activity) }
    }

    private static func domains(_ domains: [String], _ category: CategoryDefinition, scope: Scope? = nil, activity: ActivityType? = nil) -> [Entry] {
        domains.map { Entry(matcher: .domain($0), category: category, scope: scope, activityType: activity) }
    }

    private static func hosts(_ hosts: [String], _ category: CategoryDefinition, scope: Scope? = nil, activity: ActivityType? = nil) -> [Entry] {
        hosts.map { Entry(matcher: .host($0), category: category, scope: scope, activityType: activity) }
    }

    private static let appEntries: [Entry] = [
        apps([
            "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92", "com.vscodium",
            "dev.zed.Zed", "com.apple.dt.Xcode", "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
            "dev.warp.Warp-Stable", "dev.kdrag0n.MacVirt",
        ], C.coding),
        apps([
            "com.anthropic.claudefordesktop", "com.openai.codex", "com.openai.chat", "ai.perplexity.macv3",
            "ai.perplexity.mac", "com.google.GeminiMacOS",
        ], C.ai),
        apps(["us.zoom.xos", "com.apple.FaceTime", "com.microsoft.teams2"], C.meetings, activity: .meeting),
        apps(["com.apple.mail"], C.communication),
        apps(["com.tinyspeck.slackmacgap"], C.communication, scope: .work),
        apps(["net.whatsapp.WhatsApp"], C.personal, scope: .personal),
        names([
            "Bible", "YouVersion", "Olive Tree Bible", "Logos", "Hallow", "Calm", "Headspace", "Insight Timer", "Quran",
            "Al Quran", "Quran Majeed", "Quran Pro", "Tarteel", "Tarteel AI",
        ], C.personal, scope: .personal),
        apps([
            "notion.id", "com.cron.electron", "com.apple.Notes", "com.gingerlabs.notability.desktop", "com.apple.iCal",
        ], C.planning),
        apps([
            "com.microsoft.Word", "com.microsoft.Excel", "com.microsoft.Powerpoint", "com.google.drivefs.shortcuts.docs",
            "com.google.drivefs.shortcuts.sheets", "com.google.drivefs.shortcuts.slides", "com.coteditor.CotEditor",
            "com.apple.Preview", "com.apple.TextEdit", "com.apple.iWork.Pages", "com.apple.iWork.Numbers",
            "com.apple.iWork.Keynote",
        ], C.documents),
        apps(["com.canva.canvaeditor", "com.figma.Desktop", "com.lemon.lvoverseas"], C.design),
        names(["CapCut"], C.design),
        apps([
            "com.apple.finder", "com.apple.systempreferences", "io.rize", "com.withopal.opalmacos",
            "com.apple.ActivityMonitor",
            "com.mohamedbazara.PrivacyTimeTracker", // this app (review, settings)
        ], C.system),
        names(["Finom", "Qonto", "Kontist"], C.finance, scope: .work, activity: .admin),
        names(["Finanzfluss", "Finanzfluss Copilot", "Finanzguru"], C.finance, scope: .personal, activity: .admin),
        apps(["com.spotify.client", "com.apple.Music", "com.apple.TV"], C.entertainment, scope: .personal),
    ].flatMap { $0 }

    private static let domainEntries: [Entry] = [
        domains([
            "github.com", "gitlab.com", "bitbucket.org", "stackoverflow.com", "stackexchange.com", "swift.org", "localhost",
        ], C.coding),
        hosts(["developer.apple.com", "developer.mozilla.org"], C.coding),
        domains(["claude.ai", "chatgpt.com", "perplexity.ai"], C.ai),
        hosts(["chat.openai.com", "gemini.google.com"], C.ai),
        hosts(["meet.google.com", "teams.microsoft.com", "teams.live.com"], C.meetings, activity: .meeting),
        domains(["zoom.us"], C.meetings, activity: .meeting),
        hosts(["mail.google.com", "outlook.live.com", "outlook.office.com"], C.communication),
        domains(["linkedin.com"], C.communication),
        domains(["slack.com"], C.communication, scope: .work),
        hosts(["web.whatsapp.com"], C.personal, scope: .personal),
        domains([
            "bible.com", "bibleserver.com", "die-bibel.de", "quran.com", "tarteel.ai", "sefaria.org", "calm.com",
            "headspace.com",
        ], C.personal, scope: .personal),
        hosts(["calendar.google.com", "keep.google.com"], C.planning),
        domains(["notion.so", "notion.com"], C.planning),
        hosts(["docs.google.com", "sheets.google.com", "slides.google.com", "drive.google.com"], C.documents),
        domains(["office.com"], C.documents),
        domains(["canva.com", "figma.com"], C.design),
        domains(["finom.co", "finom.com", "qonto.com", "kontist.com"], C.finance, scope: .work, activity: .admin),
        domains(["sparkasse.de", "finanzfluss.de", "finanzguru.de", "paypal.com"], C.finance, scope: .personal, activity: .admin),
        domains([
            "youtube.com", "youtu.be", "spotify.com", "netflix.com", "twitch.tv", "primevideo.com", "disneyplus.com",
        ], C.entertainment, scope: .personal),
        hosts(["music.youtube.com", "open.spotify.com"], C.entertainment, scope: .personal),
        domains([
            "instagram.com", "tiktok.com", "facebook.com", "x.com", "twitter.com", "reddit.com", "threads.net",
        ], C.social, scope: .personal),
        domains([
            "wikipedia.org", "google.com", "google.de", "google.at", "google.ch", "bing.com", "duckduckgo.com",
            "ecosia.org", "startpage.com",
        ], C.research),
        hosts(["search.brave.com"], C.research),
    ].flatMap { $0 }
}
