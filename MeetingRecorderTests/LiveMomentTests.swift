import XCTest
@testable import MeetingRecorder

final class LiveMomentTests: XCTestCase {
    private let session = RecordingSession(
        candidate: MeetingCandidate(
            id: "native:us.zoom.xos",
            appName: "Zoom",
            bundleIdentifier: nil,
            processIdentifier: nil,
            trigger: .nativeApp
        ),
        startedAt: Date(timeIntervalSince1970: 1_800_000_000)
    )

    func testAMicrophoneSwitchedOffIsNotAProblem() {
        XCTAssertEqual(MicrophoneState(included: true, warning: nil), .on)
        XCTAssertEqual(MicrophoneState(included: false, warning: nil), .off)
        XCTAssertEqual(MicrophoneState(included: false, warning: .microphoneLost), .off)
        XCTAssertFalse(MicrophoneState.off.hasProblem)
        XCTAssertTrue(MicrophoneState(included: true, warning: .microphoneLost).hasProblem)
        XCTAssertTrue(MicrophoneState(included: true, warning: .microphonePermissionDenied).hasProblem)
        XCTAssertFalse(MicrophoneState(included: true, warning: .reconnecting).hasProblem)
    }

    func testTheEndOfTheCallReplacesTheRecordingControls() {
        XCTAssertEqual(
            LiveMoment(phase: .recording(session), microphone: .off, callEnded: false, next: "Transcribing…"),
            .recording(session, microphone: .off)
        )
        // Switching the call audio off is a change that has to be drawn.
        XCTAssertNotEqual(
            LiveMoment(phase: .recording(session), microphone: .on, callAudio: false, callEnded: false, next: ""),
            .recording(session, microphone: .on)
        )
        XCTAssertEqual(
            LiveMoment(phase: .recording(session), microphone: .off, callEnded: true, next: "Transcribing…"),
            .callEnded(session)
        )
        XCTAssertNil(LiveMoment(phase: .idle, microphone: .on, callEnded: false, next: "Transcribing…"))
    }

    // A question must not tuck itself away before it's answered.
    func testOnlyARunningRecordingTucks() {
        XCTAssertTrue(LiveMoment.recording(session, microphone: .on).canTuck)
        XCTAssertFalse(LiveMoment.callEnded(session).canTuck)
        XCTAssertFalse(LiveMoment.question(session.candidate).canTuck)
    }

    // The overlay never takes the focus, so VoiceOver has to be told.
    func testVoiceOverHearsWhatNeedsAnAnswer() {
        XCTAssertEqual(
            LiveMoment.question(session.candidate).announcement,
            "Record this meeting? Zoom Call. Answer in the Meeting Recorder menu."
        )
        XCTAssertEqual(
            LiveMoment.recording(session, microphone: .disconnected).announcement,
            "Microphone. Disconnected, only call audio is recorded"
        )
        XCTAssertNotNil(LiveMoment.callEnded(session).announcement)
        XCTAssertNotNil(LiveMoment.cannotRecord(.systemAudioOff).announcement)
        XCTAssertNil(LiveMoment.recording(session, microphone: .off).announcement)
        XCTAssertNil(LiveMoment.saved(next: "Transcribing…").announcement)
    }

    func testTheTimeNeedsMoreRoomAfterAnHour() {
        let moment = LiveMoment.recording(session, microphone: .on)
        XCTAssertFalse(moment.isPastFirstHour(now: session.startedAt.addingTimeInterval(3_599)))
        XCTAssertTrue(moment.isPastFirstHour(now: session.startedAt.addingTimeInterval(3_600)))
        XCTAssertFalse(LiveMoment.saving(session).isPastFirstHour(now: .distantFuture))
    }
}

final class CallEndPolicyTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    // Feeds one sample a second and returns the steps that did something.
    private func run(
        _ policy: inout CallEndPolicy,
        from first: Int,
        through last: Int,
        running: Bool,
        level: Float = 0
    ) -> [Int: CallEndPolicy.Step] {
        var steps: [Int: CallEndPolicy.Step] = [:]
        for second in first...last {
            let step = policy.update(
                isCallRunning: running,
                level: level,
                now: start.addingTimeInterval(TimeInterval(second))
            )
            if step != .none { steps[second] = step }
        }
        return steps
    }

    func testItAsksAfterTwentySecondsAndStopsTwoMinutesLater() {
        var policy = CallEndPolicy()
        XCTAssertEqual(run(&policy, from: 0, through: 60, running: true), [:])
        XCTAssertEqual(run(&policy, from: 61, through: 200, running: false), [81: .ask])
        XCTAssertTrue(policy.isAsking)
        XCTAssertEqual(run(&policy, from: 201, through: 201, running: false), [201: .stop])
    }

    func testTheQuestionGoesAwayWhenTheCallComesBack() {
        var policy = CallEndPolicy()
        XCTAssertEqual(run(&policy, from: 0, through: 30, running: false), [20: .ask])
        XCTAssertEqual(run(&policy, from: 31, through: 40, running: true), [34: .withdraw])
        XCTAssertFalse(policy.isAsking)
        XCTAssertEqual(run(&policy, from: 41, through: 70, running: false), [61: .ask], "and comes back the next time")
    }

    // Teams plays a sound for every message. That isn't the call, and must
    // not keep a forgotten recording going.
    func testANotificationSoundIsNotTheCall() {
        var policy = CallEndPolicy()
        XCTAssertEqual(run(&policy, from: 0, through: 60, running: false), [20: .ask])
        XCTAssertEqual(run(&policy, from: 61, through: 62, running: true), [:])
        XCTAssertEqual(run(&policy, from: 63, through: 140, running: false), [140: .stop])
    }

    func testKeepRecordingHoldsForTheRestOfTheRecording() {
        var policy = CallEndPolicy()
        XCTAssertEqual(run(&policy, from: 0, through: 25, running: false), [20: .ask])
        policy.keepRecording()
        XCTAssertFalse(policy.isAsking)
        XCTAssertEqual(run(&policy, from: 26, through: 4_000, running: false), [:])
    }

    // People often go on talking when the call is over.
    func testAVoiceInTheRoomKeepsItGoingForAWhile() {
        var policy = CallEndPolicy()
        XCTAssertEqual(run(&policy, from: 0, through: 20, running: false), [20: .ask])
        XCTAssertEqual(run(&policy, from: 21, through: 300, running: false, level: 0.05), [:])
        XCTAssertEqual(run(&policy, from: 301, through: 420, running: false), [420: .stop])

        // A single loud second is a door, not a conversation.
        var door = CallEndPolicy()
        XCTAssertEqual(run(&door, from: 0, through: 100, running: false), [20: .ask])
        XCTAssertEqual(run(&door, from: 101, through: 101, running: false, level: 0.5), [:])
        XCTAssertEqual(run(&door, from: 102, through: 140, running: false), [140: .stop])

        var radio = CallEndPolicy()
        let steps = run(&radio, from: 0, through: 7_200, running: false, level: 0.05)
        XCTAssertEqual(steps[20], .ask)
        XCTAssertEqual(steps[20 + 30 * 60], .stop, "a radio must not keep it going all night")
    }

    // The Mac slept through the two minutes.
    func testItStopsRightAfterWaking() {
        var policy = CallEndPolicy()
        XCTAssertEqual(run(&policy, from: 0, through: 21, running: false), [20: .ask])
        XCTAssertEqual(policy.update(isCallRunning: false, now: start.addingTimeInterval(9_000)), .stop)
    }
}
