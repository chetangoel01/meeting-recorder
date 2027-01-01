import Foundation

// One week of meetings, each at its hour and as long as it was.
struct RecordedWeek {
    struct Block: Identifiable {
        let record: TranscriptRecord
        // In hours since midnight.
        let begin: Double
        let end: Double
        let place: DayLanes.Place
        var id: UUID { record.id }
    }

    struct Day: Identifiable {
        let date: Date
        let blocks: [Block]
        var id: Date { date }
    }

    // Saturday and Sunday only when there is something on them, or it is one.
    let days: [Day]
    // The usual day, and whatever else was recorded.
    let hours: ClosedRange<Int>
    // "Dec 28 – Jan 1".
    let title: String
    // "8 meetings, 5 h 15 min".
    let extent: String
    let isThisWeek: Bool

    init(
        _ records: [TranscriptRecord],
        around date: Date,
        now: Date = .now,
        // How much room a block needs at least, in hours.
        shortest: Double = 0.5,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) {
        let week = calendar.dateInterval(of: .weekOfYear, for: date) ?? DateInterval(start: date, duration: 0)
        let records = records.filter { $0.startedAt >= week.start && $0.startedAt < week.end }
            .sorted { $0.startedAt < $1.startedAt }

        days = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: week.start) }.compactMap { day in
            let recorded = records.filter { calendar.isDate($0.startedAt, inSameDayAs: day) }
            if recorded.isEmpty, calendar.isDateInWeekend(day), !calendar.isDate(day, inSameDayAs: now) { return nil }
            let spans = recorded.map { record in
                // By the clock on the wall, also when it was put forward that day.
                let time = calendar.dateComponents([.hour, .minute], from: record.startedAt)
                let begin = Double(time.hour ?? 0) + Double(time.minute ?? 0) / 60
                // A meeting past midnight ends with its day.
                return begin...max(begin, min(24, begin + max(record.duration / 3600, shortest)))
            }
            let places = DayLanes.places(for: spans)
            return Day(date: day, blocks: recorded.indices.map {
                Block(record: recorded[$0], begin: spans[$0].lowerBound, end: spans[$0].upperBound, place: places[$0])
            })
        }

        let blocks = days.flatMap(\.blocks)
        hours = min(9, Int(blocks.map(\.begin).min() ?? 9))...max(18, Int((blocks.map(\.end).max() ?? 18).rounded(.up)))
        extent = records.isEmpty ? "No meetings" : MeetingFeed.extent(of: records)
        isThisWeek = calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear)

        let first = days.first?.date ?? week.start, last = days.last?.date ?? week.start
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).day()
        if !MeetingFeed.isClear(first, now: now) { style = style.year() }
        title = "\(first.formatted(style)) – \(last.formatted(style))"
    }

    // Never a week that is still to come.
    static func moved(_ date: Date, by weeks: Int, now: Date = .now, calendar: Calendar = .current) -> Date {
        min(calendar.date(byAdding: .weekOfYear, value: weeks, to: date) ?? date, now)
    }
}
