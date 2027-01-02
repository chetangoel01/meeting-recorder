import Foundation

// The finished meetings the way the iPhone shows them: the latest on its own,
// and the others by week, then by month.
struct MeetingFeed {
    struct Group: Identifiable, Equatable {
        let title: String
        let records: [TranscriptRecord]
        var id: String { title }

        // "8 meetings, 5 h 15 min".
        var extent: String { MeetingFeed.extent(of: records) }
    }

    let latest: TranscriptRecord?
    let groups: [Group]

    // What a search finds is all worth the same, so nothing stands out there.
    init(_ records: [TranscriptRecord], singlesOutLatest: Bool, now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) {
        latest = singlesOutLatest ? records.first : nil
        var groups: [Group] = []
        var title = ""
        var members: [TranscriptRecord] = []
        for record in records.dropFirst(latest == nil ? 0 : 1) {
            let week = Self.title(for: record.startedAt, now: now, calendar: calendar, locale: locale)
            if week != title {
                if !members.isEmpty { groups.append(Group(title: title, records: members)) }
                title = week
                members = []
            }
            members.append(record)
        }
        if !members.isEmpty { groups.append(Group(title: title, records: members)) }
        self.groups = groups
    }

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

// What a list can say about a meeting before it is opened.
struct MeetingDigest: Equatable {
    let gist: String?
    let tasks: [NotesDocument.Task]
    let questions: [String]

    var openTasks: Int { tasks.count { !$0.isDone } }

    init(_ record: TranscriptRecord) {
        gist = record.gist
        var tasks: [NotesDocument.Task] = []
        var questions: [String] = []
        var isInQuestions = false
        for block in NotesDocument(markdown: record.readableNotes).blocks {
            switch block {
            case let .heading(text): isInQuestions = Self.isAboutQuestions(text)
            case let .task(task, _): tasks.append(task)
            case let .bullet(text, level) where isInQuestions && level == 0,
                 let .numbered(text, _, level) where isInQuestions && level == 0:
                questions.append(InlineMarkdown.plain(text))
            default: continue
            }
        }
        self.tasks = tasks
        self.questions = questions
    }

    // The instructions for the notes can be changed, so this is a guess.
    static func isAboutQuestions(_ heading: String) -> Bool {
        let words = InlineMarkdown.plain(heading).lowercased()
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
