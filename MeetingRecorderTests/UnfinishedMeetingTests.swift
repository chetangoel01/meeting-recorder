import Foundation
import XCTest
@testable import MeetingRecorder

final class UnfinishedMeetingTests: XCTestCase {
    private func job(_ state: ProcessingJob.State, isRecording: Bool = true) -> ProcessingJob {
        let session = RecordingSession(candidate: .manual, startedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let source: ProcessingJob.Source = isRecording
            ? .recording(RecordingArtifacts(combinedURL: URL(filePath: "/tmp/a.m4a"), microphoneURL: nil, systemURL: nil))
            : .transcript(title: "Notes", text: "words")
        return ProcessingJob(session: session, source: source, state: state)
    }

    private func failed(_ kind: MeetingFailure.Kind, isRecording: Bool = true) -> UnfinishedMeeting {
        UnfinishedMeeting(job(.failed(message: MeetingFailure(kind).message), isRecording: isRecording))
    }

    func testAFailureHasItsReasonAndItsFix() {
        let rejected = failed(.keyRejected)
        XCTAssertEqual(rejected.headline, "Not transcribed yet")
        XCTAssertEqual(rejected.explanation, "OpenRouter didn’t accept the API key. The recording is safe.")
        XCTAssertEqual(rejected.fix, .updateAPIKey)
        XCTAssertEqual(rejected.retryTitle, "Try Again")

        // An imported text has no recording to be safe.
        let imported = failed(.other("The disk is full"), isRecording: false)
        XCTAssertEqual(imported.headline, "Not imported yet")
        XCTAssertEqual(imported.explanation, "The disk is full.")
        XCTAssertNil(imported.fix)
    }

    func testHalfARecordingIsTheUsersChoice() {
        let half = failed(.partialRecording)
        XCTAssertEqual(half.headline, "Only part was recorded")
        XCTAssertEqual(half.explanation, "The recording stopped early. The part until then is safe.")
        XCTAssertEqual(half.retryTitle, "Transcribe Anyway")
    }

    // Trying again could only fail again, and signing in does it anyway.
    func testWithoutAKeySigningInIsTheOnlyStep() {
        for kind in [MeetingFailure.Kind.keyMissing, .partialRecording, .timedOut] {
            let meeting = UnfinishedMeeting(job(.failed(message: MeetingFailure(kind).message)), hasAPIKey: false)
            XCTAssertEqual(meeting.fix, .signIn)
            XCTAssertNil(meeting.retryTitle)
        }
    }

    func testWorkInProgressHasNothingToTryAgain() {
        for state: ProcessingJob.State in [.queued, .transcribing(progress: 0.42), .analyzing] {
            let meeting = UnfinishedMeeting(job(state))
            XCTAssertNil(meeting.retryTitle)
            XCTAssertNil(meeting.fix)
        }
        XCTAssertEqual(UnfinishedMeeting(job(.transcribing(progress: 0.42))).progress, 0.42)
        XCTAssertNil(UnfinishedMeeting(job(.analyzing)).progress)
    }

    func testRowsSayItInAFewWords() {
        XCTAssertEqual(UnfinishedMeeting.shortStatus(job(.queued)), "Waiting")
        XCTAssertEqual(UnfinishedMeeting.shortStatus(job(.transcribing(progress: 0.42))), "42%")
        XCTAssertEqual(UnfinishedMeeting.shortStatus(job(.analyzing)), "Writing notes")
        XCTAssertEqual(
            UnfinishedMeeting.shortStatus(job(.failed(message: "OpenRouter returned 402: none left"))),
            "OpenRouter is out of credits"
        )
    }
}
