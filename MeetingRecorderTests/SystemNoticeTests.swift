import XCTest
@testable import MeetingRecorder

final class SystemNoticeTests: XCTestCase {
    private func call(event: String? = nil, trigger: MeetingCandidate.Trigger = .browser) -> MeetingCandidate {
        MeetingCandidate(
            id: "browser:arc",
            appName: "Arc",
            bundleIdentifier: nil,
            processIdentifier: nil,
            trigger: trigger,
            event: event.map { MatchedCalendarEvent(title: $0, attendees: [], calendarName: nil) }
        )
    }

    private func record(title: String = "Standup", analysis: String? = "## Summary\n\nWe met.") -> TranscriptRecord {
        TranscriptRecord(
            id: UUID(),
            title: title,
            sourceApplication: "Arc",
            startedAt: .now,
            duration: 600,
            text: "…",
            analysis: analysis,
            cost: nil,
            attendees: [],
            markdownURL: URL(filePath: "/tmp/standup.md"),
            audioURL: nil,
            folder: nil
        )
    }

    private func job(_ kind: MeetingFailure.Kind, event: String? = "Standup") -> ProcessingJob {
        ProcessingJob(
            session: RecordingSession(candidate: call(event: event), startedAt: .now),
            source: .recording(RecordingArtifacts(combinedURL: URL(filePath: "/tmp/a.m4a"), microphoneURL: nil, systemURL: nil)),
            state: .failed(message: MeetingFailure(kind).message)
        )
    }

    func testTheQuestionLeadsWithTheMeeting() {
        let named = SystemNotice.question(call(event: "Weekly Product Sync"))
        XCTAssertEqual(named.title, "Weekly Product Sync")
        XCTAssertEqual(named.body, "Record this call in Arc?")
        XCTAssertEqual(named.actions, [.record, .dontRecord])
        XCTAssertTrue(named.playsSound)

        let unnamed = SystemNotice.question(call())
        XCTAssertEqual(unnamed.title, "Arc Call")
        XCTAssertEqual(unnamed.body, "Record this call?")
    }

    // It says what there is to read, never "notes saved" when there are none.
    func testAFinishedMeetingSaysWhatExists() {
        let written = SystemNotice.finished(record())
        XCTAssertEqual(written.title, "Standup")
        XCTAssertEqual(written.body, "Your notes are ready.")
        XCTAssertEqual(written.actions, [.copyNotes])
        XCTAssertFalse(written.playsSound, "a routine success should not make a sound")

        let transcriptOnly = SystemNotice.finished(record(analysis: nil))
        XCTAssertEqual(transcriptOnly.body, "Your transcript is ready.")
        XCTAssertEqual(transcriptOnly.actions, [.copyTranscript])

        let failed = SystemNotice.finished(record(analysis: AnalysisPlaceholder.unavailable(MeetingFailure(.outOfCredits).message)))
        XCTAssertEqual(
            failed.body,
            "The transcript is ready, but the notes couldn’t be written because OpenRouter is out of credits."
        )
        XCTAssertEqual(failed.actions, [.fix(.addCredits), .tryAgain])
        XCTAssertTrue(failed.playsSound)

        let skipped = SystemNotice.finished(record(analysis: AnalysisPlaceholder.skipped))
        XCTAssertEqual(skipped.actions, [.fix(.addAPIKey), .tryAgain])
    }

    func testAFailureSaysWhyAndThatTheRecordingIsSafe() {
        let rejected = job(.keyRejected)
        let notice = SystemNotice.unfinished(rejected, failure: MeetingFailure(.keyRejected))
        XCTAssertEqual(notice.title, "Standup")
        XCTAssertEqual(
            notice.body,
            "It wasn’t transcribed because OpenRouter didn’t accept the API key. The recording is safe."
        )
        XCTAssertEqual(notice.actions, [.fix(.updateAPIKey), .tryAgain])
        XCTAssertEqual(notice.target, .unfinished(rejected.id))

        let half = SystemNotice.unfinished(job(.partialRecording), failure: MeetingFailure(.partialRecording))
        XCTAssertEqual(half.actions, [.transcribeAnyway])
    }

    // Two meetings that finish close together both stay readable.
    func testEveryMeetingHasItsOwnNotification() {
        XCTAssertNotEqual(SystemNotice.finished(record()).identifier, SystemNotice.finished(record()).identifier)
        XCTAssertEqual(SystemNotice.question(call()).identifier, SystemNotice.question(call(event: "Other")).identifier)
    }

