import Foundation

/// Window-title helpers: normalization, e-mail detection and editor workspace names.
/// Works on titles in RAM only; nothing here stores or logs a title.
enum TitleParser {
    static let maxTitleLength = 200

    /// Browser names that appear as a title suffix even though the app name differs ("Firefox" → "Mozilla Firefox").
    static let browserTitleNames = ["Google Chrome", "Mozilla Firefox", "Microsoft Edge", "Microsoft\u{200B} Edge", "Chromium"]
    static let titleSeparators = [" - ", " — ", " – "]
    /// macOS "edited" suffixes of document windows.
    static let editedSuffixes = [" — Edited", " — Bearbeitet", " – Bearbeitet", " - Edited", " - Bearbeitet"]
    /// Single characters editors and CLIs put in front of a title (dirty marker, spinners).
    static let leadingMarkers: Set<Character> = ["●", "•", "·", "◦", "*", "✳", "✶", "✻", "✽", "✢", "✱", "✲", "✴", "⏺", "○", "◉"]

    // MARK: Normalized title

    /// Title with unread counters, app/browser suffixes and dirty markers removed, whitespace collapsed, ≤ 200 chars.
    static func normalize(_ raw: String?, appName: String) -> String? {
        guard let raw else { return nil }
        var title = collapseWhitespace(raw)
        title = stripLeadingMarkers(title)
        title = removeUnreadCounters(title)
        for _ in 0..<3 {
            let before = title
            title = stripAppSuffix(title, appName: appName)
            title = stripEditedSuffix(title)
            title = stripLeadingMarkers(title)
            title = stripTrailingDirtyMarker(title)
            if title == before { break }
        }
        title = collapseWhitespace(title)
        guard !title.isEmpty else { return nil }
        return String(title.prefix(maxTitleLength)).trimmingCharacters(in: .whitespaces)
    }

    /// Replaces any run of whitespace (incl. newlines, NBSP) by one space and trims.
    static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Removes spinner glyphs, Braille spinner frames and dirty markers at the start.
    static func stripLeadingMarkers(_ text: String) -> String {
        var result = Substring(text)
        while let first = result.first, isLeadingMarker(first) || first.isWhitespace {
            result = result.dropFirst()
        }
        return String(result)
    }

    private static func isLeadingMarker(_ character: Character) -> Bool {
        if leadingMarkers.contains(character) { return true }
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else { return false }
        // Braille patterns (CLI spinners) and Dingbats.
        return (0x2800...0x28FF).contains(scalar.value) || (0x2700...0x27BF).contains(scalar.value)
    }

    /// Removes standalone unread counters like "(3)" or "(99+)" – at most three digits, so "(2026)" stays.
    static func removeUnreadCounters(_ text: String) -> String {
        let tokens = text.split(separator: " ", omittingEmptySubsequences: true)
        let kept = tokens.filter { !isUnreadCounter($0) }
        return kept.count == tokens.count ? text : kept.joined(separator: " ")
    }

    private static func isUnreadCounter(_ token: Substring) -> Bool {
        guard token.count >= 3, token.first == "(", token.last == ")" else { return false }
        var inner = token.dropFirst().dropLast()
        if inner.last == "+" { inner = inner.dropLast() }
        return !inner.isEmpty && inner.count <= 3 && inner.allSatisfy(\.isASCIIDigit)
    }

    /// Removes " - Google Chrome", " — Mozilla Firefox", " - <App name>" (optionally followed by a profile name).
    static func stripAppSuffix(_ text: String, appName: String) -> String {
        let trimmedAppName = appName.trimmingCharacters(in: .whitespaces)
        var names = browserTitleNames
        if !trimmedAppName.isEmpty { names.append(trimmedAppName) }
        if trimmedAppName.lowercased().hasPrefix("brave") { names.append("Brave") }

        for name in names {
            for separator in titleSeparators {
                let marker = separator + name
                guard let range = text.range(of: marker, options: [.caseInsensitive, .backwards]),
                      range.lowerBound > text.startIndex
                else { continue }
                let rest = text[range.upperBound...]
                if rest.isEmpty || isProfileTail(rest) {
                    return String(text[..<range.lowerBound])
                }
            }
        }
        return text
    }

    /// " - Alex" after a browser name: a short single profile component.
    private static func isProfileTail(_ rest: Substring) -> Bool {
        guard rest.count <= 40 else { return false }
        for separator in titleSeparators where rest.hasPrefix(separator) {
            let tail = rest.dropFirst(separator.count)
            return !tail.isEmpty && !titleSeparators.contains { tail.contains($0) }
        }
        return false
    }

    static func stripEditedSuffix(_ text: String) -> String {
        for suffix in editedSuffixes where text.lowercased().hasSuffix(suffix.lowercased()) {
            return String(text.dropLast(suffix.count))
        }
        return text
    }

    static func stripTrailingDirtyMarker(_ text: String) -> String {
        var result = Substring(text)
        while let last = result.last, last == "●" || last == "•" || last.isWhitespace {
            result = result.dropLast()
        }
        return String(result)
    }

    // MARK: E-mail

