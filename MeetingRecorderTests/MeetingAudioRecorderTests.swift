import AVFoundation
import XCTest
@testable import MeetingRecorder

// The whole recorder, with real files and a real merge. Only the sound is made
// up, so headphones can be unplugged and permissions taken away at will.
@MainActor
final class MeetingAudioRecorderTests: XCTestCase {
    private final class Inputs: AudioInputs {
        var microphoneAuthorized = true
        var refusesMicrophone = false
        var usesFallback = false
        var microphoneMoved = false
        var refusesCall = false
        var callMoved = false
        // Without the permission a tap runs and delivers zeros.
        var isCallAllowed = true
        // What the microphone hears while macOS asks about the call.
        var blocksBeforeTheCall = 0
        var routeHandler: (@MainActor () -> Void)?

        private(set) var callStarts = 0
        private(set) var microphoneStarts: [String] = []
        private(set) var isCallStopped = false
        private(set) var isMicrophoneStopped = false
        private(set) var call: PCMInput?
        private(set) var microphone: PCMInput?
        private(set) var output: SegmentedAudioCapture?

        private let start = mach_absolute_time()
        private var blocks = 0

        func startSystem(output: SegmentedAudioCapture) async throws {
            callStarts += 1
            callMoved = false
            isCallStopped = false
            if refusesCall { throw RecordingError.couldNotCreateRecording }
            self.output = output
            for _ in 0..<blocksBeforeTheCall { play(microphone, blocks: 1) }
            call = PCMInput(rate: 48_000, source: .system, output: output, generation: output.generation(of: .system))
            send(to: call, isSilent: !isCallAllowed)
        }

        func startMicrophone(output: SegmentedAudioCapture, preferredID: String) async throws -> MicrophoneInput.Opened {
            microphoneStarts.append(preferredID)
            microphoneMoved = false
            isMicrophoneStopped = false
            microphone = nil
            if refusesMicrophone { throw RecordingError.couldNotCreateRecording }
            self.output = output
            microphone = PCMInput(
                rate: 44_100, source: .microphone, output: output, generation: output.generation(of: .microphone)
            )
            send(to: microphone)
            return MicrophoneInput.Opened(name: usesFallback ? "Built-in" : "Headset", isFallback: usesFallback)
        }

        func stopSystem() {
            isCallStopped = true
            call = nil
        }

        func stopMicrophone() {
            isMicrophoneStopped = true
            microphone = nil
        }

        func systemRouteChanged() async -> Bool { callMoved }
        func microphoneRouteChanged() async -> Bool { microphoneMoved }

        func playTestTone() async -> Bool {
            play(call, blocks: 1)
            return true
        }

        // A tenth of a second from each side at a time.
        func advance(_ count: Int) {
            for _ in 0..<count {
                blocks += 1
                send(to: call, isSilent: !isCallAllowed)
                send(to: microphone)
            }
        }

        private func play(_ input: PCMInput?, blocks count: Int) {
            for _ in 0..<count {
                blocks += 1
                send(to: input, isSilent: input === call && !isCallAllowed)
            }
        }

