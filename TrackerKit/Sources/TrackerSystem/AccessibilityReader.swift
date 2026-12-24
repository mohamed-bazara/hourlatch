@preconcurrency import ApplicationServices
import Foundation

/// Result of the cheap, synchronous read of the frontmost app's focused window.
struct FocusedWindowRead: Sendable {
    /// The focused window element (for the slower web-area/profile searches).
    var window: AXElementRef?
    /// `CFHash` of the window element – stable for the window's lifetime.
    var windowHash: Int = 0
    var title: String?
    var documentPath: String?
    var focusedElementIsSecure = false
    /// The app did not answer within the messaging timeout.
    var timedOut = false
}

/// Result of a breadth-first search through a window's element tree.
struct AXSearchResult<Value: Sendable>: Sendable {
    var value: Value
    /// The search stopped because the app did not answer in time.
    var timedOut: Bool
}

/// Read-only Accessibility access. All functions are thread-agnostic; the cheap focused-window
/// read runs on the caller's thread, the tree searches run on `SystemMonitor`'s AX queue.
enum AccessibilityReader {
    /// Per-message timeout so a hanging app can never block us for long.
    static let messagingTimeout: Float = 0.25

    /// Sets the messaging timeout for every AX call made by this process.
    static func configureGlobalTimeout() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), messagingTimeout)
    }

    /// Focused window, its title, document and whether a password field has focus.
    /// With `includeContent == false` (privacy-zone apps) only the window element is looked up.
    static func readFocusedWindow(pid: pid_t, includeContent: Bool) -> FocusedWindowRead {
        var result = FocusedWindowRead()
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)

        let (windowValue, error) = app.copyValue(AXName.focusedWindow)
        if error == .cannotComplete {
            result.timedOut = true
            return result
        }
        if let window = AXValueCast.element(windowValue) {
            result.window = AXElementRef(element: window)
            result.windowHash = Int(bitPattern: CFHash(window))
            if includeContent {
                let (values, windowError) = window.values([AXName.title, AXName.document])
                if windowError == .cannotComplete {
                    result.timedOut = true
                    return result
                }
                result.title = AXValueCast.string(values[0])?.trimmingCharacters(in: .whitespacesAndNewlines)
                if result.title?.isEmpty == true { result.title = nil }
                if let document = AXValueCast.urlString(values[1]) {
                    result.documentPath = WindowPrivacy.documentPath(fromAXDocument: document)
                }
            }
        }
        if includeContent, let focused = app.element(AXName.focusedUIElement) {
            result.focusedElementIsSecure = focused.string(AXName.subrole) == AXName.secureTextFieldSubrole
        }
        return result
    }

    // MARK: Web area URL

    /// Roles whose subtree never contains the page's web area (saves round trips).
    private static let webSearchLeafRoles: Set<String> = [
        "AXButton", "AXMenuButton", "AXPopUpButton", "AXStaticText", "AXImage", "AXRadioButton",
        "AXCheckBox", "AXTextField", "AXTextArea", "AXMenuBar", "AXMenu", "AXTable", "AXOutline",
        "AXList", "AXSlider", "AXIncrementor", "AXComboBox",
    ]

    /// Finds the first (shallowest) `AXWebArea` below `window` and returns its `AXURL`.
    /// Never descends into the web area itself – page content is not read.
    static func webAreaURL(in window: AXUIElement, maxDepth: Int = 8, maxNodes: Int = 400) -> AXSearchResult<String?> {
        var queue: [(element: AXUIElement, depth: Int)] = [(window, 0)]
        var head = 0
        while head < queue.count, head < maxNodes {
            let (element, depth) = queue[head]
            head += 1
            let (roleValue, error) = element.copyValue(AXName.role)
            if error == .cannotComplete { return AXSearchResult(value: nil, timedOut: true) }
            let role = AXValueCast.string(roleValue)
            if role == AXName.webAreaRole {
                let (urlValue, urlError) = element.copyValue(AXName.url)
                let url = AXValueCast.urlString(urlValue)
                return AXSearchResult(value: url == "about:blank" ? nil : url, timedOut: urlError == .cannotComplete)
            }
            guard depth < maxDepth, !webSearchLeafRoles.contains(role ?? "") else { continue }
            let room = maxNodes - queue.count
            guard room > 0 else { continue }
            for child in element.elements(limit: room) {
                queue.append((child, depth + 1))
            }
        }
        return AXSearchResult(value: nil, timedOut: false)
    }

    // MARK: Browser profile

    /// Roles whose subtree holds page content, tab titles or lists – never searched for profiles.
    private static let profileSkipRoles: Set<String> = [
        "AXWebArea", "AXScrollArea", "AXTabGroup", "AXTable", "AXOutline", "AXList", "AXTextArea",
        "AXTextField", "AXComboBox", "AXRadioButton", "AXMenuBar", "AXMenu", "AXBrowser",
    ]
    private static let labelRoles: Set<String> = [
        AXName.buttonRole, AXName.menuButtonRole, AXName.popUpButtonRole, AXName.staticTextRole,
    ]

    /// Short labels (title/description/help, and the value of static texts) of buttons and texts in the
    /// window chrome, toolbar labels first. Content areas (web area, scroll areas, tab strips) are skipped.
    static func chromeLabels(in window: AXUIElement, maxDepth: Int = 6, maxNodes: Int = 300) -> AXSearchResult<[String]> {
        var queue: [(element: AXUIElement, depth: Int, inToolbar: Bool)] = [(window, 0, false)]
        var head = 0
        var toolbarLabels: [String] = []
        var otherLabels: [String] = []
        let attributes = [AXName.role, AXName.title, AXName.description, AXName.help, AXName.value]

        while head < queue.count, head < maxNodes {
            let (element, depth, parentInToolbar) = queue[head]
            head += 1
            let (values, error) = element.values(attributes)
            if error == .cannotComplete { return AXSearchResult(value: toolbarLabels + otherLabels, timedOut: true) }
            let role = AXValueCast.string(values[0]) ?? ""
            let inToolbar = parentInToolbar || role == AXName.toolbarRole

            if labelRoles.contains(role) {
                var texts = [values[1], values[2], values[3]].compactMap { AXValueCast.string($0) }
                if role == AXName.staticTextRole, let value = AXValueCast.string(values[4]) {
                    texts.append(value)
                }
                let short = texts.filter { $0.count <= BrowserProfileMatcher.maxLabelLength }
                if inToolbar { toolbarLabels.append(contentsOf: short) } else { otherLabels.append(contentsOf: short) }
            }

            guard depth < maxDepth, !profileSkipRoles.contains(role), !labelRoles.contains(role) || role == AXName.menuButtonRole else {
                continue
            }
            let room = maxNodes - queue.count
            guard room > 0 else { continue }
            for child in element.elements(limit: room) {
                queue.append((child, depth + 1, inToolbar))
            }
        }
        return AXSearchResult(value: toolbarLabels + otherLabels, timedOut: false)
    }

    // MARK: Other apps' windows (meeting detection)

    /// Titles of an app's windows (at most `limit`). Used only to compute a yes/no meeting flag;
    /// the titles are never stored.
    static func windowTitles(pid: pid_t, limit: Int = 20) -> [String] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        return app.elements(AXName.windows, limit: limit).map { $0.string(AXName.title) ?? "" }
    }
}
