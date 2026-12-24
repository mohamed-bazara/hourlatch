import Foundation
import TrackerCore
@testable import TrackerIntelligence

enum Fixtures {
    static let date = Date(timeIntervalSince1970: 1_792_000_000)

    static func window(
        bundleID: String = "com.apple.Safari",
        appName: String = "Safari",
        title: String? = "solar storage Vergleich",
        url: String? = nil,
        documentPath: String? = nil,
        profile: String? = nil,
        isPrivate: Bool = false
    ) -> WindowSnapshot {
        WindowSnapshot(
            bundleID: bundleID,
            appName: appName,
            pid: 4242,
            windowTitle: title,
            documentPath: documentPath,
            url: url,
            browserProfile: profile,
            isPrivateWindow: isPrivate
        )
    }

    static func features(
        for window: WindowSnapshot,
        searchQuery: String? = nil,
        accountEmail: String? = nil,
        normalizedTitle: String? = nil
    ) -> ContextFeatures {
        let host = PrivacyZones.host(of: window.url)
        return ContextFeatures(
            bundleID: window.bundleID,
            appName: window.appName,
            isBrowser: window.url != nil,
            host: host,
            domain: host,
            isLocalhost: host == "localhost",
            accountEmail: accountEmail,
            browserProfile: window.browserProfile,
            searchQuery: searchQuery,
            normalizedTitle: normalizedTitle ?? window.windowTitle
        )
    }

    static func project(_ name: String, organization: String? = "Agency", archived: Bool = false) -> Project {
        Project(name: name, organization: organization, isArchived: archived, createdAt: date)
    }

    static func request(
        bundleID: String = "com.apple.Safari",
        domain: String? = nil,
        profileScope: Scope? = nil,
        profileOrganization: String? = nil,
        projects: [KnownProject] = [KnownProject(name: "client-x", organization: "Agency"), KnownProject(name: "Products Website", organization: "Products")],
        areas: [KnownArea] = []
    ) -> LLMClassificationRequest {
        LLMClassificationRequest(
            appName: "Safari",
            bundleID: bundleID,
            windowTitle: "Titel",
            domain: domain,
            profileScope: profileScope,
            profileOrganization: profileOrganization,
            knownProjects: projects,
            knownAreas: areas
        )
    }

    static func answer(
        category: String = "research",
        scope: Scope = .work,
        distraction: Bool = false,
        project: String = "",
        activity: ActivityType = .research,
        topic: String = "Research: solar storage",
        confidence: Int = 90,
        area: String = ""
    ) -> LLMAnswer {
        LLMAnswer(
            categoryID: category,
            areaName: area,
            scope: scope,
            isDistraction: distraction,
            projectName: project,
            activityType: activity,
            topic: topic,
            confidence: confidence
        )
    }

    /// The four default areas with IDs 1 … 4.
    static let areas: [KnownArea] = [
        KnownArea(id: 1, name: "Agency", kind: .work, productivity: .productive),
        KnownArea(id: 2, name: "Products", kind: .work, productivity: .productive),
        KnownArea(id: 3, name: "Personal Hobbies", kind: .personal, productivity: .neutral),
        KnownArea(id: 4, name: "Personal Media", kind: .personal, productivity: .distracting),
    ]
}
