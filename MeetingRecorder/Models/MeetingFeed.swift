import Foundation

// The finished meetings the way the Mac lists them: by week, then by month.
// The iPhone's list goes by day (`MeetingList.groups`).
struct MeetingFeed {
    struct Group: Identifiable, Equatable {
        let title: String
        let records: [TranscriptRecord]
        var id: String { title }
    }

    let groups: [Group]

    init(_ records: [TranscriptRecord], now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) {
        groups = Self.grouped(records) { Self.title(for: $0, now: now, calendar: calendar, locale: locale) }
    }

    // One group for each run of meetings with the same title.
    static func grouped(_ records: [TranscriptRecord], title: (Date) -> String) -> [Group] {
        var groups: [Group] = []
        var current = ""
        var members: [TranscriptRecord] = []
        for record in records {
            let next = title(record.startedAt)
            if next != current {
                if !members.isEmpty { groups.append(Group(title: current, records: members)) }
                current = next
                members = []
            }
            members.append(record)
        }
        if !members.isEmpty { groups.append(Group(title: current, records: members)) }
        return groups
    }

    // "8 meetings, 5 h 15 min".
    static func extent(of records: [TranscriptRecord]) -> String {
        let count = records.count == 1 ? "1 meeting" : "\(records.count) meetings"
        return [count, MeetingLength.text(records.reduce(0) { $0 + $1.duration })].compactMap { $0 }.joined(separator: ", ")
    }

    private static func title(for date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        if let week = calendar.dateInterval(of: .weekOfYear, for: now)?.start,
           let before = calendar.date(byAdding: .weekOfYear, value: -1, to: week) {
            if date >= week { return "This Week" }
            if date >= before { return "Last Week" }
        }
        let month = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).month(.wide)
        return date.formatted(isClear(date, now: now) ? month : month.year())
    }

    // "Yesterday · 45 min".
    static func when(_ record: TranscriptRecord) -> String {
        [day(record.startedAt), MeetingLength.text(record.duration)].compactMap { $0 }.joined(separator: " · ")
    }

    // "Today", "Yesterday", "Wed" or "Dec 3".
    static func day(_ date: Date, now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let today = calendar.startOfDay(for: now)
        func daysAgo(_ days: Int) -> Date { calendar.date(byAdding: .day, value: -days, to: today) ?? today }
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        // An imported file can carry a date that is still to come.
        if date >= today { return "Today" }
        if date >= daysAgo(1) { return "Yesterday" }
        // A week ago, the weekday would be today's.
        if date >= daysAgo(6) { return date.formatted(style.weekday(.abbreviated)) }
        let day = style.month(.abbreviated).day()
        return date.formatted(isClear(date, now: now) ? day : day.year())
    }

    // In January, nobody wonders which December is meant.
    static func isClear(_ date: Date, now: Date = .now) -> Bool {
        now.timeIntervalSince(date) < 300 * 24 * 3600
    }
}

extension NotesDocument {
    // Each starts with its heading. What is to be done and what is still open
    // come right after the first. The file keeps its own order.
    var sectionsToRead: [[Block]] {
        let sections = blocks.reduce(into: [[Block]]()) { sections, block in
            if case .heading = block {
                sections.append([block])
            } else if sections.isEmpty {
                sections.append([block])
            } else {
                sections[sections.count - 1].append(block)
            }
        }
        guard let first = sections.first else { return [] }
        let rest = sections.dropFirst()
        func rank(_ blocks: [Block]) -> Int {
            if blocks.contains(where: { if case .task = $0 { true } else { false } }) { return 0 }
            return Self.isAboutQuestions(blocks) ? 1 : 2
        }
        return [first] + (0...2).flatMap { place in rest.filter { rank($0) == place } }
    }

    static func isAboutQuestions(_ blocks: [Block]) -> Bool {
        guard case let .heading(text) = blocks.first else { return false }
        // The instructions for the notes can be changed, so this is a guess.
        let words = InlineMarkdown.plain(text).lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return ["open questions", "open question", "questions", "unresolved questions", "still open"].contains(words)
    }
}

// Recordings that overlap lie side by side, like in a calendar.
enum DayLanes {
    struct Place: Equatable {
        let lane: Int
        let lanes: Int
    }

    // The spans are in the order they begin.
    static func places(for spans: [ClosedRange<Double>]) -> [Place] {
        var places: [Place] = []
        var cluster: [Int] = []
        // Where each lane of this cluster is free again.
        var ends: [Double] = []
        func close() {
            places += cluster.map { Place(lane: $0, lanes: ends.count) }
            cluster = []
            ends = []
        }
        for span in spans {
            if ends.allSatisfy({ $0 <= span.lowerBound }) { close() }
            let lane = ends.firstIndex { $0 <= span.lowerBound } ?? ends.count
            if lane == ends.count { ends.append(span.upperBound) } else { ends[lane] = span.upperBound }
            cluster.append(lane)
        }
        close()
        return places
    }
}
