import XCTest
@testable import MeetingRecorder

final class MeetingOfferPolicyTests: XCTestCase {
    private let browserMeeting = MeetingCandidate(
        id: "browser:arc",
        appName: "Arc",
        bundleIdentifier: "company.thebrowser.Browser",
        processIdentifier: nil,
        trigger: .browser
    )

    func testSameBrowserCanPromptAgainAfterPriorMeetingFailure() {
        let oldSession = RecordingSession(candidate: browserMeeting, startedAt: .now)

        XCTAssertEqual(
            RecorderPhase.failed(message: "Old failure", audioURL: nil).offerAction(
                for: browserMeeting,
                currentSession: oldSession
            ),
            .present
        )
    }

    func testCurrentMeetingIsNotOfferedTwice() {
        let session = RecordingSession(candidate: browserMeeting, startedAt: .now)

        XCTAssertEqual(
            RecorderPhase.recording(session).offerAction(
                for: browserMeeting,
                currentSession: session
            ),
            .ignore
        )
    }

    func testDifferentMeetingIsQueuedWhileSavingAudio() {
        let existingSession = RecordingSession(candidate: .manual, startedAt: .now)

        XCTAssertEqual(
            RecorderPhase.saving.offerAction(for: browserMeeting, currentSession: existingSession),
            .queue
        )
    }

    // Transcription and analysis run in the background, so they never hold
    // back the next meeting's prompt.
    func testBackgroundProcessingNeverHoldsTheNextMeeting() {
        XCTAssertEqual(
            RecorderPhase.transcribing(progress: 0.5).offerAction(for: browserMeeting, currentSession: nil),
            .present
        )
        XCTAssertEqual(RecorderPhase.analyzing.offerAction(for: browserMeeting, currentSession: nil), .present)
        XCTAssertTrue(RecorderPhase.transcribing(progress: 0.5).isAvailable)
        XCTAssertTrue(RecorderPhase.analyzing.isAvailable)
        XCTAssertFalse(RecorderPhase.saving.isAvailable)
        XCTAssertFalse(RecorderPhase.recording(RecordingSession(candidate: .manual, startedAt: .now)).isAvailable)
    }

    func testCalendarBackupDoesNotQueueDuplicateAudioPrompt() {
        let calendarMeeting = MeetingCandidate(
            id: "calendar:weekly-sync",
            appName: "Weekly sync",
            bundleIdentifier: nil,
            processIdentifier: nil,
            trigger: .calendar
        )
        let calendarSession = RecordingSession(candidate: calendarMeeting, startedAt: .now)

        XCTAssertEqual(
            RecorderPhase.recording(calendarSession).offerAction(
                for: browserMeeting,
                currentSession: calendarSession
            ),
            .ignore
        )
        XCTAssertEqual(
            RecorderPhase.prompt(browserMeeting).offerAction(
                for: calendarMeeting,
                currentSession: nil
            ),
            .ignore
        )
    }
}

extension MeetingOfferPolicyTests {
    private var retryableFailure: RecorderPhase {
        .failed(message: "OpenRouter returned 503", audioURL: URL(filePath: "/tmp/meeting.m4a"))
    }

    // A failed job keeps its Retry in the library, so its banner no longer
    // has to hold the screen against the next meeting.
    func testFailureStillOfferingRetryPresentsTheNextMeeting() {
        let browserMeeting = MeetingCandidate(
            id: "browser:arc",
            appName: "Arc",
            bundleIdentifier: "company.thebrowser.Browser",
            processIdentifier: nil,
            trigger: .browser
        )
        XCTAssertEqual(retryableFailure.offerAction(for: browserMeeting, currentSession: nil), .present)
    }

    func testFailureStillOfferingRetryPresentsCalendarCandidates() {
        let calendarMeeting = MeetingCandidate(
            id: "calendar:weekly-sync",
            appName: "Weekly sync",
            bundleIdentifier: nil,
            processIdentifier: nil,
            trigger: .calendar
        )
        XCTAssertEqual(retryableFailure.offerAction(for: calendarMeeting, currentSession: nil), .present)
    }
}

