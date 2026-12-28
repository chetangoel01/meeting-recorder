import XCTest
@testable import MeetingRecorder

final class CallSidesTests: XCTestCase {
    func testAMicrophoneSwitchedOffIsNotAProblem() {
        XCTAssertEqual(MicrophoneState(included: true, problem: nil), .on)
        XCTAssertEqual(MicrophoneState(included: false, problem: nil), .off)
        XCTAssertEqual(MicrophoneState(included: false, problem: .lost), .off)
        XCTAssertFalse(MicrophoneState.off.hasProblem)
        XCTAssertTrue(MicrophoneState(included: true, problem: .lost).hasProblem)
        XCTAssertTrue(MicrophoneState(included: true, problem: .permissionDenied).hasProblem)
        // The user's voice is recorded, only with another microphone.
        let fallback = MicrophoneState(included: true, problem: .fallback)
        XCTAssertFalse(fallback.hasProblem)
        XCTAssertTrue(fallback.isRecorded)
        XCTAssertNotNil(fallback.note)
    }

    func testOnlyASilentCallCanBePutRightInSystemSettings() {
        XCTAssertEqual(CallAudioState(included: true, problem: .silent).fix, .allowSystemAudio)
        XCTAssertNil(CallAudioState(included: true, problem: .lost).fix)
        XCTAssertEqual(CallAudioState(included: false, problem: .silent), .off)
        // Headphones that come or go are nothing to worry anyone with.
        XCTAssertFalse(CallAudioState(included: true, problem: .reconnecting).hasProblem)
    }

    func testOneLineSaysWhatIsMissing() {
        func missing(_ microphone: MicrophoneState, _ callAudio: CallAudioState) -> String? {
            CallSides(microphone: microphone, callAudio: callAudio).missing
        }
        XCTAssertNil(missing(.on, .on))
        XCTAssertNil(missing(.fallback, .on), "both sides are recorded")
        XCTAssertEqual(missing(.off, .on), "Your voice isn’t being recorded")
        XCTAssertEqual(missing(.on, .off), "Call audio isn’t being recorded")
        XCTAssertEqual(missing(.on, .silent), "No call audio, only your voice is recorded")
        for microphone: MicrophoneState in [.off, .disconnected, .missing, .notAllowed] {
            for callAudio: CallAudioState in [.off, .silent, .lost] {
                XCTAssertEqual(missing(microphone, callAudio), "Nothing is being recorded")
            }
            XCTAssertEqual(missing(microphone, .reconnecting), "Reconnecting call audio…")
        }
    }

    // With room for one symbol, what should be recorded comes before what was
    // switched off.
    func testOneSymbolShowsTheProblemFirst() {
        XCTAssertNil(CallSides().missingSymbol)
        XCTAssertNil(CallSides(microphone: .fallback, callAudio: .reconnecting).missingSymbol)
        XCTAssertEqual(CallSides(microphone: .off, callAudio: .silent).missingSymbol, "speaker.slash.fill")
        XCTAssertEqual(CallSides(microphone: .off, callAudio: .off).missingSymbol, "microphone.slash.fill")
        XCTAssertEqual(CallSides(microphone: .disconnected, callAudio: .off).missingSymbol, "microphone.slash.fill")
    }

    // Each new problem has to be seen once, and an old one only once.
    func testOnlyWhatWentMissingSinceIsNew() {
        let silent = CallSides(callAudio: .silent)
        XCTAssertTrue(silent.hasNewProblem(since: CallSides()))
        XCTAssertFalse(silent.hasNewProblem(since: silent))
        XCTAssertFalse(CallSides(microphone: .off, callAudio: .silent).hasNewProblem(since: silent))
        XCTAssertTrue(CallSides(microphone: .disconnected, callAudio: .silent).hasNewProblem(since: silent))
        XCTAssertFalse(CallSides().hasNewProblem(since: silent))
    }
}
