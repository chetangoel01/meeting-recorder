import XCTest
@testable import MeetingRecorder

final class MenuContentTests: XCTestCase {
    // December 23, 2026, 2:12 PM in New York.
    private let now = Date(timeIntervalSince1970: 1_798_053_120)

    private func candidate(_ app: String, event: String? = nil) -> MeetingCandidate {
        MeetingCandidate(
            id: "native:\(app)",
            appName: app,
            bundleIdentifier: nil,
            processIdentifier: nil,
            trigger: .nativeApp,
            event: event.map { MatchedCalendarEvent(title: $0, attendees: [], calendarName: nil) }
        )
    }

    private func menu(_ phase: RecorderPhase = .idle, _ change: (inout MenuContent) -> Void = { _ in }) -> MenuContent {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        var content = MenuContent(
            phase: phase,
            now: now,
            calendar: calendar,
            locale: Locale(identifier: "en_US")
        )
        change(&content)
        return content
    }

    private func job(_ app: String, _ state: ProcessingJob.State, event: String? = nil) -> ProcessingJob {
        ProcessingJob(
            session: RecordingSession(candidate: candidate(app, event: event), startedAt: now),
            source: .transcript(title: app, text: "words"),
            state: state
        )
    }

    private func queue(_ jobs: ProcessingJob...) -> ProcessingQueue {
        var queue = ProcessingQueue()
        jobs.forEach { queue.add($0) }
        return queue
    }

    private func titles(_ section: MenuSection?) -> [String] { section?.items.map(\.title) ?? [] }

    // Whatever is happening, the first item is what someone opened the menu
    // for.
    func testTheFirstItemIsWhatIsHappeningNow() throws {
        let sync = candidate("Arc", event: "Weekly Product Sync")
        let session = RecordingSession(candidate: sync, startedAt: now)
        XCTAssertEqual(menu().sections.first?.items.first?.command, .start)

        let question = try XCTUnwrap(menu(.prompt(sync)).sections.first)
        XCTAssertEqual(question.header, "Weekly Product Sync")
        XCTAssertEqual(question.items.map(\.command), [.record, .dontRecord])

        let recording = try XCTUnwrap(menu(.recording(session)).sections.first)
        XCTAssertEqual(recording.header, "Recording Weekly Product Sync")
        XCTAssertEqual(recording.items.map(\.command), [.stop, .toggleMicrophone, .toggleCallAudio])

        let ended = try XCTUnwrap(menu(.recording(session)) { $0.callEnded = true }.sections.first)
        XCTAssertEqual(ended.header, "Weekly Product Sync Has Ended")
        XCTAssertEqual(ended.items.map(\.command), [.stop, .keepRecording])
    }

    func testARecordingStartedByHandHasNoName() {
        let session = RecordingSession(candidate: .manual, startedAt: now)
        XCTAssertEqual(menu(.recording(session)).sections.first?.header, "Recording")
    }

    func testTheMicrophoneSaysWhatItRecords() {
        let session = RecordingSession(candidate: candidate("Zoom"), startedAt: now)
        func microphone(_ state: MicrophoneState) -> MenuItem? {
            menu(.recording(session)) {
                $0.sides.microphone = state
                $0.microphoneName = "MacBook Pro Microphone"
            }.sections.first?.items[1]
        }
        XCTAssertEqual(microphone(.on)?.detail, "MacBook Pro Microphone")
        XCTAssertEqual(microphone(.on)?.isOn, true)
        XCTAssertEqual(microphone(.off)?.detail, "Your voice isn’t being recorded")
        XCTAssertEqual(microphone(.off)?.isOn, false)
        XCTAssertEqual(microphone(.fallback)?.isOn, true, "it records, only not with the chosen one")
        XCTAssertEqual(microphone(.disconnected)?.detail, "Disconnected, only call audio is recorded")
        XCTAssertEqual(microphone(.disconnected)?.command, .toggleMicrophone)
        // The switch can't turn on what macOS doesn't allow.
        XCTAssertEqual(microphone(.notAllowed)?.command, .fix(.allowMicrophone))
    }