    func testTheMicrophoneIsOnlyMentionedWhenSomethingIsWrong() throws {
        XCTAssertNil(SystemNotice.microphone(.on))
        XCTAssertNil(SystemNotice.microphone(.off), "switched off on purpose")
        XCTAssertNil(SystemNotice.microphone(.reconnecting))
        XCTAssertEqual(try XCTUnwrap(SystemNotice.microphone(.disconnected)).title, "Microphone Disconnected")
        XCTAssertEqual(try XCTUnwrap(SystemNotice.microphone(.notAllowed)).actions, [.fix(.allowMicrophone)])
    }

    func testARecordingThatCannotStartOffersTheFix() {
        let notice = SystemNotice.cannotRecord(.systemAudioOff)
        XCTAssertEqual(notice.title, "Can’t Record Yet")
        XCTAssertEqual(notice.actions, [.fix(.allowSystemAudio)])
        XCTAssertEqual(SystemNotice.cannotRecord(.noDisplay).actions, [])
    }

    // macOS shows no buttons for a category it hasn't been told about.
    func testEveryNoticeUsesAKnownSetOfButtons() {
        let known = Set(SystemNotice.actionSets.map(SystemNotice.category(for:)))
        var notices = [
            SystemNotice.question(call()),
            .callEnded(RecordingSession(candidate: call(), startedAt: .now)),
            .cannotRecord(.systemAudioOff), .cannotRecord(.noDisplay),
            .finished(record()), .finished(record(analysis: nil)),
            .notImported("board.txt", reason: "It couldn’t be read."),
        ]
        notices += [MicrophoneState.disconnected, .missing, .notAllowed].compactMap(SystemNotice.microphone)
        for kind in MeetingFailure.Kind.known {
            let failure = MeetingFailure(kind)
            notices.append(.unfinished(job(kind), failure: failure))
            notices.append(.finished(record(analysis: AnalysisPlaceholder.unavailable(failure.message))))
        }
        for notice in notices {
            XCTAssertTrue(known.contains(notice.category), notice.category)
        }
        XCTAssertEqual(known.count, SystemNotice.actionSets.count)
    }

    func testOnlyLiveMomentsDependOnTheScreen() {
        XCTAssertTrue(SystemNotice.question(call()).isLiveMoment)
        XCTAssertTrue(SystemNotice.callEnded(RecordingSession(candidate: call(), startedAt: .now)).isLiveMoment)
        XCTAssertFalse(SystemNotice.finished(record()).isLiveMoment)
        XCTAssertFalse(SystemNotice.unfinished(job(.offline), failure: MeetingFailure(.offline)).isLiveMoment)
    }

    // Live moments only need words when something is asked or wrong.
    func testOnlyQuestionsAndProblemsAreWorthALiveNotice() {
        let session = RecordingSession(candidate: call(), startedAt: .now)
        XCTAssertEqual(SystemNotice.live(.question(call()))?.topic, .question)
        XCTAssertEqual(SystemNotice.live(.callEnded(session))?.topic, .callEnded)
        XCTAssertEqual(SystemNotice.live(.cannotRecord(.systemAudioOff))?.topic, .capture)
        XCTAssertEqual(SystemNotice.live(.recording(session, microphone: .disconnected))?.topic, .microphone)
        for quiet: LiveMoment? in [
            nil, .starting(call()), .recording(session, microphone: .on), .recording(session, microphone: .off),
            .saving(session), .saved(next: "Writing notes…"),
        ] {
            XCTAssertNil(SystemNotice.live(quiet))
        }
    }

    // A notification can be clicked after the app has been quit.
    func testATargetSurvivesTheTripThroughTheNotification() {
        for target: SystemNotice.Target in [.meeting(UUID()), .unfinished(UUID()), .library] {
            XCTAssertEqual(SystemNotice.Target(text: target.text), target)
        }
        for text in ["", "meeting", "meeting/", "meeting/not-an-id", "library/\(UUID())", "settings"] {
            XCTAssertNil(SystemNotice.Target(text: text), text)
        }
    }
}

final class TranscriptParsingTests: XCTestCase {
    func testHeaderOnItsOwnLine() {
        let blocks = TranscriptView.parse("**Me** [0:05]\nHello there")
        XCTAssertEqual(blocks, [.init(speaker: "Me", timestamp: "0:05", text: "Hello there")])
    }

    // "**Name:** text" used to render only the name.
    func testUtteranceOnTheHeaderLineIsKept() {
        XCTAssertEqual(
            TranscriptView.parse("**Alex:** Let's start.\nAgenda first."),
            [.init(speaker: "Alex", timestamp: nil, text: "Let's start.\nAgenda first.")]
        )
        XCTAssertEqual(
            TranscriptView.parse("**Sam** [1:10] Sounds good"),
            [.init(speaker: "Sam", timestamp: "1:10", text: "Sounds good")]
        )
    }

    func testPlainParagraphsStayPlain() {
        XCTAssertEqual(TranscriptView.parse("Just text"), [.init(speaker: nil, timestamp: nil, text: "Just text")])
    }
}
