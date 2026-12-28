import XCTest
@testable import MeetingRecorder

final class CallPresenceTests: XCTestCase {
    private func candidate(_ app: String, _ trigger: MeetingCandidate.Trigger) -> MeetingCandidate {
        MeetingCandidate(id: app, appName: app, bundleIdentifier: nil, processIdentifier: nil, trigger: trigger)
    }

    // Feeds the same second several times and returns what began and ended.
    private func run(
        _ presence: inout CallPresence,
        _ app: MeetingCandidate,
        input: Bool,
        output: Bool,
        seconds: Int,
        isRecording: Bool = false
    ) -> [String] {
        var events: [String] = []
        for _ in 0..<seconds {
            let sample = CallPresence.Sample(candidate: app, runningInput: input, runningOutput: output)
            let (began, ended) = presence.update([sample], isRecording: isRecording)
            events += began.map { "+\($0.id)" } + ended.map { "-\($0)" }
        }
        return events
    }

    func testACallBeginsOnceAndEndsAfterTenQuietSeconds() {
        let arc = candidate("arc", .browser)
        var presence = CallPresence()
        XCTAssertEqual(run(&presence, arc, input: true, output: true, seconds: 30), ["+arc"])
        XCTAssertEqual(run(&presence, arc, input: false, output: false, seconds: 9), [])
        XCTAssertEqual(run(&presence, arc, input: false, output: false, seconds: 1), ["-arc"])
    }

    // Leaving the green room for the meeting restarts the microphone. That
    // used to end the call and ask again about one the user had declined.
    func testAShortGapIsStillTheSameCall() {
        let arc = candidate("arc", .browser)
        var presence = CallPresence()
        XCTAssertEqual(run(&presence, arc, input: true, output: true, seconds: 5), ["+arc"])
        XCTAssertEqual(run(&presence, arc, input: false, output: false, seconds: 6), [])
        XCTAssertEqual(run(&presence, arc, input: true, output: true, seconds: 5), [])
    }

    func testWaitingAloneInAMeetingIsStillACall() {
        let arc = candidate("arc", .browser)
        var presence = CallPresence()
        XCTAssertEqual(run(&presence, arc, input: true, output: true, seconds: 5), ["+arc"])
        XCTAssertEqual(run(&presence, arc, input: true, output: false, seconds: 60), [])
    }

    func testAVideoAfterTheCallDoesNotKeepABrowserCallGoing() {
        let arc = candidate("arc", .browser)
        var presence = CallPresence()
        _ = run(&presence, arc, input: true, output: true, seconds: 5)
        XCTAssertEqual(run(&presence, arc, input: false, output: true, seconds: 20), ["-arc"])
    }

    // The microphone can't be told apart while this app uses it too.
    func testWhileRecordingAnySoundFromTheCallAppIsTheCall() {
        let arc = candidate("arc", .browser)
        var presence = CallPresence()
        _ = run(&presence, arc, input: true, output: true, seconds: 5)
        XCTAssertEqual(run(&presence, arc, input: false, output: true, seconds: 60, isRecording: true), [])
        XCTAssertEqual(run(&presence, arc, input: false, output: false, seconds: 10, isRecording: true), ["-arc"])
    }

    func testAVideoNeverStartsACall() {
        let arc = candidate("arc", .browser)
        var presence = CallPresence()
        XCTAssertEqual(run(&presence, arc, input: false, output: true, seconds: 60, isRecording: true), [])
    }
}

final class CalendarMatchTests: XCTestCase {
    private let ten = Date(timeIntervalSince1970: 1_800_000_000)

    private func slot(_ start: Double, _ end: Double, isMeeting: Bool = true) -> CalendarSlot {
        CalendarSlot(start: at(start), end: at(end), isMeeting: isMeeting)
    }

    private func at(_ minutes: Double) -> Date { ten.addingTimeInterval(minutes * 60) }

    func testJoiningEarlyMeansTheNextMeeting() {
        let slots = [slot(0, 30), slot(30, 60)]
        XCTAssertEqual(CalendarMatch.index(startingNear: at(28), in: slots), 1)
        XCTAssertEqual(CalendarMatch.index(startingNear: at(2), in: slots), 0)
        XCTAssertNil(CalendarMatch.index(startingNear: at(-10), in: slots))
        XCTAssertNil(CalendarMatch.index(startingNear: at(61), in: slots))
    }

    // A call at 12:40 isn't about lunch.
    func testABlockOfOnesOwnOnlyNamesACallThatStartsWithIt() {
        let lunch = [slot(0, 60, isMeeting: false)]
        XCTAssertNil(CalendarMatch.index(startingNear: at(40), in: lunch))
        XCTAssertEqual(CalendarMatch.index(startingNear: at(3), in: lunch), 0)
        XCTAssertNil(CalendarMatch.index(overlapping: at(40), at(55), in: lunch))
        XCTAssertEqual(
            CalendarMatch.index(startingNear: at(3), in: lunch + [slot(5, 30)]),
            1,
            "a meeting with other people wins"
        )
    }

    func testAFinishedRecordingTakesTheEventItOverlapsMost() {
        let slots = [slot(0, 30), slot(30, 60)]
        XCTAssertEqual(CalendarMatch.index(overlapping: at(27), at(58), in: slots), 1)
        XCTAssertEqual(CalendarMatch.index(overlapping: at(2), at(45), in: slots), 0)
        XCTAssertNil(CalendarMatch.index(overlapping: at(70), at(80), in: slots))
    }
}
