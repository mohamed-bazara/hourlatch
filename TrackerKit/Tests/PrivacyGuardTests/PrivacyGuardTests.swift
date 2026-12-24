import Foundation
import Testing

/// Fails if any source file of the app or the package uses networking APIs.
/// Second line of defense after the build phase `scripts/privacy-check.sh` (which inspects the binary).
@Suite("Privacy guard")
struct PrivacyGuardTests {
    /// Patterns that indicate outgoing network access or remote content.
    static let forbidden: [String] = [
        "URLSession",
        "NSURLConnection",
        "URLRequest",
        "NWConnection",
        "NWPathMonitor",
        "NWListener",
        "import Network",
        "CFSocket",
        "CFStreamCreatePairWithSocket",
        "getaddrinfo",
        "WKWebView",
        "WebKit",
        "SFSafariViewController",
        "Data(contentsOf: URL(string",
        "String(contentsOf: URL(string",
        "openURL",
        "NSWorkspace.shared.open(URL(string: \"http",
        "CloudKit",
        "NSUbiquitous",
        "FileManager.default.url(forUbiquityContainerIdentifier",
        "AsyncImage",
        "NSURLDownload",
        "CFHTTP",
        "CFReadStreamCreateForHTTPRequest",
        "getStreamsToHost",
        "NSNetService",
        "NetService(",
        "NSTask",
        "do shell script",
        "/usr/bin/curl",
        "/usr/bin/nc",
    ]

    /// Regular expressions for patterns a plain substring cannot express.
    static let forbiddenPatterns: [(name: String, regex: String)] = [
        // `import Network`, `import struct Network.NWBrowser`, `@preconcurrency import Network` …
        ("import of Network", #"\bimport\s+(?:(?:struct|class|enum|protocol|typealias|func|var|let)\s+)?Network\b"#),
        // Any `Network.` qualified use (Network.NWEndpoint …).
        ("Network.framework symbol", #"(?<![A-Za-z0-9_])Network\.[A-Z]"#),
        // Launching other programs (curl, nc, osascript …) could reach the network.
        ("Process launch", #"(?<![A-Za-z0-9_.])(?:Foundation\.)?Process\s*\("#),
        // `Data(contentsOf:)`, `String(contentsOf:)`, `NSImage(contentsOf:)` … load remote URLs as well;
        // only allowed when the same line builds a file URL.
        ("contentsOf: initializer", #"(?:\b[A-Z][A-Za-z0-9_]*|\.init)\s*\(\s*contentsOf\s*:"#),
    ]

    /// A `contentsOf:` initializer is fine when the URL is visibly a local file on the same line.
    static let localFileMarkers = ["fileURLWithPath", "filePath:", "isFileURL"]

    static var repoRoot: URL {
        // .../TrackerKit/Tests/PrivacyGuardTests/PrivacyGuardTests.swift → repo root
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func swiftSources() -> [URL] {
        let roots = [
            repoRoot.appendingPathComponent("TrackerKit/Sources"),
            repoRoot.appendingPathComponent("Hourlatch"),
        ]
        var files: [URL] = []
        for root in roots {
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in enumerator where url.pathExtension == "swift" {
                files.append(url)
            }
        }
        return files
    }

    @Test("Source tree is found")
    func sourcesExist() {
        #expect(Self.swiftSources().count > 5)
    }

    @Test("No networking APIs in any source file")
    func noNetworking() throws {
        var violations: [String] = []
        for file in Self.swiftSources() {
            let text = try String(contentsOf: file, encoding: .utf8)
            for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("//") { continue }
                for pattern in Self.forbidden where line.contains(pattern) {
                    violations.append("\(file.lastPathComponent):\(index + 1): \(pattern)")
                }
                for (name, regex) in Self.forbiddenPatterns where String(line).range(of: regex, options: .regularExpression) != nil {
                    if name == "contentsOf: initializer", Self.localFileMarkers.contains(where: { line.contains($0) }) { continue }
                    violations.append("\(file.lastPathComponent):\(index + 1): \(name)")
                }
            }
        }
        #expect(violations.isEmpty, "Forbidden network APIs found:\n\(violations.joined(separator: "\n"))")
    }

    @Test("The patterns catch the known bypasses and spare ordinary code")
    func patternsSelfTest() {
        func flagged(_ line: String) -> Bool {
            Self.forbidden.contains { line.contains($0) }
                || Self.forbiddenPatterns.contains { pattern in
                    guard line.range(of: pattern.regex, options: .regularExpression) != nil else { return false }
                    return !(pattern.name == "contentsOf: initializer" && Self.localFileMarkers.contains { line.contains($0) })
                }
        }
        #expect(flagged("let data = try Data(contentsOf: url)"))
        #expect(flagged("let text = try String(contentsOf: remote, encoding: .utf8)"))
        #expect(flagged("let image = NSImage(contentsOf: url)"))
        #expect(flagged("import struct Network.NWBrowser"))
        #expect(flagged("@preconcurrency import Network"))
        #expect(flagged("let endpoint = Network.NWEndpoint.hostPort(host: h, port: p)"))
        #expect(flagged("AsyncImage(url: avatarURL)"))
        #expect(flagged("let task = Process()"))
        #expect(flagged("let task = Foundation.Process()"))

        #expect(!flagged("labels.append(contentsOf: short)"))
        #expect(!flagged("let data = try Data(contentsOf: URL(fileURLWithPath: path))"))
        #expect(!flagged("static func containsProcess(named name: String) -> Bool {"))
        #expect(!flagged("ProcessInfo.processInfo.environment"))
        #expect(!flagged("let networkVolumes = paths.filter(isRemote)"))
    }

    @Test("No external package dependencies")
    func noDependencies() throws {
        let manifest = try String(
            contentsOf: Self.repoRoot.appendingPathComponent("TrackerKit/Package.swift"),
            encoding: .utf8
        )
        #expect(!manifest.contains(".package("), "Package.swift must not declare external dependencies")
    }
}
