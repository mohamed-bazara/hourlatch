import Foundation

/// Derives a project name from a document path or working directory:
/// configured project roots first, then the nearest Git repository.
struct PathProjectResolver: Sendable {
    /// Folder names that never name a project (case-insensitive).
    static let genericFolderNames: Set<String> = [
        "documents", "dokumente", "desktop", "schreibtisch", "downloads", "library", "applications", "programme",
        "icloud drive", "mobile documents", "com~apple~clouddocs", "cloudstorage", "google drive", "my drive",
        "meine ablage", "dropbox", "onedrive", "tmp", "temp", "var", "private", "users", "volumes", "shared",
        "pictures", "bilder", "movies", "filme", "music", "musik", "public", "öffentlich", "sites",
        "developer", "dev", "projects", "projekte", "code", "src", "source", "sources", "repos", "repositories",
        "git", "github", "workspace", "workspaces", "untitled folder", "neuer ordner", "opt", "usr", "etc",
    ]

    /// Top-level system folders where no Git walk is done. "net" and "network" are automounter folders: a
    /// file check there mounts (and may wait for) a network server. Other network shares under /Volumes are
    /// skipped by `FeatureExtractor.defaultFileExists`.
    static let systemTopLevelFolders: Set<String> = [
        "system", "private", "usr", "bin", "sbin", "dev", "cores", "etc", "tmp", "var", "library", "applications",
        "net", "network",
    ]

    /// Maximum number of parent folders checked for a ".git" entry.
    static let maxGitWalkDepth = 12

    let homeComponents: [String]
    let rootComponents: [[String]]
    /// Folders assigned to a project (``Project/folders`` entries that are paths), longest first.
    let projectFolders: [(components: [String], projectName: String)]
    let fileExists: @Sendable (String) -> Bool

    /// - Parameter projectFolders: absolute or "~" paths with the project they belong to.
    init(
        projectRoots: [String],
        homeDirectory: String,
        projectFolders: [(path: String, projectName: String)] = [],
        fileExists: @escaping @Sendable (String) -> Bool
    ) {
        let home = Self.components(ofPath: homeDirectory, home: []) ?? []
        self.homeComponents = home
        self.rootComponents = projectRoots
            .compactMap { Self.components(ofPath: $0, home: home) }
            .filter { !$0.isEmpty }
        self.projectFolders = projectFolders
            .compactMap { entry in
                Self.components(ofPath: entry.path, home: home).map { (components: $0, projectName: entry.projectName) }
            }
            .filter { $0.components.count >= 2 }
            .enumerated()
            .sorted { lhs, rhs in
                lhs.element.components.count != rhs.element.components.count
                    ? lhs.element.components.count > rhs.element.components.count
                    : lhs.offset < rhs.offset
            }
            .map(\.element)
        self.fileExists = fileExists
    }

    /// Project whose assigned folder contains the path (or is the path); the deepest folder wins.
    /// String comparison only, no file system access.
    func folderProject(forPath rawPath: String) -> String? {
        guard !projectFolders.isEmpty, let path = Self.components(ofPath: rawPath, home: homeComponents) else { return nil }
        return projectFolders.first { path.count >= $0.components.count && Self.hasPrefix(path, $0.components) }?.projectName
    }

    /// True for ``Project/folders`` entries that are paths (absolute, "~" or file URL) rather than folder names.
    static func isPath(_ entry: String) -> Bool {
        let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("/") || trimmed.hasPrefix("~") || trimmed.lowercased().hasPrefix("file://")
    }

    /// Project below one of the configured roots: the first path component below the root.
    func rootHint(forPath rawPath: String, isFolder: Bool) -> String? {
        guard let path = Self.components(ofPath: rawPath, home: homeComponents) else { return nil }
        for root in rootComponents where path.count > root.count && Self.hasPrefix(path, root) {
            // A file directly inside the root is no project folder.
            guard isFolder || path.count >= root.count + 2 else { continue }
            return validName(path[root.count])
        }
        return nil
    }

    /// Name of the nearest folder containing ".git". For folder contexts (terminal cwd) the folder's own
    /// name is used as a last resort when `allowFolderName` is set.
    func repositoryHint(forPath rawPath: String, isFolder: Bool, allowFolderName: Bool) -> String? {
        guard let path = Self.components(ofPath: rawPath, home: homeComponents) else { return nil }
        let folder = isFolder ? path : Array(path.dropLast())
        guard let top = folder.first, !Self.systemTopLevelFolders.contains(top.lowercased()) else { return nil }

        var directory = folder
        var steps = 0
        while directory.count > 1, directory != homeComponents, steps < Self.maxGitWalkDepth {
            if fileExists("/" + directory.joined(separator: "/") + "/.git") {
                return validName(directory[directory.count - 1])
            }
            directory.removeLast()
            steps += 1
        }
        guard allowFolderName, folder != homeComponents, let last = folder.last else { return nil }
        return validName(last)
    }

    /// Nil for generic, hidden, e-mail-like or overly long folder names.
    func validName(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 100, !name.hasPrefix("."), !name.contains("@") else { return nil }
        let lower = name.lowercased()
        if Self.genericFolderNames.contains(lower) { return nil }
        if let homeName = homeComponents.last, lower == homeName.lowercased() { return nil }
        return name
    }

    // MARK: Path handling (string-only, no file system access)

    /// Absolute path components; expands "~" and "file://" URLs, resolves "." and "..". Nil for relative paths.
    static func components(ofPath raw: String, home: [String]) -> [String]? {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.lowercased().hasPrefix("file://") {
            guard let decoded = URLComponents(string: path)?.path else { return nil }
            path = decoded
        }
        var result: [String]
        if path == "~" || path.hasPrefix("~/") {
            result = home
            path = String(path.dropFirst())
        } else {
            guard path.hasPrefix("/") else { return nil }
            result = []
        }
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".": continue
            case "..": if !result.isEmpty { result.removeLast() }
            default: result.append(String(component))
            }
        }
        return result
    }

    private static func hasPrefix(_ path: [String], _ prefix: [String]) -> Bool {
        zip(path, prefix).allSatisfy { $0.caseInsensitiveCompare($1) == .orderedSame }
    }
}
