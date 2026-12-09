import XCTest
@testable import MeetingRecorder

final class SystemNoticeTests: XCTestCase {
    private let browserCall = MeetingCandidate(
        id: "browser:arc",
        appName: "Arc",
        bundleIdentifier: nil,
        processIdentifier: nil,
        trigger: .browser
    )

    private let calendarEvent = MeetingCandidate(
        id: "calendar:standup",
        appName: "Standup",
        bundleIdentifier: nil,
        processIdentifier: nil,
        trigger: .calendar
    )

    private func record(title: String = "Standup") -> TranscriptRecord {
        TranscriptRecord(
            id: UUID(),
            title: title,
            sourceApplication: "Arc",
            startedAt: .now,
            duration: 600,
            text: "…",
            analysis: nil,
            cost: nil,
            attendees: [],
            markdownURL: URL(filePath: "/tmp/standup.md"),
            audioURL: nil,
            folder: nil
        )
    }

    func testPromptAsksAQuestionAndNamesTheCall() throws {
        let notice = try XCTUnwrap(SystemNotice.forPhase(.prompt(browserCall)))
        XCTAssertEqual(notice.kind, .prompt)
        XCTAssertEqual(notice.title, "Record this meeting?")
        XCTAssertEqual(notice.body, "Arc call detected.")
        XCTAssertTrue(notice.playsSound)

        let calendar = try XCTUnwrap(SystemNotice.forPhase(.prompt(calendarEvent)))
        XCTAssertEqual(calendar.body, "Standup is starting.")
    }

    func testSavedNotesCarryTheRecordToOpen() throws {
        let saved = record()
        let notice = try XCTUnwrap(SystemNotice.forPhase(.completed(saved)))
        XCTAssertEqual(notice.kind, .saved)
        XCTAssertEqual(notice.body, "Standup")
        XCTAssertEqual(notice.recordID, saved.id)
        XCTAssertFalse(notice.playsSound, "a routine success should not make a sound")
    }

    func testOnlyFailuresWithAudioOfferARetry() throws {
        let withAudio = try XCTUnwrap(SystemNotice.forPhase(.failed(message: "Network", audioURL: URL(filePath: "/tmp/a.m4a"))))
        XCTAssertEqual(withAudio.kind, .failedRetryable)
        let withoutAudio = try XCTUnwrap(SystemNotice.forPhase(.failed(message: "Denied", audioURL: nil)))
        XCTAssertEqual(withoutAudio.kind, .failed)
        XCTAssertEqual(withoutAudio.body, "Denied")
    }

    // Ongoing work belongs to the menu bar item, not to a stream of banners.
    func testOngoingPhasesPostNothing() {
        let session = RecordingSession(candidate: browserCall, startedAt: .now)
        let quiet: [RecorderPhase] = [
            .idle, .preparing(browserCall), .recording(session), .saving,
            .transcribing(progress: 0.4), .analyzing,
        ]
        for phase in quiet {
            XCTAssertNil(SystemNotice.forPhase(phase), "\(phase)")
        }
    }

    // A newer result replaces the last one instead of stacking up.
    func testResultsShareOneSlotAndPromptsAnother() throws {
        let saved = try XCTUnwrap(SystemNotice.forPhase(.completed(record())))
        let failed = try XCTUnwrap(SystemNotice.forPhase(.failed(message: "x", audioURL: nil)))
        let prompt = try XCTUnwrap(SystemNotice.forPhase(.prompt(browserCall)))
        XCTAssertEqual(saved.identifier, failed.identifier)
        XCTAssertNotEqual(saved.identifier, prompt.identifier)
        XCTAssertEqual(SystemNotice.forRecordingWarning("Mic missing").identifier, "warning")
    }

    @MainActor
    func testOverlayDefaultsOnOnlyWithACameraHousing() {
        let suite = { UserDefaults(suiteName: "SystemNoticeTests-\(UUID().uuidString)")! }
        XCTAssertTrue(AppSettings(defaults: suite(), hasCameraHousing: true).showsNotchOverlay)
        XCTAssertFalse(AppSettings(defaults: suite(), hasCameraHousing: false).showsNotchOverlay)
    }

    func testOverlayTakesLiveMomentsAndNotificationsKeepResults() throws {
        let prompt = try XCTUnwrap(SystemNotice.forPhase(.prompt(browserCall)))
        let saved = try XCTUnwrap(SystemNotice.forPhase(.completed(record())))
        XCTAssertFalse(prompt.isPosted(withOverlay: true))
        XCTAssertTrue(prompt.isPosted(withOverlay: false))
        XCTAssertTrue(saved.isPosted(withOverlay: true))
        XCTAssertFalse(SystemNotice.forRecordingWarning("x").isPosted(withOverlay: true))
        // The overlay already announced the result; it goes quietly to
        // Notification Center instead of a second banner.
        XCTAssertFalse(saved.bannerShown(withOverlay: true))
        XCTAssertTrue(saved.bannerShown(withOverlay: false))
    }
}

final class MenuBarTimerTests: XCTestCase {
    func testElapsedTextReadsLikeAClock() {
        XCTAssertEqual(MenuBarIcon.elapsedText(0), "0:00")
        XCTAssertEqual(MenuBarIcon.elapsedText(65.9), "1:05")
        XCTAssertEqual(MenuBarIcon.elapsedText(3_725), "1:02:05")
        XCTAssertEqual(MenuBarIcon.elapsedText(-3), "0:00")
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
