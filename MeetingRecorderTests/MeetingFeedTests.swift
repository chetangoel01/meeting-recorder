import Foundation
import Testing
@testable import MeetingRecorder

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

    private func record(_ title: String, _ start: Date, minutes: Double = 30) -> TranscriptRecord {
        TranscriptRecord(
            id: UUID(), title: title, sourceApplication: "iPhone", startedAt: start, duration: minutes * 60,
            text: "", analysis: nil, cost: nil, attendees: [], markdownURL: URL(filePath: "/tmp/\(title).md"),
            audioURL: nil, folder: nil
        )
    }

    @Test func meetingsGoByWeekAndThenByMonth() {
        // A Friday.
        let now = date(2027, 1, 1, 14)
        let records = [
            record("Today", date(2027, 1, 1)),
            record("Monday", date(2026, 12, 28, 0), minutes: 45),
            record("Sunday", date(2026, 12, 27, 23)),
            record("Last Monday", date(2026, 12, 21, 0)),
            record("Before", date(2026, 12, 20)),
            record("November", date(2026, 11, 3)),
        ]
        let feed = MeetingFeed(records, now: now, calendar: calendar, locale: locale)
        #expect(feed.groups.map(\.title) == ["This Week", "Last Week", "December", "November"])
        #expect(feed.groups.map { $0.records.map(\.title) } == [
            ["Today", "Monday"], ["Sunday", "Last Monday"], ["Before"], ["November"],
        ])
        #expect(MeetingFeed([]).groups.isEmpty)
        #expect(MeetingFeed.extent(of: Array(records.prefix(2))) == "2 meetings, 1 h 15 min")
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

    // The summary first, then what is to be done, then what is still open.
    @Test func notesAreReadInTheOrderThatHelps() {
        let notes = NotesDocument(markdown: """
            ## Summary

            It went well.

            ## Key details

            - 21% stop

            ## Open questions

            - Who decides?

            ## Action items

            - [ ] Write the copy
            """)
        #expect(notes.sectionsToRead.map(\.first) == [
            .heading("Summary"), .heading("Action items"), .heading("Open questions"), .heading("Key details"),
        ])
        #expect(NotesDocument(markdown: "Just a line.").sectionsToRead == [[.paragraph("Just a line.")]])
        #expect(NotesDocument(markdown: "").sectionsToRead.isEmpty)
    }

    @Test func meetingsThatOverlapLieSideBySide() {
        typealias Place = DayLanes.Place
        #expect(DayLanes.places(for: []) == [])
        #expect(DayLanes.places(for: [9...10, 10...11]) == [Place(lane: 0, lanes: 1), Place(lane: 0, lanes: 1)])
        #expect(DayLanes.places(for: [9...11, 10...10.5, 10.5...12, 13...14]) == [
            Place(lane: 0, lanes: 2), Place(lane: 1, lanes: 2), Place(lane: 1, lanes: 2), Place(lane: 0, lanes: 1),
        ])
    }

    @Test func foldersHaveDifferentColours() {
        let folders = (1...8).map { "Folder \($0)" }
        #expect(Set(FolderLook.colors(of: folders).values).count == 8)
        #expect(FolderLook.colors(of: folders + ["One more"]).count == 9)
    }
}
