import XCTest
@testable import MeetingRecorder

final class MeetingFailureTests: XCTestCase {
    func testServerAnswersBecomeAReasonAndAFix() {
        let expected: [(Int, String, MeetingFailure.Kind, MeetingFailure.Fix?)] = [
            (401, "User not found.", .keyRejected, .updateAPIKey),
            (402, "Insufficient credits", .outOfCredits, .addCredits),
            (403, "Key limit exceeded (monthly limit)", .keyLimit, .changeKeyLimit),
            (404, "No endpoints found", .modelUnavailable, .chooseModel),
            (408, "Request timed out", .timedOut, nil),
            (429, "Rate limited", .busy, nil),
            (503, "No provider available", .serviceDown, nil),
        ]
        for (status, message, kind, fix) in expected {
            let failure = MeetingFailure(TranscriptionError.server(statusCode: status, message: message))
            XCTAssertEqual(failure.kind, kind, "\(status)")
            XCTAssertEqual(failure.fix, fix, "\(status)")
        }
    }

    // A 403 that isn't about money is a guardrail, which only OpenRouter's
    // own words explain.
    func testAGuardrailKeepsItsOwnWords() {
        let failure = MeetingFailure(TranscriptionError.server(statusCode: 403, message: "Blocked by a guardrail. See your settings."))
        XCTAssertEqual(failure.reason, "Blocked by a guardrail")
        XCTAssertNil(failure.fix)
    }

    // The queue stores the reason as text and reads it back at every launch.
    func testEveryReasonSurvivesTheQueue() {
        for kind in MeetingFailure.Kind.known {
            let failure = MeetingFailure(kind)
            XCTAssertEqual(MeetingFailure(message: failure.message), failure)
        }
        let other = MeetingFailure(.other("The disk is full"))
        XCTAssertEqual(MeetingFailure(message: other.message), other)
    }

    func testMessagesFromVersion07AreUnderstood() {
        let saved: [(String, MeetingFailure.Kind)] = [
            ("OpenRouter returned 401: User not found.", .keyRejected),
            ("OpenRouter returned 402: Insufficient credits. Add more using https://openrouter.ai/settings/credits", .outOfCredits),
            ("OpenRouter returned 503: No available model provider", .serviceDown),
            ("The request timed out.", .timedOut),
            ("The Internet connection appears to be offline.", .offline),
            ("A server with the specified hostname could not be found.", .unreachable),
            ("Add your OpenRouter API key in Settings to transcribe. The audio has been kept.", .keyMissing),
            ("OpenRouter returned an empty transcript.", .noSpeech),
            ("The captured meeting could not be converted to an audio file: The audio file is empty or unreadable.", .unreadableAudio),
            ("The saved audio is only 2:10 of a 45:00 recording. Partial audio was kept.", .partialRecording),
            ("Audio capture stopped and could not be restarted: The display was disconnected.", .partialRecording),
            ("System audio samples stopped arriving.", .partialRecording),
            ("The audio writer stopped accepting samples.", .partialRecording),
            ("An audio sample could not be saved.", .partialRecording),
        ]
        for (message, kind) in saved {
            XCTAssertEqual(MeetingFailure(message: message).kind, kind, message)
        }
    }

    func testAnUnknownErrorShowsItsFirstSentence() {
        let failure = MeetingFailure(message: "Version 2.1 of the model failed. Try later.\nRequest 8812")
        XCTAssertEqual(failure.reason, "Version 2.1 of the model failed")
        XCTAssertNil(failure.fix)
        XCTAssertEqual(failure.retryTitle, "Try Again")
    }

    func testReasonsReadWellAfterBecause() {
        XCTAssertEqual(MeetingFailure(.keyRejected).reasonAfterBecause, "OpenRouter didn’t accept the API key")
        XCTAssertEqual(MeetingFailure(.offline).reasonAfterBecause, "this Mac is offline")
    }

    func testHalfARecordingIsNotTriedAgain() {
        XCTAssertEqual(MeetingFailure(RecordingError.captureInterrupted("stream lost")).retryTitle, "Transcribe Anyway")
    }

    func testNetworkErrors() {
        XCTAssertEqual(MeetingFailure(URLError(.timedOut)).kind, .timedOut)
        XCTAssertEqual(MeetingFailure(URLError(.notConnectedToInternet)).kind, .offline)
        XCTAssertEqual(MeetingFailure(URLError(.cannotConnectToHost)).kind, .unreachable)
    }

    func testOnlySystemAudioHasAFixWhenARecordingCannotStart() {
        let off = CaptureProblem(startError: RecordingError.systemAudioNotAllowed)
        XCTAssertEqual(off, .systemAudioOff)
        XCTAssertEqual(off.fix, .allowSystemAudio)
        XCTAssertNil(CaptureProblem(startError: RecordingError.noAudioCaptured).fix)
    }

    func testARecordingThatLeftNothingSaysWhetherItsAudioIsSafe() {
        XCTAssertEqual(CaptureProblem(stopError: RecordingError.mergeFailed("x")), .notFinished)
        XCTAssertEqual(CaptureProblem(stopError: RecordingError.noAudioCaptured), .nothingRecorded)
        // The sound broke off before there was any of it.
        XCTAssertEqual(CaptureProblem(stopError: URLError(.unknown)), .nothingRecorded)
    }

    func testNotesThatFailedOnTheIPhoneAreUnderstoodOnTheMac() {
        XCTAssertEqual(MeetingFailure(message: "This iPhone is offline").kind, .offline)
        XCTAssertEqual(MeetingFailure(message: "This Mac is offline").kind, .offline)
    }
}