        func send(to input: PCMInput?, isSilent: Bool = false) {
            guard let input else { return }
            let rate = input === microphone ? 44_100.0 : 48_000
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
            let sound = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate / 10))!
            sound.frameLength = sound.frameCapacity
            for frame in 0..<Int(sound.frameLength) {
                sound.floatChannelData![0][frame] = isSilent ? 0 : 0.1 * sin(Float(frame) * 0.08)
            }
            var stamp = AudioTimeStamp()
            stamp.mHostTime = start + AVAudioTime.hostTime(forSeconds: Double(blocks) / 10)
            stamp.mSampleTime = Double(blocks) * rate / 10
            input.push(sound.audioBufferList, at: stamp)
            output?.sampleQueue.sync {}
        }
    }

    private let root = FileManager.default.temporaryDirectory
        .appending(path: "MeetingRecorderTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private lazy var store = TranscriptStore(rootURL: root)
    private lazy var inputs = Inputs()
    private lazy var recorder: MeetingAudioRecorder = {
        let recorder = MeetingAudioRecorder(store: store, inputs: inputs, reconnectPause: .milliseconds(20))
        recorder.statusHandler = { [weak self] in self?.status = $0 }
        return recorder
    }()
    private var status = CaptureStatus()

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    // Inputs open in tasks of their own.
    private func eventually(
        _ what: String,
        _ condition: () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Never happened: \(what)", file: file, line: line)
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func seconds(_ url: URL?) throws -> Double {
        let file = try AVAudioFile(forReading: XCTUnwrap(url))
        return Double(file.length) / file.processingFormat.sampleRate
    }

    private func workDirectories() -> [URL] {
        RecordingRecovery.orphanedWorkDirectories(in: store.recordingsURL, excluding: nil)
    }

    // MARK: - Starting

    func testBothSidesStartTogether() async throws {
        // Ten blocks of the user's voice while macOS asks about the call.
        inputs.blocksBeforeTheCall = 10
        try await recorder.start(candidate: .manual, microphoneID: "headset")
        XCTAssertEqual(status.microphoneName, "Headset")
        XCTAssertNil(status.microphone)
        XCTAssertEqual(inputs.microphoneStarts, ["headset"])
        inputs.advance(12)
        let tracks = try await recorder.stop(expectedDuration: 1.2)
        XCTAssertEqual(try seconds(tracks.systemURL), 1.2, accuracy: 0.1)
        XCTAssertEqual(try seconds(tracks.microphoneURL), 1.2, accuracy: 0.1, "nothing from before the start")
        XCTAssertTrue(inputs.isCallStopped)
        XCTAssertTrue(inputs.isMicrophoneStopped)
        XCTAssertEqual(status, CaptureStatus(), "the next recording starts afresh")
    }

    func testAStartThatFailsLeavesNothingBehind() async throws {
        inputs.refusesCall = true
        do {
            try await recorder.start(candidate: .manual)
            XCTFail("there is no recording without the call")
        } catch {}
        XCTAssertFalse(recorder.isRecording)
        XCTAssertTrue(inputs.isMicrophoneStopped)
        XCTAssertEqual(workDirectories(), [])
    }

    func testACallIsRecordedWithoutAMicrophone() async throws {
        inputs.refusesMicrophone = true
        try await recorder.start(candidate: .manual)
        XCTAssertEqual(status.microphone, .unavailable)
        XCTAssertNil(status.callAudio)
        inputs.advance(12)
        let tracks = try await recorder.stop(expectedDuration: 1.2)
        XCTAssertEqual(try seconds(tracks.combinedURL), 1.2, accuracy: 0.1)
        XCTAssertNil(tracks.microphoneURL)
    }

    // MARK: - The microphone

    func testReplacingTheMicrophoneLeavesTheCallAlone() async throws {
        try await recorder.start(candidate: .manual)
        inputs.advance(6)
        let unplugged = inputs.microphone
        inputs.refusesMicrophone = true
        inputs.microphoneMoved = true
        await recorder.checkInputs()
        try await eventually("the loss is noticed") { status.microphone == .lost }
        // What the old one still delivers comes too late.
        inputs.send(to: unplugged)
        XCTAssertFalse(try XCTUnwrap(inputs.output).hasReceived(.microphone))
        inputs.advance(3)

        inputs.refusesMicrophone = false
        recorder.selectMicrophone("other")
        try await eventually("the chosen one opens") { inputs.microphone != nil }
        await recorder.checkInputs()
        XCTAssertNil(status.microphone)
        XCTAssertEqual(inputs.microphoneStarts, ["", "", "other"])
        inputs.advance(4)

        XCTAssertEqual(inputs.callStarts, 1)
        let tracks = try await recorder.stop(expectedDuration: 1.3)
        XCTAssertEqual(try seconds(tracks.systemURL), 1.3, accuracy: 0.1)
        XCTAssertEqual(try seconds(tracks.microphoneURL), 1.3, accuracy: 0.1, "its gap is silent, not cut out")
    }

    func testAMutedMicrophoneStaysMutedWhenItIsReplaced() async throws {
        try await recorder.start(candidate: .manual)
        inputs.advance(6)
        recorder.setMicrophoneIncluded(false)
        inputs.microphoneMoved = true
        await recorder.checkInputs()
        try await eventually("it opens again") { inputs.microphoneStarts.count == 2 && inputs.microphone != nil }
        inputs.advance(6)
        let tracks = try await recorder.stop(expectedDuration: 1.2)
        XCTAssertEqual(try seconds(tracks.systemURL), 1.2, accuracy: 0.1)
        XCTAssertEqual(try seconds(tracks.microphoneURL), 0.6, accuracy: 0.1)
    }

    func testMicrophonePermissionCanChangeInTheMiddle() async throws {
        inputs.microphoneAuthorized = false
        inputs.usesFallback = true
        try await recorder.start(candidate: .manual, microphoneID: "headset")
        XCTAssertEqual(status.microphone, .permissionDenied)
        XCTAssertEqual(inputs.microphoneStarts, [])

        inputs.microphoneAuthorized = true
        await recorder.checkInputs()
        try await eventually("it opens") { inputs.microphone != nil }
        await recorder.checkInputs()
        XCTAssertEqual(status.microphone, .fallback)
        XCTAssertEqual(status.microphoneName, "Built-in")

        inputs.microphoneAuthorized = false
        await recorder.checkInputs()
        XCTAssertEqual(status.microphone, .permissionDenied)
        XCTAssertTrue(inputs.isMicrophoneStopped)
        XCTAssertFalse(inputs.isCallStopped)
        await recorder.cancel()
        XCTAssertEqual(workDirectories(), [])
    }

    // MARK: - The call

    // macOS doesn't say that it keeps the others from being recorded.
    func testASilentCallIsReportedUntilItIsHeard() async throws {
        inputs.isCallAllowed = false
        try await recorder.start(candidate: .manual)
        XCTAssertNil(status.hearsCall, "nobody may have spoken yet")
        recorder.testCall()
        try await eventually("the silence is reported") { status.callAudio == .silent }
        XCTAssertEqual(status.hearsCall, false)
        XCTAssertEqual(inputs.callStarts, 2, "a new tap was tried first")

        // Now the user allows it in System Settings.
        inputs.isCallAllowed = true
        recorder.testCall()
        try await eventually("the warning goes") { status.callAudio == nil }
        XCTAssertEqual(status.hearsCall, true)
        await recorder.cancel()
    }

    func testAQuietCallIsNoProblem() async throws {
        try await recorder.start(candidate: .manual)
        recorder.testCall()
        try await eventually("the tone gets through") { status.hearsCall == true }
        XCTAssertNil(status.callAudio)
        XCTAssertEqual(inputs.callStarts, 1)
        await recorder.cancel()
    }

    // The user's own voice is still worth recording, and the call may be back
    // any moment.
    func testALostCallComesBackByItself() async throws {
        var failure: (any Error)?
        recorder.failureHandler = { failure = $0 }
        try await recorder.start(candidate: .manual)
        inputs.advance(5)
        inputs.refusesCall = true
        inputs.callMoved = true
        await recorder.checkInputs()
        try await eventually("the loss is reported") { status.callAudio == .lost }
        XCTAssertGreaterThanOrEqual(inputs.callStarts, 4, "after three more tries")
        XCTAssertEqual(inputs.microphoneStarts.count, 1)
        inputs.advance(5)

        inputs.refusesCall = false
        try await eventually("it's back") { status.callAudio == nil }
        inputs.advance(5)
        XCTAssertNil(failure)
        let tracks = try await recorder.stop(expectedDuration: 1.5)
        XCTAssertEqual(try seconds(tracks.systemURL), 1.5, accuracy: 0.1, "its gap is silent, not cut out")
        XCTAssertEqual(try seconds(tracks.microphoneURL), 1.5, accuracy: 0.1)
    }

    func testHeadphonesThatGoAreNoticedAtOnce() async throws {
        try await recorder.start(candidate: .manual)
        // The first look comes right away, the second two seconds later.
        try await Task.sleep(for: .milliseconds(100))
        inputs.callMoved = true
        inputs.microphoneMoved = true
        let moved = ContinuousClock.now
        inputs.routeHandler?()
        try await eventually("both sides start over") { inputs.callStarts == 2 && inputs.microphoneStarts.count == 2 }
        XCTAssertLessThan(ContinuousClock.now - moved, .seconds(1))
        await recorder.cancel()
    }

    func testWithoutEitherSideTheRecordingEnds() async throws {
        var failure: (any Error)?
        recorder.failureHandler = { failure = $0 }
        inputs.refusesMicrophone = true
        try await recorder.start(candidate: .manual)
        inputs.advance(12)
        inputs.refusesCall = true
        inputs.callMoved = true
        await recorder.checkInputs()
        try await eventually("the recording gives up") { failure != nil }
        do {
            _ = try await recorder.stop(expectedDuration: 1.2)
            XCTFail("it has to say that the recording broke off")
        } catch RecordingError.captureInterrupted {
            XCTAssertEqual(try seconds(recorder.lastArtifacts?.combinedURL), 1.2, accuracy: 0.1, "and keep what there is")
        }
    }

    func testNothingStartsAgainAfterStopping() async throws {
        try await recorder.start(candidate: .manual)
        inputs.advance(12)
        inputs.refusesCall = true
        inputs.callMoved = true
        await recorder.checkInputs()
        try await eventually("it tries again") { inputs.callStarts > 1 }
        _ = try await recorder.stop(expectedDuration: 1.2)
        let starts = inputs.callStarts
        inputs.callMoved = true
        inputs.routeHandler?()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(inputs.callStarts, starts)
        XCTAssertNil(inputs.call)
        XCTAssertNil(inputs.microphone)
    }
}
