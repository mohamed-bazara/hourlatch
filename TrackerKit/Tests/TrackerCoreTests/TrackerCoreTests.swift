import Foundation
import Testing
@testable import TrackerCore

@Suite("TrackerCore")
struct TrackerCoreTests {
    @Test("Privacy zones match apps, web apps and subdomains – not look-alikes")
    func privacyZones() {
        let zones = PrivacyZones.defaults
        #expect(zones.containsApp(bundleID: "com.apple.Passwords", appName: "Passwörter"))
        #expect(zones.containsApp(bundleID: "com.apple.Safari.WebApp.UNKNOWN", appName: "Finom"))
        #expect(zones.containsHost("sparkasse.de"))
        #expect(zones.containsHost("banking.sparkasse.de"))
        #expect(!zones.containsHost("notdkb.de"))
        #expect(!zones.containsHost("dkb.de.example.com"))
        #expect(!zones.containsHost("youtube.com"))
        #expect(PrivacyZones.host(of: "https://www.Sparkasse.de/login?x=1") == "sparkasse.de")
    }

    @Test("Regional Sparkasse domains, Haspa and password-manager pages are privacy zones")
    func privacyZoneKeywordsAndPasswordPages() {
        let zones = PrivacyZones.defaults
        for host in [
            "sparkasse-musterstadt.de", "www.berliner-sparkasse.de", "sparkasse-koelnbonn.de", "banking.kreissparkasse-koeln.de",
            "haspa.de", "ksk-tuebingen.de", "spk-nordhessen.de", "meine-sparkasse.de",
        ] {
            #expect(zones.containsHost(host), "\(host)")
        }
        // Short keywords only match a whole host part.
        #expect(!zones.containsHost("taskboard.com"))
        #expect(!zones.containsHost("spkt.io"))

        #expect(zones.containsHost(PrivacyZones.host(of: "https://passwords.google.com/?pli=1")))
        #expect(zones.containsHost(PrivacyZones.host(of: "chrome://password-manager/passwords")))
        #expect(zones.containsHost(PrivacyZones.host(of: "chrome://settings/passwords")))
        #expect(!zones.containsHost(PrivacyZones.host(of: "chrome://newtab/")))
    }

    @Test("Stored privacy zones get new default entries once; removed entries stay removed")
    func privacyZoneMigration() throws {
        // Settings saved before revisions existed: no keywords, no revision, no password pages.
        let legacy = #"{"privacyZones": {"bundleIDs": ["com.apple.Passwords"], "appNames": [], "domains": ["sparkasse.de", "meinebank.de"]}}"#
        let migrated = TrackerSettings.decodeMerged(from: Data(legacy.utf8))
        #expect(migrated.privacyZones.domains.contains("meinebank.de"))
        #expect(migrated.privacyZones.domains.contains("passwords.google.com"))
        #expect(migrated.privacyZones.domains.contains("chrome://password-manager"))
        #expect(migrated.privacyZones.domainKeywords == PrivacyZones.defaults.domainKeywords)
        #expect(migrated.privacyZones.containsHost("sparkasse-musterstadt.de"))
        #expect(migrated.privacyZonesRevision == PrivacyZones.defaultsRevision)

        // The user removes an entry afterwards: saved with the current revision, it is not added again.
        var edited = migrated
        edited.privacyZones.domains.removeAll { $0 == "passwords.google.com" }
        let reloaded = TrackerSettings.decodeMerged(from: try edited.encoded())
        #expect(!reloaded.privacyZones.domains.contains("passwords.google.com"))
        #expect(reloaded == edited)

        // Fresh settings already hold every default.
        #expect(TrackerSettings().privacyZones == PrivacyZones.defaults)
    }

    @Test("Screen capture is blocked for privacy zones, password fields and secure input")
    func contentPolicy() {
        let settings = TrackerSettings()
        let normal = WindowSnapshot(bundleID: "com.microsoft.VSCode", appName: "Code", pid: 1, windowTitle: "a.swift — client")
        let system = SystemSnapshot()
        #expect(ContentAccessPolicy.mayCaptureScreen(window: normal, system: system, settings: settings))

        var bank = normal
        bank.bundleID = "com.apple.Safari"
        bank.url = "https://www.sparkasse.de/de/home.html"
        #expect(!ContentAccessPolicy.mayCaptureScreen(window: bank, system: system, settings: settings))
        #expect(!ContentAccessPolicy.mayReadDetails(window: bank, settings: settings))

        var password = normal
        password.focusedElementIsSecure = true
        #expect(!ContentAccessPolicy.mayCaptureScreen(window: password, system: system, settings: settings))

        var secure = system
        secure.secureInputActive = true
        #expect(!ContentAccessPolicy.mayCaptureScreen(window: normal, system: secure, settings: settings))

        // Fail closed: withheld or still pending browser content is never read.
        var withheld = normal
        withheld.contentWithheld = true
        #expect(!ContentAccessPolicy.mayReadDetails(window: withheld, settings: settings))
        #expect(!ContentAccessPolicy.mayCaptureScreen(window: withheld, system: system, settings: settings))
        var pending = normal
        pending.contentPending = true
        #expect(!ContentAccessPolicy.mayReadDetails(window: pending, settings: settings))
        #expect(!ContentAccessPolicy.mayCaptureScreen(window: pending, system: system, settings: settings))
    }

    @Test("Settings decode merges missing keys with defaults")
    func settingsMerge() throws {
        let partial = #"{"distractionThreshold": 90, "unknownKey": true}"#.data(using: .utf8)!
        let settings = TrackerSettings.decodeMerged(from: partial)
        #expect(settings.distractionThreshold == 90)
        #expect(settings.idleAwayThreshold == 180)
        // Settings saved before the menu bar option existed show the work time (default on).
        #expect(settings.showWorkTimeInMenuBar)

        var changed = TrackerSettings()
        changed.projectRoots = ["~/Documents/Agency"]
        let roundTrip = TrackerSettings.decodeMerged(from: try changed.encoded())
        #expect(roundTrip == changed)
    }

    @Test("The old AI delay default of 20 s is raised to 30 s once; a chosen value stays")
    func llmDelayMigration() throws {
        #expect(TrackerSettings().llmMinContextDuration == 30)
        let old = TrackerSettings.decodeMerged(from: Data(#"{"llmMinContextDuration": 20}"#.utf8))
        #expect(old.llmMinContextDuration == 30)
        #expect(old.settingsRevision == TrackerSettings.currentSettingsRevision)
        let chosen = TrackerSettings.decodeMerged(from: Data(#"{"llmMinContextDuration": 45}"#.utf8))
        #expect(chosen.llmMinContextDuration == 45)

        // After the migration the user sets 20 s again: it stays.
        var edited = old
        edited.llmMinContextDuration = 20
        #expect(TrackerSettings.decodeMerged(from: try edited.encoded()).llmMinContextDuration == 20)
    }

    @Test("Meeting needs a meeting app and an active device")
    func meeting() {
        #expect(!SystemSnapshot(microphoneInUse: true).isInMeeting)
        #expect(SystemSnapshot(microphoneInUse: true, meetingAppActive: true).isInMeeting)
    }
}
