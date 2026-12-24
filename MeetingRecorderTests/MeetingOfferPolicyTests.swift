import XCTest
@testable import MeetingRecorder

final class MeetingOfferPolicyTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private let arc = MeetingCandidate(
        id: "browser:arc",
        appName: "Arc",
        bundleIdentifier: "company.thebrowser.Browser",
        processIdentifier: nil,
        trigger: .browser
    )

    private let zoom = MeetingCandidate(
        id: "native:us.zoom.xos",
        appName: "Zoom",
        bundleIdentifier: "us.zoom.xos",
        processIdentifier: nil,
        trigger: .nativeApp
    )

    private let weeklySync = MeetingCandidate(
        id: "calendar:weekly-sync",
        appName: "Google Meet",
        bundleIdentifier: nil,
        processIdentifier: nil,
        trigger: .calendar,
        event: MatchedCalendarEvent(id: "weekly-sync", title: "Weekly sync", attendees: [], calendarName: nil)
    )

    private func recording(_ candidate: MeetingCandidate) -> RecorderPhase {
        .recording(RecordingSession(candidate: candidate, startedAt: start))
    }

    // What happened to an earlier meeting never holds back the next one.
    func testTheNextMeetingIsAskedAboutWheneverNothingIsRecorded() {
        let free: [RecorderPhase] = [
            .idle, .saved(RecordingSession(candidate: arc, startedAt: start)), .cannotRecord(.noCallAudio),
        ]
        for phase in free {
            XCTAssertEqual(phase.offerAction(for: arc), .present)
            XCTAssertEqual(phase.offerAction(for: weeklySync), .present)
            XCTAssertTrue(phase.isAvailable)
        }
        XCTAssertFalse(recording(.manual).isAvailable)
        XCTAssertFalse(RecorderPhase.saving(RecordingSession(candidate: arc, startedAt: start)).isAvailable)
    }

    func testTheSameCallIsNotOfferedTwice() {
        XCTAssertEqual(RecorderPhase.prompt(arc).offerAction(for: arc), .ignore)
        XCTAssertEqual(RecorderPhase.preparing(arc).offerAction(for: arc), .ignore)
        XCTAssertEqual(recording(arc).offerAction(for: arc), .ignore)
    }

    func testASecondCallWaitsBesideTheFirst() {
        XCTAssertEqual(RecorderPhase.prompt(arc).offerAction(for: zoom), .queue)
        XCTAssertEqual(RecorderPhase.preparing(arc).offerAction(for: zoom), .queue)
        XCTAssertEqual(recording(arc).offerAction(for: zoom), .queue)
        XCTAssertEqual(
            RecorderPhase.saving(RecordingSession(candidate: arc, startedAt: start)).offerAction(for: zoom),
            .queue
        )
    }

    // The calendar asks first and the call starts a minute later: one
    // meeting, one question.
    func testTheCallJoinsTheCalendarsQuestion() {
        XCTAssertEqual(RecorderPhase.prompt(weeklySync).offerAction(for: arc), .join)
        XCTAssertEqual(arc.keepingEvent(of: weeklySync).name, "Weekly sync")
        XCTAssertEqual(arc.keepingEvent(of: weeklySync).id, arc.id)
        XCTAssertEqual(RecorderPhase.prompt(arc).offerAction(for: weeklySync), .ignore)
        XCTAssertEqual(recording(arc).offerAction(for: weeklySync), .ignore)
    }

    func testARecordingWithoutACallFollowsTheOneThatBegins() {
        XCTAssertEqual(recording(weeklySync).offerAction(for: arc, now: start.addingTimeInterval(1_200)), .follow)
        XCTAssertEqual(recording(.manual).offerAction(for: arc, now: start.addingTimeInterval(60)), .follow)
        // Half an hour into a recording of something else, a call is a call.
        XCTAssertEqual(recording(.manual).offerAction(for: arc, now: start.addingTimeInterval(1_800)), .queue)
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

    func testOnlyTheMeetingBeingWorkedOnCantBeRemoved() {
        var queue = ProcessingQueue()
        let running = job("Zoom", state: .transcribing(progress: 0.2))
        let waiting = job("Teams")
        let failed = job("Meet", state: .failed(message: "503"))
        [running, waiting, failed].forEach { queue.add($0) }

        XCTAssertFalse(queue.canRemove(running.id))
        XCTAssertTrue(queue.canRemove(waiting.id))
        XCTAssertTrue(queue.canRemove(failed.id))

        queue.remove(failed.id)
        XCTAssertEqual(queue.jobs.map(\.id), [running.id, waiting.id])
        XCTAssertFalse(queue.canRemove(failed.id), "it's gone already")
    }

    func testResumingAfterRelaunch() {
        var queue = ProcessingQueue()
        let interrupted = job("Zoom", state: .transcribing(progress: 0.7), audio: "/tmp/zoom.m4a")
        // Its audio may already be gone: only the notes are missing.
        var withoutNotes = job("Teams", state: .analyzing, audio: "/tmp/gone.m4a")
        withoutNotes.transcriptSaved = true
        var deleted = job("Meet", state: .analyzing)
        deleted.transcriptSaved = true
        let audioGone = job("Webex", state: .queued, audio: "/tmp/gone.m4a")
        let failed = job("FaceTime", state: .failed(message: "503"), audio: "/tmp/facetime.m4a")
        let imported = job("Notes")
        [interrupted, withoutNotes, deleted, audioGone, failed, imported].forEach { queue.add($0) }

        let resumed = queue.resumed(
            isInLibrary: { $0 == withoutNotes.id },
            fileExists: { $0.lastPathComponent != "gone.m4a" }
        )

        XCTAssertEqual(resumed.jobs.map(\.id), [interrupted.id, withoutNotes.id, failed.id, imported.id])
        XCTAssertEqual(resumed.job(interrupted.id)?.state, .queued, "interrupted work starts over")
        XCTAssertEqual(resumed.job(withoutNotes.id)?.state, .queued)
        XCTAssertEqual(resumed.job(withoutNotes.id)?.transcriptSaved, true, "the transcript isn't paid for twice")
        XCTAssertEqual(resumed.job(failed.id)?.state, .failed(message: "503"), "failures keep their Retry")
    }

    // As version 0.7 wrote it: an update must not lose a meeting that waits.
    func testQueuesFromVersion07StillOpen() throws {
        let saved = Data("""
        {"jobs": [
          {"id": "84EED7F8-0178-4C1D-89A8-EC39CDA7618D",
           "session": {"candidate": {"appName": "Zoom", "bundleIdentifier": "us.zoom.xos", "id": "native:us.zoom.xos",
                                     "processIdentifier": 501, "trigger": "nativeApp"}, "startedAt": 1},
           "source": {"recording": {"_0": {"combinedURL": "file:///tmp/zoom.m4a",
                                           "microphoneURL": "file:///tmp/zoom-microphone.m4a"}}},
           "state": {"failed": {"message": "OpenRouter returned 503"}},
           "transcriptSaved": false},
          {"id": "C3746D85-2B44-4E28-9AAE-57BBC4400AE0",
           "session": {"candidate": {"appName": "Imported transcript", "id": "import:notes", "trigger": "manual"}, "startedAt": 2},
           "source": {"transcript": {"text": "Hello", "title": "Board call"}},
           "state": {"transcribing": {"progress": 0.5}},
           "transcriptSaved": false}
        ]}
        """.utf8)
        let queue = try JSONDecoder().decode(ProcessingQueue.self, from: saved)
        XCTAssertEqual(queue.failed.map(\.session.candidate.appName), ["Zoom"])
        XCTAssertEqual(queue.failed.first?.audioURLs.count, 2)
        XCTAssertNotNil(queue.failed.first?.failure)
        XCTAssertEqual(queue.running?.source, .transcript(title: "Board call", text: "Hello"))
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
