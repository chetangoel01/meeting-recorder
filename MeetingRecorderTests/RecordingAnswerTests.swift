import XCTest
@testable import MeetingRecorder

final class RecordingAnswerTests: XCTestCase {
    private func session(_ candidate: MeetingCandidate) -> RecordingSession {
        RecordingSession(candidate: candidate, startedAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    private let call = MeetingCandidate(
        id: "native:us.zoom.xos",
        appName: "Zoom",
        bundleIdentifier: nil,
        processIdentifier: nil,
        trigger: .nativeApp
    )

    // "Recording “Recording”" would say nothing.
    func testStartingNamesTheMeetingWhenItHasAName() {
        XCTAssertEqual(RecordingAnswer.started(session(call)).text, "Recording “Zoom Call”.")
        XCTAssertEqual(RecordingAnswer.started(session(.manual)).text, "Recording.")
        XCTAssertEqual(RecordingAnswer.alreadyRecording(session(call)).text, "“Zoom Call” is already being recorded.")
        XCTAssertEqual(RecordingAnswer.alreadyRecording(session(.manual)).text, "A recording is already running.")
    }

    func testStoppingSaysWhatFollows() {
        XCTAssertEqual(RecordingAnswer.saved(next: "Writing notes…").text, "Saved. Writing notes…")
        XCTAssertEqual(RecordingAnswer.saved(next: nil).text, "Saved.")
        XCTAssertEqual(
            RecordingAnswer.unfinished(MeetingFailure(.partialRecording)).text,
            "Saved, but only part of the call was recorded."
        )
        XCTAssertEqual(
            RecordingAnswer.unfinished(MeetingFailure(.keyMissing)).text,
            "Saved, but you aren’t signed in to OpenRouter."
        )
    }

    func testOnlyStartingAndSavingAreWorthWaitingFor() {
        XCTAssertTrue(RecorderPhase.preparing(call).isBusy)
        XCTAssertTrue(RecorderPhase.saving(session(call)).isBusy)
        for phase: RecorderPhase in [
            .idle, .prompt(call), .recording(session(call)), .saved(session(call)), .cannotRecord(.noDisplay),
        ] {
            XCTAssertFalse(phase.isBusy)
        }
    }
}
