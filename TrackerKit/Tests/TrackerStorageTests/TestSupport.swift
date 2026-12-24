import Foundation
import Testing
import TrackerCore
@testable import TrackerStorage

/// Shared fixtures. Dates are whole unix seconds so REAL round trips are exact.
enum Fixture {
    static let t0 = Date(timeIntervalSince1970: 1_760_000_000)

    static func at(_ seconds: TimeInterval) -> Date {
        t0.addingTimeInterval(seconds)
    }

    static func classification(
        category: String = BuiltInCategory.coding.id,
        scope: Scope = .work,
        project: String? = nil,
        organization: String? = nil,
        activity: ActivityType = .implementation,
        confidence: Double = 0.9,
        source: ClassificationSource = .builtInRule,
        topic: String? = nil,
        needsReview: Bool = false,
        isPrivacyZone: Bool = false,
        stateOverride: TimeState? = nil
    ) -> Classification {
        Classification(
            categoryID: category,
            scope: scope,
            projectName: project,
            organization: organization,
            activityType: activity,
            confidence: confidence,
            source: source,
            topic: topic,
            needsReview: needsReview,
            isPrivacyZone: isPrivacyZone,
            stateOverride: stateOverride
        )
    }

    static func segment(
        from start: TimeInterval,
        to end: TimeInterval,
        bundleID: String = "com.microsoft.VSCode",
        appName: String = "Code",
        domain: String? = nil,
        classification: Classification = classification(),
        reviewed: Bool = false,
        detail: SegmentDetail? = nil
    ) -> ActivitySegment {
        ActivitySegment(
            start: at(start),
            end: at(end),
            bundleID: bundleID,
            appName: appName,
            domain: domain,
            classification: classification,
            reviewed: reviewed,
            detail: detail
        )
    }

    static func detail(
        title: String? = "ClientPortal – main.swift",
        url: String? = "http://localhost:3000/dashboard",
        path: String? = "/Users/me/Projects/ClientPortal/main.swift",
        topic: String? = nil,
        createdAt: TimeInterval = 0
    ) -> SegmentDetail {
        SegmentDetail(windowTitle: title, url: url, documentPath: path, topic: topic, createdAt: at(createdAt))
    }
}

/// A unique directory below the test temp dir, removed when the value is released.
final class TemporaryDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appending(path: "TrackerStorageTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    func file(_ name: String) -> URL {
        url.appending(path: name, directoryHint: .notDirectory)
    }
}

/// POSIX permission bits of a file or directory.
func permissions(of url: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
    return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

/// True if the raw bytes of the file contain `marker` (UTF-8).
func fileContains(_ url: URL, _ marker: String) throws -> Bool {
    let path = url.path(percentEncoded: false)
    guard FileManager.default.fileExists(atPath: path) else { return false }
    let data = try Data(contentsOf: url)
    return data.range(of: Data(marker.utf8)) != nil
}