    func testTheCallsSideSaysWhatItRecords() {
        let session = RecordingSession(candidate: candidate("Zoom"), startedAt: now)
        func callAudio(_ state: CallAudioState) -> MenuItem? {
            menu(.recording(session)) { $0.sides.callAudio = state }.sections.first?.items[2]
        }
        XCTAssertNil(callAudio(.on)?.detail)
        XCTAssertEqual(callAudio(.on)?.command, .toggleCallAudio)
        XCTAssertEqual(callAudio(.off)?.isOn, false)
        XCTAssertEqual(callAudio(.reconnecting)?.isOn, true, "that's over in a moment")
        XCTAssertEqual(callAudio(.silent)?.detail, "Not allowed, only your voice is recorded")
        XCTAssertEqual(callAudio(.silent)?.command, .fix(.allowSystemAudio))
        XCTAssertEqual(callAudio(.lost)?.isOn, false)
    }

    func testASecondCallIsOfferedWhileRecording() {
        let session = RecordingSession(candidate: candidate("Arc"), startedAt: now)
        let content = menu(.recording(session)) { $0.otherCall = candidate("Zoom") }
        XCTAssertEqual(content.sections[1].header, "Zoom Call Detected")
        XCTAssertEqual(content.sections[1].items, [
            MenuItem(title: "Stop and Record Zoom Call", command: .stopAndRecordOtherCall),
        ])
    }

    func testMissingSetupComesFirstAndOpensItsOwnFix() {
        let content = menu {
            $0.systemAudio = .denied
            $0.microphoneAccess = .notAsked
            $0.hasAPIKey = false
        }
        XCTAssertEqual(content.sections[0].header, "Finish Setting Up")
        XCTAssertEqual(content.sections[0].items.map(\.command), [
            .fix(.allowSystemAudio), .fix(.allowMicrophone), .fix(.signIn),
        ])
        XCTAssertEqual(content.sections[1].items, [MenuItem(title: "Start Recording", command: .start)])
        // Someone who refused the microphone has decided.
        XCTAssertEqual(menu { $0.microphoneAccess = .denied }.sections.first?.items.first?.command, .start)
    }

    func testARecordingDoesNotWaitForTheSetup() {
        func first(_ phase: RecorderPhase, systemAudio: AccessState = .allowed) -> String? {
            menu(phase) {
                $0.systemAudio = systemAudio
                $0.hasAPIKey = false
            }.sections[0].items.first?.title
        }
        let session = RecordingSession(candidate: candidate("Zoom"), startedAt: now)

        XCTAssertEqual(first(.recording(session)), "Stop Recording")
        XCTAssertEqual(first(.prompt(candidate("Zoom"))), "Record This Meeting")
        // macOS asks as soon as the recording starts. After a refusal, only
        // System Settings can put it right.
        XCTAssertEqual(first(.prompt(candidate("Zoom")), systemAudio: .notAsked), "Record This Meeting")
        XCTAssertEqual(first(.prompt(candidate("Zoom")), systemAudio: .denied), "Allow System Audio Recording…")
        XCTAssertEqual(first(.idle), "Sign In to OpenRouter…")
    }

    // The icon warns, so the menu has to say about what.
    func testAProblemSaysWhatHappened() {
        let content = menu(.cannotRecord(.noCallAudio)) { $0.hasAPIKey = false }
        XCTAssertEqual(content.sections[0].header, "Recording Didn’t Start")
        XCTAssertEqual(content.sections[0].items, [
            MenuItem(title: "No call audio arrived", isEnabled: false),
            MenuItem(title: "Start Recording", command: .start),
        ])
        XCTAssertEqual(content.sections[1].header, "Finish Setting Up")
    }

    func testAllowingSystemAudioIsAskedForOnce() {
        func menuAfterRefusal(_ systemAudio: AccessState) -> [MenuSection] {
            menu(.cannotRecord(.systemAudioOff)) { $0.systemAudio = systemAudio }.sections
        }
        let setup = menuAfterRefusal(.denied)
        XCTAssertEqual(setup[0].header, "Finish Setting Up")
        XCTAssertEqual(titles(setup[1]), ["Start Recording"])
        // It was allowed the last time, and macOS asks again, for example
        // after an update of the app.
        let refused = menuAfterRefusal(.allowed)
        XCTAssertEqual(titles(refused[0]), ["System audio is off", "Open System Settings…", "Start Recording"])
    }

