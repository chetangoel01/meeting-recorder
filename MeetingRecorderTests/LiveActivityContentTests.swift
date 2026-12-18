import XCTest
@testable import MeetingRecorder

final class LiveActivityContentTests: XCTestCase {
    private let browserCall = MeetingCandidate(
        id: "browser:arc",
        appName: "Google Meet in Arc",
        bundleIdentifier: nil,
        processIdentifier: nil,
        trigger: .browser
    )

    private func content(
        _ phase: RecorderPhase,
        microphone: Bool = true,
        warning: String? = nil
    ) -> MeetingActivityContent? {
        MeetingActivityContent.make(
            phase: phase,
            microphoneIncluded: microphone,
            recordingWarning: warning,
            capturingSourceName: "Zoom",
            runningJobTitle: "Standup"
        )
    }

    func testIdleShowsNothing() {
        XCTAssertNil(content(.idle))
    }

    func testPromptNamesTheServiceNotTheBrowser() throws {
        let state = try XCTUnwrap(content(.prompt(browserCall)))
        XCTAssertEqual(state.stage, .prompt)
        XCTAssertEqual(state.title, "Google Meet")
        XCTAssertTrue(state.fromBrowser)
    }

    func testRecordingCarriesItsStartSoTheSystemRunsTheTimer() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let session = RecordingSession(candidate: browserCall, startedAt: start)
        let state = try XCTUnwrap(content(.recording(session), microphone: false, warning: "No system audio"))
        XCTAssertEqual(state.stage, .recording)
        XCTAssertEqual(state.startedAt, start)
        XCTAssertFalse(state.microphoneOn)
        XCTAssertTrue(state.hasWarning)
        XCTAssertEqual(state.detail, "No system audio")
    }

    // Progress moves in whole percents, so a long transcription sends at
    // most a hundred updates rather than one per callback.
    func testTranscribingProgressIsWholePercents() throws {
        let a = try XCTUnwrap(content(.transcribing(progress: 0.421)))
        let b = try XCTUnwrap(content(.transcribing(progress: 0.428)))
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.detail, "42%")
        XCTAssertEqual(a.progress ?? 0, 0.42, accuracy: 0.0001)
    }

    func testFailureOffersTheSameActionsAsTheOverlay() throws {
        let audio = URL(filePath: "/tmp/a.m4a")
        let retryable = try XCTUnwrap(content(.failed(message: "Server error. Try later.", audioURL: audio)))
        XCTAssertTrue(retryable.canRetry)
        XCTAssertFalse(retryable.needsSettings)

        let key = try XCTUnwrap(content(.failed(message: "HTTP 401 Unauthorized", audioURL: audio)))
        XCTAssertFalse(key.canRetry)
        XCTAssertTrue(key.needsSettings)
        XCTAssertEqual(key.title, "API key rejected")
    }

    func testStateFitsTheLiveActivityPayloadLimit() throws {
        let long = String(repeating: "x", count: 300)
        let state = try XCTUnwrap(content(.failed(message: long, audioURL: nil)))
        let size = try JSONEncoder().encode(state).count
        XCTAssertLessThan(size, 4096)
    }

    @MainActor
    func testLiveActivityIsOnByDefault() {
        let defaults = UserDefaults(suiteName: "LiveActivityContentTests-\(UUID())")!
        XCTAssertTrue(AppSettings(defaults: defaults, hasCameraHousing: false).usesSystemLiveActivity)
    }
}
