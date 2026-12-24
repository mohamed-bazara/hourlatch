import AppKit
import Foundation

/// What a browser reported about its active tab.
struct BrowserTabInfo: Sendable, Equatable {
    var url: String?
    var title: String?
    /// Chrome incognito window. Safari offers no scripting property for private windows.
    var isPrivate: Bool
}

/// Outcome of one AppleScript query.
enum BrowserScriptOutcome: Sendable, Equatable {
    case tab(BrowserTabInfo)
    /// The browser answered but has no (browser) window in front.
    case noWindow
    /// Automation is not allowed (or not decided yet) – skipped silently.
    case notPermitted(PermissionStatus)
    /// Not running or no longer frontmost – no Apple Event was sent.
    case skipped
    /// The script failed (timeout, unexpected window type …).
    case failed
}

/// Reads URL and title of the active Safari/Chrome tab via AppleScript.
///
/// Every script is compiled once per browser and executed on one dedicated serial background
/// queue – never on the main thread. A script only runs when the browser is running *and*
/// frontmost, and when the Automation permission is already granted (checked without prompting),
/// so this can neither launch a browser nor trigger a consent dialog.
final class BrowserScriptReader: @unchecked Sendable {
    /// How long a negative permission check result is reused.
    static let permissionCacheDuration: TimeInterval = 30

    private let queue = DispatchQueue(label: "Hourlatch.TrackerSystem.applescript", qos: .utility)
    // Confined to `queue`.
    private var compiled: [String: NSAppleScript] = [:]
    private var permissions: [String: (status: PermissionStatus, checkedAt: Date)] = [:]

    /// Queries the active tab of `bundleID` (process `pid`).
    func fetch(bundleID: String, pid: pid_t) async -> BrowserScriptOutcome {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.fetchOnQueue(bundleID: bundleID, pid: pid))
            }
        }
    }

    private func fetchOnQueue(bundleID: String, pid: pid_t) -> BrowserScriptOutcome {
        guard let source = Self.scriptSource(for: bundleID) else { return .failed }
        guard
            let app = NSRunningApplication(processIdentifier: pid),
            !app.isTerminated,
            app.bundleIdentifier == bundleID
        else { return .skipped }

        let permission = permissionStatus(for: bundleID)
        guard permission == .granted else { return .notPermitted(permission) }
        // Only the frontmost browser is ever asked.
        guard app.isActive else { return .skipped }

        guard let script = compiledScript(bundleID: bundleID, source: source) else { return .failed }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error {
            let code = (error[NSAppleScript.errorNumber] as? Int) ?? 0
            if code == Int(errAEEventNotPermitted) {
                permissions[bundleID] = (.denied, Date())
                return .notPermitted(.denied)
            }
            return .failed
        }
        return Self.parse(result)
    }

    /// "Granted" is re-checked before every run (so a reset permission can never lead to a consent
    /// dialog); "denied"/"not determined" are reused for a while so a refused browser costs nothing.
    private func permissionStatus(for bundleID: String) -> PermissionStatus {
        if let cached = permissions[bundleID],
           Date().timeIntervalSince(cached.checkedAt) < Self.permissionCacheDuration,
           cached.status == .denied || cached.status == .notDetermined || cached.status == .restricted {
            return cached.status
        }
        let status = AutomationPermission.status(bundleID: bundleID, askUserIfNeeded: false)
        permissions[bundleID] = (status, Date())
        return status
    }

    private func compiledScript(bundleID: String, source: String) -> NSAppleScript? {
        if let script = compiled[bundleID] { return script }
        guard let script = NSAppleScript(source: source) else { return nil }
        var error: NSDictionary?
        guard script.compileAndReturnError(&error) else { return nil }
        compiled[bundleID] = script
        return script
    }

    // MARK: Scripts (pure)

    /// AppleScript source for a supported browser, nil otherwise. Each script re-checks that the
    /// browser is running (`is running` sends no event and cannot launch the app) and uses a short
    /// Apple Event timeout so a hanging browser cannot block the queue.
    static func scriptSource(for bundleID: String) -> String? {
        switch bundleID {
        case BrowserCatalog.safari:
            return """
            if application id "com.apple.Safari" is running then
                with timeout of 2 seconds
                    tell application id "com.apple.Safari"
                        try
                            set t to current tab of front window
                            set u to URL of t
                            set n to name of t
                            if u is missing value then set u to ""
                            if n is missing value then set n to ""
                            return {u, n}
                        end try
                    end tell
                end timeout
            end if
            return {}
            """
        case BrowserCatalog.chrome:
            return """
            if application id "com.google.Chrome" is running then
                with timeout of 2 seconds
                    tell application id "com.google.Chrome"
                        try
                            set w to front window
                            set t to active tab of w
                            set u to URL of t
                            set n to title of t
                            set m to mode of w
                            if u is missing value then set u to ""
                            if n is missing value then set n to ""
                            return {u, n, m}
                        end try
                    end tell
                end timeout
            end if
            return {}
            """
        default:
            return nil
        }
    }

    /// Parses the list returned by the scripts: {url, title[, mode]}.
    static func parse(_ descriptor: NSAppleEventDescriptor) -> BrowserScriptOutcome {
        guard descriptor.numberOfItems >= 2 else { return .noWindow }
        func item(_ index: Int) -> String? {
            guard index <= descriptor.numberOfItems,
                  let string = descriptor.atIndex(index)?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !string.isEmpty
            else { return nil }
            return string
        }
        let url = item(1)
        let title = item(2)
        let mode = item(3)
        guard url != nil || title != nil else { return .noWindow }
        return .tab(BrowserTabInfo(url: url, title: title, isPrivate: mode?.lowercased() == "incognito"))
    }

    /// Decides which window title a script result belongs to. The result is tagged with the title
    /// that was on screen when it was requested – unless the browser reports a clearly different tab
    /// title (the user switched tabs in between); then it is tagged with the browser's own title.
    static func titleKey(requestedTitle: String?, reportedTitle: String?) -> String? {
        guard let requested = requestedTitle, let reported = reportedTitle else { return requestedTitle }
        let a = requested.lowercased()
        let b = reported.lowercased()
        if a == b || a.contains(b) || b.contains(a) { return requestedTitle }
        return reportedTitle
    }
}
