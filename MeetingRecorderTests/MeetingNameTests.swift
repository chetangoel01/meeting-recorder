import XCTest
@testable import MeetingRecorder

final class MeetingNameTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private let locale = Locale(identifier: "en_US")
    // December 23, 2026, 2:12 PM in New York.
    private let afternoon = Date(timeIntervalSince1970: 1_798_053_120)

    private func call(_ app: String, event: String? = nil, trigger: MeetingCandidate.Trigger = .nativeApp) -> MeetingCandidate {
        MeetingCandidate(
            id: "native:\(app)",
            appName: app,
            bundleIdentifier: nil,
            processIdentifier: nil,
            trigger: trigger,
            event: event.map { MatchedCalendarEvent(title: $0, attendees: [], calendarName: nil) }
        )
    }

    private func label(_ candidate: MeetingCandidate, now: Date? = nil) -> String {
        RecordingSession(candidate: candidate, startedAt: afternoon)
            .label(now: now ?? afternoon, calendar: calendar, locale: locale)
            // Foundation puts a narrow no-break space before AM and PM.
            .replacingOccurrences(of: "\u{202F}", with: " ")
    }

    func testACallIsCalledWhatTheCalendarCallsIt() {
        XCTAssertEqual(call("Arc", event: "Weekly Product Sync", trigger: .browser).name, "Weekly Product Sync")
        XCTAssertEqual(call("Arc", trigger: .browser).name, "Arc Call")
        XCTAssertEqual(call("Microsoft Teams").name, "Microsoft Teams Call")
        XCTAssertEqual(MeetingCandidate.manual.name, "Recording")
    }

    func testOnlyNamesThatCouldBeAnyCallGetTheTime() {
        XCTAssertEqual(label(call("Zoom")), "Zoom Call, 2:12 PM")
        XCTAssertEqual(label(call("Zoom", event: "Standup")), "Standup")
        XCTAssertEqual(label(.manual), "Recording, 2:12 PM")
        let nextDay = label(call("Zoom"), now: afternoon.addingTimeInterval(24 * 3600))
        XCTAssertTrue(nextDay.hasPrefix("Zoom Call, Dec 23"), nextDay)
        XCTAssertTrue(nextDay.hasSuffix("2:12 PM"), nextDay)
    }

    func testImportsKeepTheirFileName() {
        let imported = MeetingCandidate(
            id: "import:audio",
            appName: "Imported recording",
            bundleIdentifier: nil,
            processIdentifier: nil,
            trigger: .manual,
            fileName: "Board call October"
        )
        XCTAssertEqual(label(imported), "Board call October")
    }

    // Version 0.7 kept the event's title where the app's name is now.
    func testCalendarMeetingsFromVersion07KeepTheirTitle() throws {
        let saved = Data("""
        {"candidate": {"id": "calendar:1", "appName": "Design review", "trigger": "calendar"}, "startedAt": 0}
        """.utf8)
        let session = try JSONDecoder().decode(RecordingSession.self, from: saved)
        XCTAssertEqual(session.label(), "Design review")
        XCTAssertNil(session.candidate.event)
    }
}
