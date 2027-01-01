import Foundation
import Testing
@testable import MeetingRecorder

struct RecordedWeekTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.firstWeekday = 2
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()
    private let locale = Locale(identifier: "en_US")

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func record(_ start: Date, minutes: Double = 60) -> TranscriptRecord {
        TranscriptRecord(
            id: UUID(), title: "Sync", sourceApplication: "Zoom", startedAt: start, duration: minutes * 60,
            text: "", analysis: nil, cost: nil, attendees: [], markdownURL: URL(filePath: "/tmp/a.md"),
            audioURL: nil, folder: nil
        )
    }

    private func week(_ records: [TranscriptRecord], around date: Date, now: Date) -> RecordedWeek {
        RecordedWeek(records, around: date, now: now, calendar: calendar, locale: locale)
    }

    @Test func meetingsLieAtTheirHours() {
        let now = date(2027, 1, 1, 14)
        let week = week([
            record(date(2027, 1, 1, 11), minutes: 45),
            record(date(2026, 12, 28, 10, 30)),
            record(date(2026, 12, 28, 11), minutes: 5),
            record(date(2026, 12, 27, 11)),
        ], around: now, now: now)
        #expect(week.days.map { $0.blocks.count } == [2, 0, 0, 0, 1])
        let monday = week.days[0].blocks
        #expect(monday.map(\.begin) == [10.5, 11])
        // Too short for its name, so it takes more room than it was long.
        #expect(monday.map(\.end) == [11.5, 11.5])
        #expect(monday.map(\.place.lanes) == [2, 2])
        #expect(week.hours == 9...18)
        #expect(week.title == "Dec 28 – Jan 1")
        #expect(week.extent == "3 meetings, 1 h 50 min")
        #expect(week.isThisWeek)
    }

    @Test func theWeekendIsThereWhenItCounts() {
        let now = date(2027, 1, 1, 14)
        let saturday = week([record(date(2026, 12, 26, 7)), record(date(2026, 12, 25, 23, 30))], around: date(2026, 12, 23), now: now)
        #expect(saturday.days.count == 6)
        // Never past midnight.
        #expect(saturday.hours == 7...24)
        #expect(saturday.title == "Dec 21 – Dec 26")
        #expect(!saturday.isThisWeek)

        #expect(week([], around: date(2027, 1, 3, 9), now: date(2027, 1, 3, 9)).days.count == 6)
        #expect(week([], around: now, now: now).extent == "No meetings")
    }

    @Test func theClockOnTheWallCounts() {
        // Clocks go forward at 2 AM that Sunday.
        let now = date(2027, 3, 14, 12)
        #expect(week([record(date(2027, 3, 14, 10))], around: now, now: now).days.last?.blocks.first?.begin == 10)
    }

    @Test func thereIsNoWeekToCome() {
        let now = date(2027, 1, 1, 14)
        #expect(RecordedWeek.moved(now, by: 1, now: now, calendar: calendar) == now)
        #expect(RecordedWeek.moved(now, by: -1, now: now, calendar: calendar) == date(2026, 12, 25, 14))
    }
}
