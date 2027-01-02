import Foundation

// Which meetings the library's sidebar has picked.
enum LibraryScope: Hashable, Sendable {
    case all
    case unfiled
    case folder(String)

    var title: String {
        switch self {
        case .all: "All Meetings"
        case .unfiled: "Unfiled"
        case let .folder(name): name
        }
    }

    func contains(_ record: TranscriptRecord) -> Bool {
        switch self {
        case .all: true
        case .unfiled: record.folder == nil
        case let .folder(name): record.folder == name
        }
    }
}

// What the library's list shows: first the meetings that aren't finished,
// then the finished ones by day, the way Notes groups them.
//
// A meeting has one ID from its recording to its notes. While it's in the
// queue it is listed as unfinished, also when its transcript is already
// saved, so it never appears twice.
struct MeetingList {
    struct Group: Identifiable {
        let title: String
        let records: [TranscriptRecord]
        var id: String { title }
    }

    // The newest first, like the meetings below them.
    let needsAttention: [ProcessingJob]
    // In the order they will be done.
    let inProgress: [ProcessingJob]
    let groups: [Group]

    init(
        records: [TranscriptRecord],
        queue: ProcessingQueue,
        scope: LibraryScope = .all,
        search: String = "",
        now: Date = .now,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) {
        let search = search.trimmingCharacters(in: .whitespacesAndNewlines)

        // Unfinished meetings have no folder yet, so they belong to the
        // library as a whole.
        func isListed(_ job: ProcessingJob) -> Bool {
            scope == .all && (search.isEmpty || Self.contains(job.title, search))
        }
        needsAttention = queue.failed.filter(isListed)
        let waiting = queue.jobs.filter { $0.failure == nil && isListed($0) }
        inProgress = waiting.filter(\.state.isRunning) + waiting.filter { !$0.state.isRunning }

        var groups: [Group] = []
        var title = ""
        var members: [TranscriptRecord] = []
        for record in Self.finished(records, queue: queue)
        where scope.contains(record) && (search.isEmpty || Self.matches(record, search)) {
            let day = Self.groupTitle(for: record.startedAt, now: now, calendar: calendar, locale: locale)
            if day != title {
                if !members.isEmpty { groups.append(Group(title: title, records: members)) }
                title = day
                members = []
            }
            members.append(record)
        }
        if !members.isEmpty { groups.append(Group(title: title, records: members)) }
        self.groups = groups
    }

    static func finished(_ records: [TranscriptRecord], queue: ProcessingQueue) -> [TranscriptRecord] {
        let unfinished = Set(queue.jobs.map(\.id))
        return records.filter { !unfinished.contains($0.id) }
    }

    var isEmpty: Bool { order.isEmpty }

    // Everything that can be selected, from top to bottom.
    var order: [UUID] {
        needsAttention.map(\.id) + inProgress.map(\.id) + groups.flatMap { $0.records.map(\.id) }
    }

    // The number under the title is the number of rows, so it never says
    // "0 meetings" above one that waits for its notes.
    var count: Int { order.count }

    // The same number for the sidebar, without making a list for each folder.
    static func count(in scope: LibraryScope, finished: [TranscriptRecord], queue: ProcessingQueue) -> Int {
        finished.count(where: scope.contains) + (scope == .all ? queue.jobs.count : 0)
    }

    // What to open when nothing was asked for: the latest meeting.
    var first: UUID? { groups.first?.records.first?.id ?? order.first }

    // What to select once this meeting has left the list.
    func neighbor(of id: UUID) -> UUID? {
        let order = order
        guard let index = order.firstIndex(of: id) else { return first }
        if index + 1 < order.count { return order[index + 1] }
        return index > 0 ? order[index - 1] : nil
    }

    // MARK: - Search

    private static func matches(_ record: TranscriptRecord, _ search: String) -> Bool {
        contains(record.title, search)
            || contains(record.analysis ?? "", search)
            || contains(record.ownNotes ?? "", search)
            || contains(record.text, search)
            || record.attendees.contains { contains($0, search) }
    }

    private static func contains(_ text: String, _ search: String) -> Bool {
        text.range(of: search, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    // MARK: - Dates

    private enum Age {
        case today, yesterday, thisWeek, older

        init(_ date: Date, now: Date, calendar: Calendar) {
            let today = calendar.startOfDay(for: now)
            func daysAgo(_ days: Int) -> Date { calendar.date(byAdding: .day, value: -days, to: today) ?? today }
            // An imported file can carry a date that is still to come.
            if date >= today {
                self = .today
            } else if date >= daysAgo(1) {
                self = .yesterday
            } else if date >= daysAgo(7) {
                self = .thisWeek
            } else {
                self = .older
            }
        }
    }

    private static func groupTitle(for date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        switch Age(date, now: now, calendar: calendar) {
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .thisWeek: return "Previous 7 Days"
        case .older:
            let month = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).month(.wide)
            return date.formatted(calendar.isDate(date, equalTo: now, toGranularity: .year) ? month : month.year())
        }
    }

    // "2:25 PM · 32 min · Product". The group above says which day it was,
    // so a row only adds what that leaves open.
    static func detail(
        of record: TranscriptRecord,
        showsFolder: Bool,
        now: Date = .now,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        let when = when(record, now: now, calendar: calendar, locale: locale)
        return [when, extent(of: record, showsFolder: showsFolder)].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    // "2:25 PM", "Thursday" or "Dec 3".
    static func when(
        _ record: TranscriptRecord,
        now: Date = .now,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        switch Age(record.startedAt, now: now, calendar: calendar) {
        case .today, .yesterday:
            return record.startedAt.formatted(style.hour().minute())
        case .thisWeek:
            return record.startedAt.formatted(style.weekday(.wide))
        case .older:
            let day = style.month(.abbreviated).day()
            return record.startedAt.formatted(
                calendar.isDate(record.startedAt, equalTo: now, toGranularity: .year) ? day : day.year()
            )
        }
    }

    // "32 min · Product".
    static func extent(of record: TranscriptRecord, showsFolder: Bool) -> String {
        let folder = showsFolder ? record.folder : nil
        // An imported transcript has no length, so it says what it is.
        let source = record.duration > 0 || folder != nil ? nil : record.sourceApplication
        return [MeetingLength.text(record.duration), folder, source].compactMap { $0 }.joined(separator: " · ")
    }
}

extension TranscriptRecord {
    // What the meeting was about, for a line or two in a list: how its notes
    // begin. Nil when there is nothing to read yet.
    var gist: String? {
        let blocks = NotesDocument(markdown: readableNotes).withoutActionItems.blocks
        var point: String?
        for block in blocks {
            switch block {
            case let .paragraph(text):
                return InlineMarkdown.plain(text).replacingOccurrences(of: "\n", with: " ")
            case let .bullet(text, _), let .numbered(text, _, _):
                if point == nil { point = InlineMarkdown.plain(text) }
            case .heading, .task, .quote, .table:
                continue
            }
        }
        return point
    }
}

// "32 min", "3 h 14 min".
enum MeetingLength {
    static func text(_ duration: TimeInterval) -> String? {
        guard duration > 0 else { return nil }
        let minutes = Int(duration / 60)
        switch (minutes / 60, minutes % 60) {
        case (0, 0): return "under 1 min"
        case let (0, minutes): return "\(minutes) min"
        case let (hours, 0): return "\(hours) h"
        case let (hours, minutes): return "\(hours) h \(minutes) min"
        }
    }
}
