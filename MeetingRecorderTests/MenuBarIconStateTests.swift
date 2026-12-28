import XCTest
@testable import MeetingRecorder

final class MenuBarIconStateTests: XCTestCase {
    private let zoom = MeetingCandidate(
        id: "native:us.zoom.xos",
        appName: "Zoom",
        bundleIdentifier: nil,
        processIdentifier: nil,
        trigger: .nativeApp
    )

    private var recording: RecorderPhase {
        .recording(RecordingSession(candidate: zoom, startedAt: Date(timeIntervalSince1970: 1_800_000_000)))
    }

    func testEachStateHasItsOwnPicture() {
        let states = [
            MenuBarIconState.make(phase: .idle),
            .make(phase: .prompt(zoom)),
            .make(phase: .preparing(zoom)),
            .make(phase: recording),
            .make(phase: .saving(RecordingSession(candidate: zoom, startedAt: .now))),
            .make(phase: .idle, running: .transcribing(progress: 0.5)),
            .make(phase: .idle, running: .analyzing),
            .make(phase: .idle, needsAttention: true),
        ]
        for (index, state) in states.enumerated() {
            for other in states.dropFirst(index + 1) {
                XCTAssertNotEqual(state.picture, other.picture)
                XCTAssertNotEqual(state.label, other.label)
            }
        }
    }

    func testTheWaveformFillsUpAsTheMeetingGetsDone() {
        func value(_ state: MenuBarIconState) -> Double {
            guard case let .symbol("waveform", value?) = state.picture else { return -1 }
            return value
        }
        let steps = [
            value(.make(phase: .saving(RecordingSession(candidate: zoom, startedAt: .now)))),
            value(.make(phase: .idle, running: .transcribing(progress: 0.2))),
            value(.make(phase: .idle, running: .transcribing(progress: 0.9))),
            value(.make(phase: .idle, running: .analyzing)),
        ]
        XCTAssertEqual(steps, steps.sorted())
        XCTAssertGreaterThan(steps[0], 0)
        XCTAssertEqual(
            MenuBarIconState.make(phase: .idle, running: .transcribing(progress: 0.42)).label,
            "Meeting Recorder, transcribing, 42 percent"
        )
    }

    func testARecordingHasAShapeOfItsOwnForAnyoneWhoCantGoByColours() {
        XCTAssertEqual(
            MenuBarIconState.make(phase: .preparing(zoom), needsShapes: true).picture,
            .drawn([.symbol("record.circle", .red)])
        )
        XCTAssertEqual(
            MenuBarIconState.make(phase: recording, needsShapes: true).picture,
            .drawn([.symbol("record.circle.fill", .red)])
        )
    }

    func testTheTimeIsShownOnlyWhenNothingElseShowsIt() {
        let started = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(
            MenuBarIconState.make(phase: recording).picture,
            .drawn([.symbol("waveform", .red)])
        )
        XCTAssertEqual(
            MenuBarIconState.make(phase: recording, showsTime: true).picture,
            .drawn([.symbol("waveform", .red), .time(since: started)])
        )
    }

    func testAMissingSideShowsBesideTheRecording() {
        let off = MenuBarIconState.make(phase: recording, sides: CallSides(microphone: .off))
        XCTAssertEqual(off.picture, .drawn([.symbol("waveform", .red), .symbol("microphone.slash.fill", .label)]))
        XCTAssertEqual(off.label, "Meeting Recorder, recording, microphone off")
        let lost = MenuBarIconState.make(phase: recording, sides: CallSides(microphone: .disconnected))
        XCTAssertEqual(lost.label, "Meeting Recorder, recording, microphone disconnected")
        XCTAssertNotEqual(lost.picture, off.picture)
        let silent = MenuBarIconState.make(phase: recording, sides: CallSides(microphone: .off, callAudio: .silent))
        XCTAssertEqual(silent.label, "Meeting Recorder, recording, no call audio, microphone off")
        XCTAssertEqual(silent.picture, lost.picture, "one warning is enough")
    }

    func testAQuestionDuringARecordingShowsToo() {
        XCTAssertEqual(
            MenuBarIconState.make(phase: recording, callEnded: true, otherCall: true).label,
            "Meeting Recorder, recording, the call has ended"
        )
        XCTAssertEqual(
            MenuBarIconState.make(phase: recording, otherCall: true).label,
            "Meeting Recorder, recording, another call is waiting for an answer"
        )
    }

    // macOS holds back the banners of notifications while someone shares
    // their screen, so without the overlay only the menu bar can ask.
    func testTheEndOfACallIsInWordsWhenNothingElseSaysIt() {
        XCTAssertEqual(
            MenuBarIconState.make(phase: recording, callEnded: true, showsTime: true, asksInWords: true).picture,
            .drawn([.symbol("waveform", .red), .words("Call Ended")])
        )
        XCTAssertEqual(
            MenuBarIconState.make(phase: recording, callEnded: true).picture,
            .drawn([.symbol("waveform", .red), .symbol("phone.badge.waveform.fill", .label)])
        )
        XCTAssertEqual(
            MenuBarIconState.make(phase: recording, asksInWords: true),
            MenuBarIconState.make(phase: recording)
        )
    }

    // Progress goes on without the user; a rejected key doesn't fix itself.
    func testAttentionOutranksProgressButNotARecording() {
        XCTAssertEqual(
            MenuBarIconState.make(phase: .idle, running: .analyzing, needsAttention: true).picture,
            .symbol("waveform.badge.exclamationmark")
        )
        XCTAssertEqual(
            MenuBarIconState.make(phase: recording, needsAttention: true).label,
            "Meeting Recorder, recording"
        )
    }

    func testElapsedTimeReadsLikeAClock() {
        XCTAssertEqual(ElapsedTime.text(0), "0:00")
        XCTAssertEqual(ElapsedTime.text(65.9), "1:05")
        XCTAssertEqual(ElapsedTime.text(3_725), "1:02:05")
        XCTAssertEqual(ElapsedTime.text(-3), "0:00")
    }
}