final class ProcessingQueueTests: XCTestCase {
    private func job(_ name: String, state: ProcessingJob.State = .queued, audio: String? = nil) -> ProcessingJob {
        let session = RecordingSession(
            candidate: MeetingCandidate(
                id: "native:\(name)",
                appName: name,
                bundleIdentifier: nil,
                processIdentifier: nil,
                trigger: .nativeApp
            ),
            startedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let source: ProcessingJob.Source = audio.map {
            .recording(RecordingArtifacts(combinedURL: URL(filePath: $0), microphoneURL: nil, systemURL: nil))
        } ?? .transcript(title: name, text: "words")
        return ProcessingJob(session: session, source: source, state: state)
    }

    func testJobsRunInArrivalOrder() {
        var queue = ProcessingQueue()
        let first = job("Zoom")
        let second = job("Teams")
        queue.add(first)
        queue.add(second)

        XCTAssertEqual(queue.nextQueued?.id, first.id)
        queue.setState(first.id, .transcribing(progress: 0.2))
        XCTAssertEqual(queue.running?.id, first.id)
        XCTAssertEqual(queue.nextQueued?.id, second.id)
        XCTAssertEqual(queue.queuedCount, 1)
    }

    func testRetryMovesAFailedJobToTheBackOfTheLine() {
        var queue = ProcessingQueue()
        let failed = job("Zoom", state: .failed(message: "503"))
        let waiting = job("Teams")
        queue.add(failed)
        queue.add(waiting)

        queue.retry(failed.id)

        XCTAssertEqual(queue.jobs.map(\.id), [waiting.id, failed.id])
        XCTAssertEqual(queue.job(failed.id)?.state, .queued)
        XCTAssertTrue(queue.failed.isEmpty)
    }

    func testRetryIgnoresJobsThatHaveNotFailed() {
        var queue = ProcessingQueue()
        let running = job("Zoom", state: .analyzing)
        queue.add(running)

        queue.retry(running.id)

        XCTAssertEqual(queue.job(running.id)?.state, .analyzing)
    }

    func testResumingAfterRelaunch() {
        var queue = ProcessingQueue()
        let interrupted = job("Zoom", state: .transcribing(progress: 0.7), audio: "/tmp/zoom.m4a")
        var alreadySaved = job("Teams", state: .analyzing, audio: "/tmp/teams.m4a")
        alreadySaved.transcriptSaved = true
        let audioGone = job("Webex", state: .queued, audio: "/tmp/gone.m4a")
        let failed = job("FaceTime", state: .failed(message: "503"), audio: "/tmp/facetime.m4a")
        let imported = job("Notes")
        [interrupted, alreadySaved, audioGone, failed, imported].forEach { queue.add($0) }

        let resumed = queue.resumed { $0.lastPathComponent != "gone.m4a" }

        XCTAssertEqual(resumed.jobs.map(\.id), [interrupted.id, failed.id, imported.id])
        XCTAssertEqual(resumed.job(interrupted.id)?.state, .queued, "interrupted work starts over")
        XCTAssertEqual(resumed.job(failed.id)?.state, .failed(message: "503"), "failures keep their Retry")
    }

    func testQueueRoundTripsThroughTheStore() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "ProcessingQueueTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TranscriptStore(rootURL: root)
        var queue = ProcessingQueue()
        queue.add(job("Zoom", state: .failed(message: "OpenRouter returned 503"), audio: "/tmp/zoom.m4a"))
        queue.add(job("Notes"))

        try store.saveProcessingQueue(queue)
        XCTAssertEqual(store.loadProcessingQueue(), queue)

        try store.saveProcessingQueue(ProcessingQueue())
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.processingQueueURL.path))
        XCTAssertEqual(store.loadProcessingQueue(), ProcessingQueue())
    }
}
