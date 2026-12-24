import Foundation

/// How a code editor builds its window title.
public enum EditorTitleStyle: Sendable, Equatable {
    /// VS Code family: "file — folder" → the workspace is the last component.
    case workspaceLast
    /// Zed: "folder — file" → the workspace is the first component.
    case workspaceFirst
}

/// Knowledge about the apps on this Mac, keyed by bundle ID. All lookups are case-insensitive.
public enum AppCatalog {
    /// Real web browsers. For them the domain decides the category, not the app.
    public static let browserBundleIDs: Set<String> = lowercased([
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "com.google.Chrome",
        "com.google.Chrome.beta",
        "com.google.Chrome.canary",
        "com.dearnode.orbit",
        "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
        "company.thebrowser.Browser", // Arc
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "org.chromium.Chromium",
    ])

    /// Code editors whose window title contains the workspace / folder name.
    public static let editorTitleStyles: [String: EditorTitleStyle] = [
        "com.microsoft.vscode": .workspaceLast,
        "com.microsoft.vscodeinsiders": .workspaceLast,
        "com.todesktop.230313mzl4w4u92": .workspaceLast, // Cursor
        "com.vscodium": .workspaceLast,
        "dev.zed.zed": .workspaceFirst,
        "dev.zed.zed-preview": .workspaceFirst,
    ]

    /// Terminal apps. Their `documentPath` is the working directory.
    public static let terminalBundleIDs: Set<String> = lowercased([
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable",
    ])

    /// Apps whose `documentPath` is a folder rather than a file.
    public static let folderBrowserBundleIDs: Set<String> = lowercased([
        "com.apple.finder",
    ])

    /// Names the editors put into their own window title (removed before reading the workspace).
    static let editorTitleAppNames: Set<String> = lowercased([
        "Visual Studio Code",
        "Visual Studio Code - Insiders",
        "Code",
        "Code - Insiders",
        "Cursor",
        "VSCodium",
        "Zed",
    ])

    /// True for real web browsers (Safari, Chrome, Orbit, Firefox, Arc, Brave, Edge …).
    public static func isBrowser(bundleID: String) -> Bool {
        browserBundleIDs.contains(bundleID.lowercased())
    }

    /// Safari web apps ("com.apple.Safari.WebApp.<UUID>") and Chrome apps ("com.google.Chrome.app.<id>").
    /// They are web contexts with their own (stable) bundle ID.
    public static func isWebApp(bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        return id.hasPrefix("com.apple.safari.webapp.") || id.hasPrefix("com.google.chrome.app.")
    }

    /// Title style if the app is a known code editor.
    public static func editorTitleStyle(bundleID: String) -> EditorTitleStyle? {
        editorTitleStyles[bundleID.lowercased()]
    }

    /// True for terminal apps.
    public static func isTerminal(bundleID: String) -> Bool {
        terminalBundleIDs.contains(bundleID.lowercased())
    }

    /// True for code editors and terminals – apps whose project hint comes from folders.
    public static func isDeveloperTool(bundleID: String) -> Bool {
        editorTitleStyle(bundleID: bundleID) != nil || isTerminal(bundleID: bundleID)
    }

    /// True if the app's `documentPath` points to a folder (terminal cwd, Finder window).
    public static func documentPathIsFolder(bundleID: String) -> Bool {
        isTerminal(bundleID: bundleID) || folderBrowserBundleIDs.contains(bundleID.lowercased())
    }

    private static func lowercased(_ values: [String]) -> Set<String> {
        Set(values.map { $0.lowercased() })
    }
}
