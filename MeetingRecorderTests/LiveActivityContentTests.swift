import XCTest
@testable import MeetingRecorder

final class LiveActivityContentTests: XCTestCase {
    private let call = MeetingCandidate(
        id: "browser:arc",
        appName: "Arc",
        bundleIdentifier: nil,
        processIdentifier: nil,
        trigger: .browser,
        event: MatchedCalendarEvent(title: "Weekly Product Sync", attendees: [], calendarName: nil)
    )
    private lazy var session = RecordingSession(candidate: call, startedAt: Date(timeIntervalSince1970: 1_000))

    func testNothingShowsWithoutALiveMoment() {
        XCTAssertNil(MeetingActivityContent(nil))
    }

    func testTheQuestionNamesTheMeeting() throws {
        let state = try XCTUnwrap(MeetingActivityContent(.question(call)))
        XCTAssertEqual(state.stage, .question)
        XCTAssertEqual(state.title, "Weekly Product Sync")
        XCTAssertEqual(state.detail, "Record this meeting?")
        XCTAssertTrue(state.fromBrowser)
    }

    func testRecordingCarriesItsStartSoTheSystemRunsTheTimer() throws {
        let state = try XCTUnwrap(MeetingActivityContent(.recording(session, microphone: .on)))
        XCTAssertEqual(state.startedAt, session.startedAt)
        XCTAssertEqual(state.microphone, .on)
        XCTAssertEqual(state.detail, "")
    }

    func testTheMicrophoneSaysWhetherItIsOffOrMissing() throws {
        let off = try XCTUnwrap(MeetingActivityContent(.recording(session, microphone: .off)))
        XCTAssertEqual(off.microphone, .off)
        XCTAssertEqual(off.detail, "Your voice isn’t being recorded")
        let lost = try XCTUnwrap(MeetingActivityContent(.recording(session, microphone: .disconnected)))
        XCTAssertEqual(lost.microphone, .problem)
        XCTAssertEqual(lost.detail, "Disconnected, only call audio is recorded")
    }

    func testItSaysWhichSideIsLeftOut() throws {
        func state(_ microphone: MicrophoneState, callAudio: Bool) throws -> MeetingActivityContent {
            try XCTUnwrap(MeetingActivityContent(.recording(session, microphone: microphone, callAudio: callAudio)))
        }
        XCTAssertTrue(try state(.on, callAudio: true).callAudio)
        let callOff = try state(.on, callAudio: false)
        XCTAssertFalse(callOff.callAudio)
        XCTAssertEqual(callOff.microphone, .on)
        XCTAssertEqual(callOff.detail, "Call audio isn’t being recorded")
        // Without the call, a missing microphone leaves nothing at all.
        XCTAssertEqual(try state(.off, callAudio: false).detail, "Nothing is being recorded")
        XCTAssertEqual(try state(.disconnected, callAudio: false).detail, "Nothing is being recorded")
        XCTAssertEqual(try state(.reconnecting, callAudio: false).detail, "Reconnecting…")
    }

    func testTheRecordingKeepsItsTimeAfterTheCall() throws {
        let state = try XCTUnwrap(MeetingActivityContent(.callEnded(session)))
        XCTAssertEqual(state.title, "Call ended")
        XCTAssertEqual(state.startedAt, session.startedAt)
    }

    func testOnlyMissingSystemAudioCanBeAllowedFromHere() throws {
        XCTAssertTrue(try XCTUnwrap(MeetingActivityContent(.cannotRecord(.systemAudioOff))).offersSystemAudio)
        XCTAssertFalse(try XCTUnwrap(MeetingActivityContent(.cannotRecord(.noDisplay))).offersSystemAudio)
    }

    // ActivityKit refuses more than 4 KB, and a calendar title or an error
    // can have any length.
    func testStateFitsTheLiveActivityPayloadLimit() throws {
        let long = String(repeating: "Ü", count: 5_000)
        var endless = call
        endless.event = MatchedCalendarEvent(title: long, attendees: [], calendarName: nil)
        for moment: LiveMoment in [.question(endless), .cannotRecord(.other(long))] {
            let state = try XCTUnwrap(MeetingActivityContent(moment))
            XCTAssertLessThan(try JSONEncoder().encode(state).count, 4_096)
        }
    }
}
