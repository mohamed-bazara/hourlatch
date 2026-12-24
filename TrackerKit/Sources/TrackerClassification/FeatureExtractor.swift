import Foundation
import TrackerCore

/// Turns a raw `WindowSnapshot` into `ContextFeatures` (domain, project hint, account, search query, title).
///
/// Privacy: for privacy zones and private browser windows only the app and host/domain are returned –
/// no title, search query, account, project hint or profile; for withheld browser content
/// (`WindowSnapshot.contentWithheld`) additionally the profile. Nothing is logged or stored here.
public struct FeatureExtractor: Sendable {
    /// File-existence check, injectable for tests. Used only to find ".git" folders.
    public typealias FileExistsCheck = @Sendable (String) -> Bool

    /// The real file system check. Paths on network shares are never touched (an unreachable server would
    /// block the caller for seconds); they count as "does not exist".
    public static let defaultFileExists: FileExistsCheck = { path in
        guard !MountTable.isOnNonLocalVolume(path) else { return false }
        return FileManager.default.fileExists(atPath: path)
    }

    private let privacyZones: PrivacyZones
    private let pathResolver: PathProjectResolver
    private let projectMatcher: KnownProjectMatcher

    /// - Parameters:
    ///   - settings: provides privacy zones and `projectRoots` ("~" is expanded).
    ///   - projects: known projects; names and keywords are matched against titles.
    ///   - fileExists: used to detect ".git" while walking up from a document path.
    ///   - homeDirectory: the user's home folder (injectable for tests).
    public init(
        settings: TrackerSettings,
        projects: [Project],
        fileExists: @escaping FileExistsCheck = FeatureExtractor.defaultFileExists,
        homeDirectory: String = NSHomeDirectory()
    ) {
        self.privacyZones = settings.privacyZones
        let folders = projects.filter { !$0.isArchived }.flatMap { project in
            project.folders.filter(PathProjectResolver.isPath).map { (path: $0, projectName: project.name) }
        }
        self.pathResolver = PathProjectResolver(
            projectRoots: settings.projectRoots,
            homeDirectory: homeDirectory,
            projectFolders: folders,
            fileExists: fileExists
        )
        self.projectMatcher = KnownProjectMatcher(projects: projects)
    }

    /// Extracts the features of the frontmost window.
    public func features(for window: WindowSnapshot) -> ContextFeatures {
        let isBrowser = AppCatalog.isBrowser(bundleID: window.bundleID)
        let url = ParsedURL(window.url)
        let host = url?.host
        var features = ContextFeatures(
            bundleID: window.bundleID,
            appName: window.appName,
            isBrowser: isBrowser,
            host: host,
            domain: host.map(DomainParser.registrableDomain(of:)),
            isLocalhost: host.map(DomainParser.isLocalhost) ?? false
        )

        // Privacy zones and private windows: app + host/domain only.
        if window.isPrivateWindow || privacyZones.isPrivacyZone(window) {
            return features
        }

        features.browserProfile = Self.nonEmpty(window.browserProfile)
        // Withheld browser content (fail closed): app, host/domain and profile only.
        if window.contentWithheld {
            return features
        }
        features.normalizedTitle = TitleParser.normalize(Self.nonEmpty(window.tabTitle) ?? window.windowTitle, appName: window.appName)
        features.accountEmail = window.tabTitle.flatMap(TitleParser.firstEmail(in:))
            ?? window.windowTitle.flatMap(TitleParser.firstEmail(in:))
            ?? url.flatMap(WebContext.accountEmail(in:))
        if let url, let domain = features.domain {
            features.accountIndex = WebContext.accountIndex(in: url)
            features.searchQuery = WebContext.searchQuery(in: url, domain: domain)
        }
        features.projectHint = projectHint(for: window, normalizedTitle: features.normalizedTitle)
        return features
    }

    // MARK: Project hint

    /// Order: folders assigned to a project → configured project roots → editor workspace from the title → Git repository (or terminal cwd)
    /// → known project names/keywords/folder names as a folder of the document path → known project names/keywords
    /// in the title.
    private func projectHint(for window: WindowSnapshot, normalizedTitle: String?) -> String? {
        let path = Self.nonEmpty(window.documentPath)
        let pathIsFolder = AppCatalog.documentPathIsFolder(bundleID: window.bundleID) || (path?.hasSuffix("/") ?? false)

        if let path, let project = pathResolver.folderProject(forPath: path) {
            return project
        }
        if let path, let hint = pathResolver.rootHint(forPath: path, isFolder: pathIsFolder) {
            return hint
        }
        if let style = AppCatalog.editorTitleStyle(bundleID: window.bundleID),
           let title = window.windowTitle,
           let hint = TitleParser.editorWorkspace(fromTitle: title, appName: window.appName, style: style),
           let valid = pathResolver.validName(hint) {
            return valid
        }
        if let path, let hint = pathResolver.repositoryHint(
            forPath: path,
            isFolder: pathIsFolder,
            allowFolderName: AppCatalog.isTerminal(bundleID: window.bundleID)
        ) {
            return hint
        }
        if let path, let components = PathProjectResolver.components(ofPath: path, home: pathResolver.homeComponents) {
            // Folders only: the file name itself is not a project hint.
            let folders = pathIsFolder ? components : Array(components.dropLast())
            if let project = projectMatcher.project(inFolders: folders) { return project.name }
        }
        if let normalizedTitle, !projectMatcher.isEmpty {
            return projectMatcher.projectName(in: normalizedTitle)
        }
        return nil
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
