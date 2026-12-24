import Foundation
import Testing
@testable import TrackerSystem

@Suite("Meeting detection")
struct MeetingDetectorTests {
    @Test("Google Meet room URLs", arguments: [
        "https://meet.google.com/abc-defg-hij",
        "https://meet.google.com/abc-defg-hij?authuser=1&pli=1",
        "https://meet.google.com/_meet/abc-defg-hij?hs=193",
        "meet.google.com/xyz-abcd-uvw",
        "https://MEET.google.com/abc-defg-hij",
    ])
    func meetRooms(url: String) {
        #expect(MeetingDetector.isGoogleMeetRoomURL(url))
    }

    @Test("Not a Meet room", arguments: [
        "https://meet.google.com/",
        "https://meet.google.com/landing?authuser=0",
        "https://meet.google.com/new",
        "https://meet.google.com.evil.example/abc-defg-hij",
        "https://www.google.com/abc-defg-hij",
        "https://meet.google.com/abc-defg-hi1",
        "https://meet.google.com/abcd-efg-hij",
        "",
    ])
    func notMeetRooms(url: String) {
        #expect(!MeetingDetector.isGoogleMeetRoomURL(url))
    }

    @Test("Meeting windows of FaceTime, Teams and Slack")
    func windows() {
        #expect(MeetingDetector.isMeetingWindow(title: "FaceTime", bundleID: "com.apple.FaceTime"))
        #expect(MeetingDetector.isMeetingWindow(title: "Besprechung mit Agency | Microsoft Teams", bundleID: "com.microsoft.teams2"))
        #expect(MeetingDetector.isMeetingWindow(title: "Call with Anna", bundleID: "com.microsoft.teams2"))
        #expect(!MeetingDetector.isMeetingWindow(title: "Chat | Microsoft Teams", bundleID: "com.microsoft.teams2"))
        #expect(MeetingDetector.isMeetingWindow(title: "Huddle: #general", bundleID: "com.tinyspeck.slackmacgap"))
        #expect(!MeetingDetector.isMeetingWindow(title: "general (Channel) - Agency - Slack", bundleID: "com.tinyspeck.slackmacgap"))
        #expect(!MeetingDetector.isMeetingWindow(title: nil, bundleID: "com.tinyspeck.slackmacgap"))
        #expect(!MeetingDetector.isMeetingWindow(title: "Meeting", bundleID: "com.apple.Notes"))
    }

    @Test("Meeting apps recording from the microphone")
    func audioClients() {
        #expect(MeetingDetector.isMeetingAudioClient(bundleID: "us.zoom.xos"))
        #expect(MeetingDetector.isMeetingAudioClient(bundleID: "com.microsoft.teams2"))
        #expect(MeetingDetector.isMeetingAudioClient(bundleID: "com.apple.FaceTime"))
        #expect(!MeetingDetector.isMeetingAudioClient(bundleID: "com.google.Chrome.helper"))
        #expect(!MeetingDetector.isMeetingAudioClient(bundleID: "com.goodsnooze.MacWhisper"))
    }

    @Test("Signals combine with a 2-minute Meet recency window")
    func aggregation() {
        let now = Date()
        let none = MeetingDetector.Signals()
        #expect(!MeetingDetector.isMeetingAppActive(signals: none, lastMeetRoomSeen: nil, now: now))
        #expect(MeetingDetector.isMeetingAppActive(signals: none, lastMeetRoomSeen: now.addingTimeInterval(-119), now: now))
        #expect(!MeetingDetector.isMeetingAppActive(signals: none, lastMeetRoomSeen: now.addingTimeInterval(-121), now: now))
        #expect(MeetingDetector.isMeetingAppActive(signals: .init(zoomMeetingRunning: true), lastMeetRoomSeen: nil, now: now))
        #expect(MeetingDetector.isMeetingAppActive(signals: .init(meetingWindowPresent: true), lastMeetRoomSeen: nil, now: now))
        #expect(MeetingDetector.isMeetingAppActive(signals: .init(meetingAppUsesMicrophone: true), lastMeetRoomSeen: nil, now: now))
    }
}
