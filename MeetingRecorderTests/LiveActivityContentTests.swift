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
        let state = try recording()
        XCTAssertEqual(state.startedAt, session.startedAt)
        XCTAssertEqual(state.microphone, .on)
        XCTAssertEqual(state.callAudio, .on)
        XCTAssertEqual(state.detail, "")
    }

    private func recording(
        _ microphone: MicrophoneState = .on,
        _ callAudio: CallAudioState = .on
    ) throws -> MeetingActivityContent {
        let sides = CallSides(microphone: microphone, callAudio: callAudio)
        return try XCTUnwrap(MeetingActivityContent(.recording(session, sides)))
    }

    func testTheMicrophoneSaysWhetherItIsOffOrMissing() throws {
        let off = try recording(.off)
        XCTAssertEqual(off.microphone, .off)
        XCTAssertEqual(off.detail, "Your voice isn’t being recorded")
        let lost = try recording(.disconnected)
        XCTAssertEqual(lost.microphone, .problem)
        XCTAssertEqual(lost.detail, "Disconnected, only call audio is recorded")
        XCTAssertEqual(try recording(.fallback).microphone, .on)
    }

    func testTheCallSaysWhetherItIsOffOrSilent() throws {
        let off = try recording(.on, .off)
        XCTAssertEqual(off.callAudio, .off)
        XCTAssertEqual(off.microphone, .on)
        XCTAssertEqual(off.detail, "Call audio isn’t being recorded")
        XCTAssertFalse(off.offersSystemAudio)
        let silent = try recording(.on, .silent)
        XCTAssertEqual(silent.callAudio, .problem)
        XCTAssertTrue(silent.offersSystemAudio)
        let lost = try recording(.on, .lost)
        XCTAssertEqual(lost.callAudio, .problem)
        XCTAssertFalse(lost.offersSystemAudio, "nothing in System Settings would help")
        XCTAssertEqual(try recording(.on, .reconnecting).callAudio, .on)
        // Without the call, a missing microphone leaves nothing at all.
        XCTAssertEqual(try recording(.off, .off).detail, "Nothing is being recorded")
        XCTAssertEqual(try recording(.disconnected, .silent).detail, "Nothing is being recorded")
    }

    func testTheRecordingKeepsItsTimeAfterTheCall() throws {
        let state = try XCTUnwrap(MeetingActivityContent(.callEnded(session)))
        XCTAssertEqual(state.title, "Call ended")
        XCTAssertEqual(state.startedAt, session.startedAt)
    }

    func testOnlyMissingSystemAudioCanBeAllowedFromHere() throws {
        XCTAssertTrue(try XCTUnwrap(MeetingActivityContent(.cannotRecord(.systemAudioOff))).offersSystemAudio)
        XCTAssertFalse(try XCTUnwrap(MeetingActivityContent(.cannotRecord(.noCallAudio))).offersSystemAudio)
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
