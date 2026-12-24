import Foundation

/// Meeting-app detection rules (best effort). Pure functions, unit-tested.
///
/// `meetingAppActive` is true when any of these holds:
/// - Zoom: its meeting process `CptHost` is running (it only exists during a meeting);
/// - Google Meet: a room URL (meet.google.com/abc-defg-hij) was the active tab within the last 2 minutes;
/// - FaceTime / Microsoft Teams / Slack huddle: while microphone or camera is busy, the app shows a
///   call window (FaceTime: any window; Teams: "Meeting"/"Besprechung"/"Call"/"Anruf" in a window
///   title; Slack: "Huddle" in a window title). Titles are only checked, never stored;
/// - a known meeting app (Zoom, Teams, FaceTime, Slack, Webex, Discord …) is itself recording from
///   the microphone (CoreAudio process list).
/// `SystemSnapshot.isInMeeting` additionally requires microphone or camera to be in use.
enum MeetingDetector {
    static let zoomBundleID = "us.zoom.xos"
    /// Zoom's meeting host process – only runs while a meeting is open.
    static let zoomMeetingProcessName = "CptHost"
    /// How long a Meet room tab keeps counting after it was last seen in front.
    static let meetRoomRecency: TimeInterval = 120

    static let faceTimeBundleID = "com.apple.FaceTime"
    static let teamsBundleIDs: Set<String> = ["com.microsoft.teams2", "com.microsoft.teams"]
    static let slackBundleID = "com.tinyspeck.slackmacgap"

    /// Apps whose windows are checked for a call window.
    static var meetingWindowApps: Set<String> {
        teamsBundleIDs.union([faceTimeBundleID, slackBundleID])
    }

    /// Bundle ID prefixes (lower-cased) of apps that are in a call when they record from the microphone.
    static let meetingAudioClientPrefixes: [String] = [
        "us.zoom.",
        "com.microsoft.teams",
        "com.apple.facetime",
        "com.apple.avconferenced",
        "com.tinyspeck.slackmacgap",
        "com.cisco.webex",
        "cisco-systems.spark",
        "com.webex.",
        "com.hnc.discord",
        "com.skype.",
        "com.logmein.gotomeeting",
        "com.apple.telephonyutilities",
    ]

    /// Signals collected by the 5-second media poll.
    struct Signals: Sendable, Equatable {
        var zoomMeetingRunning = false
        var meetingWindowPresent = false
        var meetingAppUsesMicrophone = false
    }

    /// True for a Google Meet *room* URL (not the landing page).
    static func isGoogleMeetRoomURL(_ urlString: String) -> Bool {
        var string = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if !string.contains("://") { string = "https://" + string }
        guard
            let components = URLComponents(string: string),
            components.host?.lowercased() == "meet.google.com"
        else { return false }
        return components.path
            .split(separator: "/")
            .contains { isMeetRoomCode($0.lowercased()) }
    }

    /// "abc-defg-hij": 3-4-3 lower-case letters.
    static func isMeetRoomCode(_ component: String) -> Bool {
        let parts = component.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 3, parts[1].count == 4, parts[2].count == 3 else { return false }
        return parts.allSatisfy { $0.allSatisfy { $0.isASCII && $0.isLetter && $0.isLowercase } }
    }

    /// Does this window of a meeting-capable app look like a call?
    static func isMeetingWindow(title: String?, bundleID: String) -> Bool {
        if bundleID.caseInsensitiveCompare(faceTimeBundleID) == .orderedSame {
            return true
        }
        guard let title = title?.lowercased(), !title.isEmpty else { return false }
        if teamsBundleIDs.contains(where: { $0.caseInsensitiveCompare(bundleID) == .orderedSame }) {
            return ["meeting", "besprechung", "call", "anruf"].contains { title.contains($0) }
        }
        if bundleID.caseInsensitiveCompare(slackBundleID) == .orderedSame {
            return title.contains("huddle")
        }
        return false
    }

    /// Is this process (recording from the microphone) a meeting app?
    static func isMeetingAudioClient(bundleID: String) -> Bool {
        let lower = bundleID.lowercased()
        return meetingAudioClientPrefixes.contains { lower.hasPrefix($0) }
    }

    /// Combines all signals into `SystemSnapshot.meetingAppActive`.
    static func isMeetingAppActive(signals: Signals, lastMeetRoomSeen: Date?, now: Date) -> Bool {
        if signals.zoomMeetingRunning || signals.meetingWindowPresent || signals.meetingAppUsesMicrophone {
            return true
        }
        guard let lastMeetRoomSeen else { return false }
        let age = now.timeIntervalSince(lastMeetRoomSeen)
        return age >= -1 && age <= meetRoomRecency
    }
}