    func testProgressNamesTheMeetingAndCountsTheRest() {
        let content = menu {
            $0.queue = queue(job("Zoom", .transcribing(progress: 0.42)), job("Arc", .queued), job("Webex", .queued))
        }
        let section = content.sections.first { $0.header == "In Progress" }
        XCTAssertEqual(section?.items.first?.detail, "Transcribing")
        XCTAssertEqual(section?.items.first?.badge, "42%")
        XCTAssertEqual(section?.items.last?.title, "2 More Waiting")
    }

    // The same rejected key can fail every meeting of a day. Its fix is one
    // item, not one per meeting.
    func testFailuresSayWhyAndShareTheirFix() throws {
        let rejected = MeetingFailure(.keyRejected).message
        let content = menu {
            $0.queue = queue(
                job("Zoom", .failed(message: rejected), event: "Design Review"),
                job("Arc", .failed(message: rejected), event: "Weekly Product Sync")
            )
        }
        let section = try XCTUnwrap(content.sections.first { $0.header == "Needs Attention" })
        XCTAssertEqual(titles(section), ["Weekly Product Sync", "Design Review", "Update API Key…", "Try All Again"])
        XCTAssertEqual(section.items[0].detail, "OpenRouter didn’t accept the API key")

        let one = menu { $0.queue = queue(job("Zoom", .failed(message: MeetingFailure(.timedOut).message))) }
        XCTAssertEqual(one.sections.first { $0.header == "Needs Attention" }?.items.last?.title, "Try Again")
        let half = menu { $0.queue = queue(job("Zoom", .failed(message: MeetingFailure(.partialRecording).message))) }
        XCTAssertEqual(half.sections.first { $0.header == "Needs Attention" }?.items.last?.title, "Transcribe Anyway")
    }

    func testAMissingKeyIsAskedForOnce() {
        let content = menu {
            $0.hasAPIKey = false
            $0.queue = queue(job("Zoom", .failed(message: MeetingFailure(.keyMissing).message)))
        }
        let items = content.sections.flatMap(\.items)
        XCTAssertEqual(items.filter { $0.command == .fix(.signIn) }.count, 1)
        XCTAssertFalse(items.contains { $0.command == .tryAgain }, "it could only fail again")
    }

    func testRecentMeetingsSayWhenAndHowLong() throws {
        let content = menu {
            $0.recent = [
                RecentMeeting(id: UUID(), title: "Standup", startedAt: now, duration: 1_900, isNew: true),
                RecentMeeting(id: UUID(), title: "Retro", startedAt: now.addingTimeInterval(-86_400), duration: 20),
                RecentMeeting(id: UUID(), title: "Imported", startedAt: now.addingTimeInterval(-3 * 86_400), duration: 0),
                RecentMeeting(id: UUID(), title: "Older", startedAt: now.addingTimeInterval(-9 * 86_400), duration: 60),
            ]
        }
        let section = try XCTUnwrap(content.sections.first { $0.header == "Recent Meetings" })
        XCTAssertEqual(section.items.map { $0.detail?.replacingOccurrences(of: "\u{202F}", with: " ") }, [
            "2:12 PM · 31 min", "Yesterday · under 1 min", "Dec 20",
        ])
        XCTAssertEqual(section.items.map(\.badge), ["New", nil, nil])
    }

    func testWhileRecordingTheMenuIsForTheRecording() {
        let session = RecordingSession(candidate: candidate("Zoom"), startedAt: now)
        let content = menu(.recording(session)) {
            $0.recent = [RecentMeeting(id: UUID(), title: "Standup", startedAt: now, duration: 60)]
        }
        XCTAssertNil(content.sections.first { $0.header == "Recent Meetings" })
    }

    func testLongTitlesNeverMakeTheMenuWide() {
        let long = "Quarterly business review with the whole platform organisation"
        XCTAssertEqual(MenuContent.shortened(long).count, 38)
        XCTAssertTrue(MenuContent.shortened(long).hasSuffix("…"))
        XCTAssertEqual(MenuContent.shortened("Standup"), "Standup")
    }
}