    /// First e-mail address in the text, lowercased (e.g. the Gmail account in "Inbox - name@gmail.com - Gmail").
    static func firstEmail(in text: String) -> String? {
        guard text.contains("@") else { return nil }
        let characters = Array(text)
        for (index, character) in characters.enumerated() where character == "@" {
            var start = index
            while start > 0, isLocalPartCharacter(characters[start - 1]) { start -= 1 }
            var end = index + 1
            while end < characters.count, isDomainCharacter(characters[end]) { end += 1 }

            var local = String(characters[start..<index])
            var domain = String(characters[(index + 1)..<end])
            while local.hasPrefix(".") { local.removeFirst() }
            while let last = domain.last, last == "." || last == "-" { domain.removeLast() }
            if isValid(local: local, domain: domain) {
                return "\(local)@\(domain)".lowercased()
            }
        }
        return nil
    }

    private static func isLocalPartCharacter(_ character: Character) -> Bool {
        guard character.isASCII else { return false }
        return character.isLetter || character.isNumber || "._%+-".contains(character)
    }

    private static func isDomainCharacter(_ character: Character) -> Bool {
        guard character.isASCII else { return false }
        return character.isLetter || character.isNumber || character == "." || character == "-"
    }

    private static func isValid(local: String, domain: String) -> Bool {
        guard !local.isEmpty, local.count <= 64, !domain.contains("..") else { return false }
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }), let tld = labels.last else { return false }
        return tld.count >= 2 && tld.allSatisfy(\.isLetter)
    }

    // MARK: Editor workspace

    /// Window titles an editor shows when no folder is open.
    static let genericEditorTitles: Set<String> = [
        "welcome", "willkommen", "get started", "erste schritte", "settings", "einstellungen",
        "keyboard shortcuts", "tastenkombinationen", "release notes", "versionshinweise",
        "extension development host", "new window", "neues fenster", "cursor settings", "untitled", "unbenannt",
    ]

    /// File extensions that mark a single title component as a loose file rather than a folder.
    static let looseFileExtensions: Set<String> = [
        "swift", "js", "mjs", "cjs", "ts", "tsx", "jsx", "py", "rb", "go", "rs", "java", "kt", "c", "h", "cc",
        "cpp", "hpp", "m", "mm", "cs", "php", "sh", "zsh", "md", "mdx", "txt", "json", "jsonc", "yml", "yaml",
        "toml", "xml", "plist", "html", "htm", "css", "scss", "sass", "less", "vue", "svelte", "sql", "env",
        "lock", "csv", "log", "ini", "conf", "gradle", "dart", "lua", "r", "ipynb",
    ]

    /// Workspace / folder name from a code editor title, e.g. "● main.swift — acme [SSH: box]" → "acme".
    static func editorWorkspace(fromTitle raw: String, appName: String, style: EditorTitleStyle) -> String? {
        var title = collapseWhitespace(raw)
        title = stripLeadingBracketPrefix(title)
        title = stripLeadingMarkers(title)

        var parts = splitTitle(title, separator: " — ")
        if parts.count == 1, title.contains(" - ") {
            let alternative = splitTitle(title, separator: " - ")
            if let last = alternative.last, isEditorAppName(last, appName: appName) { parts = alternative }
        }
        parts.removeAll { isEditorAppName($0, appName: appName) }
        guard let candidate = (style == .workspaceLast ? parts.last : parts.first) else { return nil }

        let name = cleanWorkspaceName(candidate)
        guard !name.isEmpty, !isGenericEditorTitle(name) else { return nil }
        if parts.count == 1, looksLikeLooseFile(name) { return nil }
        return name
    }

    private static func splitTitle(_ title: String, separator: String) -> [String] {
        title.components(separatedBy: separator)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func isEditorAppName(_ component: String, appName: String) -> Bool {
        let lower = component.lowercased()
        return AppCatalog.editorTitleAppNames.contains(lower) || lower == appName.lowercased()
    }

    /// "[Extension Development Host] main.swift — acme" → "main.swift — acme".
    private static func stripLeadingBracketPrefix(_ title: String) -> String {
        guard title.hasPrefix("["), let close = title.firstIndex(of: "]") else { return title }
        return title[title.index(after: close)...].trimmingCharacters(in: .whitespaces)
    }

    /// Removes remote suffixes ("[SSH: host]"), "(Workspace)" and dirty markers.
    static func cleanWorkspaceName(_ raw: String) -> String {
        var name = stripLeadingMarkers(raw).trimmingCharacters(in: .whitespaces)
        var changed = true
        while changed {
            changed = false
            if name.hasSuffix("]"), let open = name.range(of: " [", options: .backwards) {
                name = String(name[..<open.lowerBound]).trimmingCharacters(in: .whitespaces)
                changed = true
            }
            for suffix in [" (Workspace)", " (Arbeitsbereich)"] where name.lowercased().hasSuffix(suffix.lowercased()) {
                name = String(name.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
                changed = true
            }
            let stripped = stripTrailingDirtyMarker(name)
            if stripped != name { name = stripped; changed = true }
        }
        return name
    }

    private static func isGenericEditorTitle(_ name: String) -> Bool {
        let lower = name.lowercased()
        if genericEditorTitles.contains(lower) { return true }
        return ["untitled-", "unbenannt-", "extension:", "erweiterung:"].contains { lower.hasPrefix($0) }
    }

    private static func looksLikeLooseFile(_ name: String) -> Bool {
        guard !name.contains(" "), let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        let fileExtension = name[name.index(after: dot)...].lowercased()
        return looseFileExtensions.contains(fileExtension)
    }
}
