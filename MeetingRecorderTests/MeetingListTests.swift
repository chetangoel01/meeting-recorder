import Foundation
import XCTest
@testable import MeetingRecorder

final class MeetingListTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        return calendar
    }()
    private let locale = Locale(identifier: "en_US")

    private func date(_ month: Int, _ day: Int, _ hour: Int = 14, _ minute: Int = 25, year: Int = 2026) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func record(
        _ title: String,
        at date: Date,
        folder: String? = nil,
        duration: TimeInterval = 1_920,
        text: String = "",
        attendees: [String] = [],
        analysis: String? = "## Summary\n\nNotes.",
        id: UUID = UUID()
    ) -> TranscriptRecord {
        TranscriptRecord(
            id: id,
            title: title,
            sourceApplication: "Zoom",
            startedAt: date,
            duration: duration,
            text: text,
            analysis: analysis,
            cost: nil,
            attendees: attendees,
            markdownURL: URL(filePath: "/tmp/\(title).md"),
            audioURL: nil,
            folder: folder
        )
    }

    private func job(
        _ app: String,
        state: ProcessingJob.State,
        at start: Date? = nil,
        id: UUID = UUID()
    ) -> ProcessingJob {
        let session = RecordingSession(
            candidate: MeetingCandidate(
                id: "native:\(app)", appName: app, bundleIdentifier: nil, processIdentifier: nil, trigger: .nativeApp
            ),
            startedAt: start ?? date(12, 23)
        )
        return ProcessingJob(id: id, session: session, source: .transcript(title: app, text: "words"), state: state)
    }

    private func queue(_ jobs: ProcessingJob...) -> ProcessingQueue {
        var queue = ProcessingQueue()
        jobs.forEach { queue.add($0) }
        return queue
    }

    private func list(
        _ records: [TranscriptRecord],
        queue: ProcessingQueue = ProcessingQueue(),
        scope: LibraryScope = .all,
        search: String = ""
    ) -> MeetingList {
        MeetingList(records: records, queue: queue, scope: scope, search: search)
    }

    func testMeetingsAreGroupedByDayAndThenByMonth() {
        let list = list([
            record("Later today", at: date(12, 23, 18, 0)),
            record("Product sync", at: date(12, 23)),
            record("Midnight", at: date(12, 23, 0, 0)),
            record("Critique", at: date(12, 22, 23, 59)),
            record("Arc", at: date(12, 21)),
            record("A week ago", at: date(12, 16, 0, 0)),
            record("Earlier this month", at: date(12, 15, 23, 59)),
            record("November", at: date(11, 30)),
            record("Last year", at: date(12, 30, year: 2025)),
        ])

        let groups = list.groups(now: date(12, 23, 15, 0), calendar: calendar, locale: locale)

        XCTAssertEqual(groups.map(\.title), [
            "Today", "Yesterday", "Previous 7 Days", "December", "November", "December 2025",
        ])
        XCTAssertEqual(groups.map(\.records.count), [3, 1, 2, 1, 1, 1])
        XCTAssertEqual(list.count, 9)
    }

    func testRowsSayWhatTheirGroupLeavesOpen() {
        func detail(_ record: TranscriptRecord, showsFolder: Bool = true) -> String {
            MeetingList.detail(
                of: record, showsFolder: showsFolder, now: date(12, 23, 15, 0), calendar: calendar, locale: locale
            ).replacingOccurrences(of: "\u{202F}", with: " ")
        }

        XCTAssertEqual(detail(record("Sync", at: date(12, 23), folder: "Product")), "2:25 PM · 32 min · Product")
        XCTAssertEqual(detail(record("Sync", at: date(12, 22), folder: "Product"), showsFolder: false), "2:25 PM · 32 min")
        XCTAssertEqual(detail(record("Sync", at: date(12, 17))), "Thursday · 32 min")
        XCTAssertEqual(detail(record("Sync", at: date(12, 3))), "Dec 3 · 32 min")
        XCTAssertEqual(detail(record("Sync", at: date(3, 14, year: 2025))), "Mar 14, 2025 · 32 min")
        // An imported transcript has no length.
        XCTAssertEqual(detail(record("Text", at: date(12, 3), duration: 0)), "Dec 3 · Zoom")
        XCTAssertEqual(detail(record("Text", at: date(12, 3), folder: "Old", duration: 0)), "Dec 3 · Old")
    }

    // The line below a name in the list.
    func testTheGistIsHowTheNotesBegin() {
        func gist(_ notes: String?) -> String? {
            record("Sync", at: date(12, 23), analysis: notes).gist
        }

        XCTAssertEqual(gist("## Summary\n\nSetup takes **4 minutes**.\nIt took nine.\n\nMore."), "Setup takes 4 minutes. It took nine.")
        XCTAssertEqual(gist("## Action items\n\n- [ ] Write the copy\n\n## Decisions\n\n- Keep `v1`"), "Keep v1")
        XCTAssertNil(gist("## Summary"))
        XCTAssertNil(gist(nil))
    }

    func testUnfinishedMeetingsComeFirst() {
        let failed = job("Zoom", state: .failed(message: "OpenRouter returned 401: bad key"))
        let newerFailure = job("Teams", state: .failed(message: "OpenRouter returned 402: no credits"))
        let waiting = job("Webex", state: .queued)
        let running = job("Arc", state: .transcribing(progress: 0.4))
        let finished = record("Product sync", at: date(12, 23))
        let list = list([finished], queue: queue(failed, waiting, newerFailure, running))

        XCTAssertEqual(list.needsAttention.map(\.id), [newerFailure.id, failed.id])
        XCTAssertEqual(list.inProgress.map(\.id), [running.id, waiting.id])
        XCTAssertEqual(list.order, [newerFailure.id, failed.id, running.id, waiting.id, finished.id])
        XCTAssertEqual(list.count, 5)
        XCTAssertEqual(list.first, finished.id, "the latest meeting is the first to select")
    }

    // While its notes are being written, the saved transcript is on disk and
    // the meeting is still in the queue. It has one ID and one row.
    func testAMeetingIsListedOnce() {
        let meeting = job("Zoom", state: .analyzing)
        let saved = record("Zoom Call", at: date(12, 23), id: meeting.id)

        let during = list([saved], queue: queue(meeting))
        XCTAssertEqual(during.order, [meeting.id])
        XCTAssertEqual(during.count, 1)

        let after = list([saved])
        XCTAssertEqual(after.order, [meeting.id])
        XCTAssertEqual(after.count, 1)
    }

    // A retry goes to the back of the line. When it fails again, the meeting
    // is where it was.
    func testAFailureKeepsItsPlaceWhenARetryFailsToo() {
        let refused = ProcessingJob.State.failed(message: "OpenRouter returned 401: bad key")
        let early = job("Zoom", state: refused, at: date(12, 23, 9, 0))
        let late = job("Teams", state: refused, at: date(12, 23, 11, 0))
        var queue = queue(early, late)
        XCTAssertEqual(list([], queue: queue).needsAttention.map(\.id), [late.id, early.id])

        queue.retry(early.id)
        queue.setState(early.id, refused)
        XCTAssertEqual(queue.jobs.map(\.id), [late.id, early.id])
        XCTAssertEqual(list([], queue: queue).needsAttention.map(\.id), [late.id, early.id])
    }

    func testTheCountIsWhatEachListShows() {
        let running = job("Zoom", state: .analyzing)
        let records = [
            record("Northwind", at: date(12, 20), folder: "Customers"),
            record("1:1", at: date(12, 17)),
            // Its transcript is saved, its notes aren't written yet.
            record("Zoom Call", at: date(12, 23), id: running.id),
        ]
        let queue = queue(running, job("Arc", state: .queued))

        for (scope, count) in [(LibraryScope.all, 4), (.unfiled, 1), (.folder("Customers"), 1), (.folder("Old"), 0)] {
            XCTAssertEqual(list(records, queue: queue, scope: scope).count, count, scope.title)
        }
    }

    func testFoldersOnlyListTheirMeetings() {
        let filed = record("Northwind", at: date(12, 20), folder: "Customers")
        let unfiled = record("1:1", at: date(12, 17))
        let queue = queue(job("Zoom", state: .queued))

        XCTAssertEqual(list([filed, unfiled], queue: queue, scope: .folder("Customers")).order, [filed.id])
        XCTAssertEqual(list([filed, unfiled], queue: queue, scope: .unfiled).order, [unfiled.id])
        XCTAssertTrue(list([unfiled], queue: queue, scope: .folder("Customers")).isEmpty)
    }

    func testSearchLooksEverywhere() {
        let title = record("Café review", at: date(12, 23))
        let spoken = record("1:1", at: date(12, 22), text: "**Them** [0:10]\nThe cafe was closed.")
        let attendee = record("Sync", at: date(12, 21), attendees: ["Ana Cafe"])
        let other = record("Budget", at: date(12, 20))
        let unfinished = job("Cafe Call", state: .queued)
        let list = list([title, spoken, attendee, other], queue: queue(unfinished, job("Zoom", state: .queued)), search: " cafe ")

        XCTAssertEqual(list.order, [unfinished.id, title.id, spoken.id, attendee.id])
    }

    func testLengthsAreInHoursAndMinutes() {
        let lengths: [(TimeInterval, String?)] = [
            (0, nil), (20, "under 1 min"), (60, "1 min"), (3_599, "59 min"), (3_600, "1 h"), (11_650, "3 h 14 min"),
        ]
        for (duration, text) in lengths { XCTAssertEqual(MeetingLength.text(duration), text) }
    }

    func testSelectionMovesToTheNextMeetingAndThenBack() {
        let records = [
            record("One", at: date(12, 23)), record("Two", at: date(12, 22)), record("Three", at: date(12, 21)),
        ]
        let list = list(records)

        XCTAssertEqual(list.neighbor(of: records[0].id), records[1].id)
        XCTAssertEqual(list.neighbor(of: records[2].id), records[1].id)
        XCTAssertNil(self.list([records[0]]).neighbor(of: records[0].id))

        // The arrow keys.
        XCTAssertEqual(list.next(to: nil, by: 1), records[0].id)
        XCTAssertEqual(list.next(to: records[0].id, by: 1), records[1].id)
        XCTAssertEqual(list.next(to: records[1].id, by: -1), records[0].id)
        XCTAssertNil(list.next(to: records[0].id, by: -1))
        XCTAssertNil(list.next(to: records[2].id, by: 1))
    }
}
