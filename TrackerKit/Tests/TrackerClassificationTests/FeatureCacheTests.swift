import Foundation
import Testing
import TrackerCore
@testable import TrackerClassification

@Suite("FeatureCache")
struct FeatureCacheTests {
    private static func window(_ title: String, path: String? = nil, url: String? = nil, profile: String? = nil) -> WindowSnapshot {
        WindowSnapshot(bundleID: Fixture.Bundle.vsCode, appName: "Code", pid: 1, windowTitle: title, documentPath: path, url: url, browserProfile: profile)
    }

    @Test("A repeated window is served from the cache")
    func hit() {
        var cache = FeatureCache(capacity: 4)
        var calls = 0
        let extractor = Fixture.extractor(gitRepositories: ["/Users/test/dev/acme"])
        let extract: (WindowSnapshot) -> ContextFeatures = { calls += 1; return extractor.features(for: $0) }
        let window = Self.window("main.swift — acme", path: "/Users/test/dev/acme/Sources/main.swift")

        let first = cache.features(for: window, extract: extract)
        let second = cache.features(for: window, extract: extract)
        #expect(first == second)
        #expect(first.projectHint != nil)
        #expect(calls == 1)
        #expect(cache.count == 1)
    }

    @Test("Every field the extractor reads is part of the key")
    func keyFields() {
        var cache = FeatureCache(capacity: 16)
        var calls = 0
        let extract: (WindowSnapshot) -> ContextFeatures = { calls += 1; return ContextFeatures(bundleID: $0.bundleID, appName: $0.appName) }
        let base = Self.window("a")
        var variants = [base]
        variants.append(Self.window("b"))
        variants.append(Self.window("a", path: "/x"))
        variants.append(Self.window("a", url: "https://example.com"))
        variants.append(Self.window("a", profile: "Agency"))
        var privateWindow = base
        privateWindow.isPrivateWindow = true
        variants.append(privateWindow)
        var tab = base
        tab.tabTitle = "Tab"
        variants.append(tab)
        var otherApp = base
        otherApp.bundleID = "com.apple.Terminal"
        variants.append(otherApp)

        for window in variants { _ = cache.features(for: window, extract: extract) }
        #expect(calls == variants.count)

        // Fields the extractor ignores (pid, password focus, pending flag) do not create new entries.
        var ignored = base
        ignored.pid = 99
        ignored.focusedElementIsSecure = true
        ignored.contentPending = true
        _ = cache.features(for: ignored, extract: extract)
        #expect(calls == variants.count)
    }

    @Test("The least recently used entry is evicted at capacity")
    func eviction() {
        var cache = FeatureCache(capacity: 2)
        var extracted: [String] = []
        let extract: (WindowSnapshot) -> ContextFeatures = {
            extracted.append($0.windowTitle ?? "")
            return ContextFeatures(bundleID: $0.bundleID, appName: $0.appName, normalizedTitle: $0.windowTitle)
        }
        _ = cache.features(for: Self.window("a"), extract: extract)
        _ = cache.features(for: Self.window("b"), extract: extract)
        _ = cache.features(for: Self.window("a"), extract: extract)   // a is now newer than b
        _ = cache.features(for: Self.window("c"), extract: extract)   // evicts b
        #expect(cache.count == 2)
        _ = cache.features(for: Self.window("a"), extract: extract)   // still cached
        _ = cache.features(for: Self.window("b"), extract: extract)   // extracted again
        #expect(extracted == ["a", "b", "c", "b"])

        cache.removeAll()
        #expect(cache.count == 0)
        #expect(FeatureCache(capacity: 0).capacity == 1)
    }
}
