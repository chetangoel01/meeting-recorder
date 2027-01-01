import Foundation
import Testing
@testable import MeetingRecorderPhone

struct MeetingFeedTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        calendar.firstWeekday = 2
        return calendar
    }()
    private let locale = Locale(identifier: "en_US")

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 11) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func record(_ title: String, _ start: Date, minutes: Double = 30, notes: String? = nil) -> TranscriptRecord {
        TranscriptRecord(
            id: UUID(), title: title, sourceApplication: "iPhone", startedAt: start, duration: minutes * 60,
            text: "", analysis: notes, cost: nil, attendees: [], markdownURL: URL(filePath: "/tmp/\(title).md"),
            audioURL: nil, folder: nil
        )
    }

    @Test func theLatestIsOnItsOwnAndTheRestGoesByWeek() {
        // A Friday.
        let now = date(2027, 1, 1, 14)
        let records = [
            record("Latest", date(2027, 1, 1)),
            record("Monday", date(2026, 12, 28, 0), minutes: 45),
            record("Sunday", date(2026, 12, 27, 23)),
            record("Last Monday", date(2026, 12, 21, 0)),
            record("Before", date(2026, 12, 20)),
            record("November", date(2026, 11, 3)),
        ]
        let feed = MeetingFeed(records, singlesOutLatest: true, now: now, calendar: calendar, locale: locale)
        #expect(feed.latest?.title == "Latest")
        #expect(feed.groups.map(\.title) == ["This Week", "Last Week", "December", "November"])
        #expect(feed.groups.map { $0.records.map(\.title) } == [["Monday"], ["Sunday", "Last Monday"], ["Before"], ["November"]])
        #expect(feed.groups.map(\.extent).prefix(2) == ["1 meeting, 45 min", "2 meetings, 1 h"])

        let found = MeetingFeed(records, singlesOutLatest: false, now: now, calendar: calendar, locale: locale)
        #expect(found.latest == nil)
        #expect(found.groups.first?.records.count == 2)
        #expect(MeetingFeed([], singlesOutLatest: true).latest == nil)
    }

    @Test func days() {
        let now = date(2027, 1, 1, 14)
        func day(_ date: Date) -> String { MeetingFeed.day(date, now: now, calendar: calendar, locale: locale) }
        #expect(day(date(2027, 1, 1, 0)) == "Today")
        #expect(day(date(2026, 12, 31)) == "Yesterday")
        #expect(day(date(2026, 12, 26)) == "Sat")
        #expect(day(date(2026, 12, 25)) == "Dec 25")
        #expect(day(date(2025, 12, 25)) == "Dec 25, 2025")
    }

    @Test func aDigestHasWhatIsToBeDoneAndStillOpen() {
        let digest = MeetingDigest(record("Sync", date(2027, 1, 1), notes: """
            ## Summary

            Setup takes **4 minutes**.

            ## Action items

            - [ ] Write the copy
            - [x] Set up the test

            ## Open questions

            - Does it go `away`?
                - By itself
            - Who decides?

            ## Key details

            - 21% stop
            """))
        #expect(digest.gist == "Setup takes 4 minutes.")
        #expect(digest.tasks.map(\.text) == ["Write the copy", "Set up the test"])
        #expect(digest.openTasks == 1)
        #expect(digest.questions == ["Does it go away?", "Who decides?"])

        let none = MeetingDigest(record("Sync", date(2027, 1, 1), notes: AnalysisPlaceholder.skipped))
        #expect(none.gist == nil && none.tasks.isEmpty && none.questions.isEmpty)
    }

    @Test func meetingsThatOverlapLieSideBySide() {
        typealias Place = DayLanes.Place
        #expect(DayLanes.places(for: []) == [])
        #expect(DayLanes.places(for: [9...10, 10...11]) == [Place(lane: 0, lanes: 1), Place(lane: 0, lanes: 1)])
        #expect(DayLanes.places(for: [9...11, 10...10.5, 10.5...12, 13...14]) == [
            Place(lane: 0, lanes: 2), Place(lane: 1, lanes: 2), Place(lane: 1, lanes: 2), Place(lane: 0, lanes: 1),
        ])
    }

    @Test func foldersLookDifferent() {
        let folders = (1...8).map { "Folder \($0)" }
        #expect(Set(FolderLook.colors(of: folders).values).count == 8)
        #expect(FolderLook.colors(of: folders + ["One more"]).count == 9)
        #expect(FolderLook.symbol(for: "Hiring 2027") == "person.badge.plus")
        #expect(FolderLook.symbol(for: "One on Ones") == "person.2")
        // Words, and not letters in the middle of one.
        #expect(FolderLook.symbol(for: "Steamboats") == "folder")
    }
}
