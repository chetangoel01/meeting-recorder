import SwiftUI

// One day after the other: when something was recorded, and for how long.
struct DaysView: View {
    let model: PhoneModel
    @Binding var day: Date
    let open: (UUID) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let finished = MeetingList.finished(model.transcripts, queue: model.queue)
        let records = Self.records(finished, on: day)

        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                PageTitle(Self.title(day))
                Text(records.isEmpty ? "No meetings" : MeetingFeed.extent(of: records))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            WeekStrip(day: $day, lengths: lengths(finished))
                .padding(.horizontal, 12)
            if typeSize.isAccessibilitySize {
                // No room beside the hours for words this large.
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) { ForEach(records) { row($0) } }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(20)
                }
            } else {
                DayTimeline(records: records, day: day, folders: model.folders, open: open)
                    // Another day, and not the same one with its blocks moved.
                    .id(day)
                    .transition(.opacity)
            }
        }
        .padding(.top, 4)
        .animation(.easeOut(duration: 0.2), value: day)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.page.ignoresSafeArea())
    }

    private func row(_ record: TranscriptRecord) -> some View {
        Button { open(record.id) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(record.title).font(.headline)
                Text(MeetingList.detail(of: record, showsFolder: true))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
        }
        .buttonStyle(.plain)
    }

    static func records(_ records: [TranscriptRecord], on day: Date, calendar: Calendar = .current) -> [TranscriptRecord] {
        records.filter { calendar.isDate($0.startedAt, inSameDayAs: day) }.sorted { $0.startedAt < $1.startedAt }
    }

    private func lengths(_ records: [TranscriptRecord]) -> [Date: TimeInterval] {
        let calendar = Calendar.current
        guard let week = calendar.dateInterval(of: .weekOfYear, for: day) else { return [:] }
        return records.reduce(into: [:]) { lengths, record in
            guard week.contains(record.startedAt) else { return }
            lengths[calendar.startOfDay(for: record.startedAt), default: 0] += max(record.duration, 60)
        }
    }

    // MARK: - For the bar above

    static func title(_ day: Date, calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        let days = calendar.dateComponents([.day], from: day, to: calendar.startOfDay(for: .now)).day ?? 0
        if days < 7 { return day.formatted(.dateTime.weekday(.wide)) }
        let date = Date.FormatStyle.dateTime.month(.wide).day()
        return day.formatted(MeetingFeed.isClear(day) ? date : date.year())
    }

    // The same weekday of another week, but never a day to come.
    static func moved(_ day: Date, byWeeks weeks: Int, calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: .now)
        return min(calendar.date(byAdding: .weekOfYear, value: weeks, to: day) ?? day, today)
    }

    static func isInThisWeek(_ day: Date, calendar: Calendar = .current) -> Bool {
        calendar.isDate(day, equalTo: .now, toGranularity: .weekOfYear)
    }
}

// The seven days, each with a line as long as what was recorded.
private struct WeekStrip: View {
    @Binding var day: Date
    let lengths: [Date: TimeInterval]
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let calendar = Calendar.current
        let start = calendar.dateInterval(of: .weekOfYear, for: day)?.start ?? day
        let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }

        HStack(spacing: 0) {
            ForEach(days, id: \.self) { date in
                let isSelected = date == day
                Button { day = date } label: {
                    VStack(spacing: 2) {
                        Text(date.formatted(.dateTime.weekday(.abbreviated)))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text(date.formatted(.dateTime.day()))
                            .font(.headline)
                            .monospacedDigit()
                        // Two hours fill the day's width.
                        Capsule()
                            .fill(.secondary)
                            .frame(width: lengths[date].map { min(max($0 / 7_200 * 32, 4), 32) } ?? 0, height: 4)
                            .frame(height: 4)
                            .padding(.top, 3)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(Color.card)
                                .matchedGeometryEffect(id: "day", in: selection)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(date > .now)
                .opacity(date > .now ? 0.4 : 1)
                .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
                .accessibilityValue(lengths[date].flatMap { MeetingLength.text($0) } ?? "No meetings")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier("day-\(calendar.component(.weekday, from: date))")
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .animation(.recording(reduceMotion: reduceMotion), value: day)
    }
}

private struct DayTimeline: View {
    let records: [TranscriptRecord]
    let day: Date
    let folders: [String]
    let open: (UUID) -> Void

    private static let hour: CGFloat = 92
    private static let gutter: CGFloat = 68
    // So that the name of the shortest one fits.
    private static let least: CGFloat = 38

    var body: some View {
        let calendar = Calendar.current
        let spans = records.map { record in
            let begin = record.startedAt.timeIntervalSince(calendar.startOfDay(for: day)) / 3600
            return begin...(begin + max(record.duration / 3600, Self.least / Self.hour))
        }
        let places = DayLanes.places(for: spans)
        // The usual day, and whatever else was recorded.
        let first = min(9, Int(spans.map(\.lowerBound).min() ?? 9))
        let last = max(18, Int((spans.map(\.upperBound).max() ?? 18).rounded(.up)))

        ScrollViewReader { proxy in
            ScrollView {
                GeometryReader { space in
                    let width = space.size.width - Self.gutter - 16
                    ForEach(first...last, id: \.self) { hour in
                        line(hour).offset(y: CGFloat(hour - first) * Self.hour)
                    }
                    ForEach(Array(records.enumerated()), id: \.element.id) { index, record in
                        let lane = width / CGFloat(places[index].lanes)
                        block(record, height: CGFloat(spans[index].upperBound - spans[index].lowerBound) * Self.hour - 2)
                            .frame(width: lane - (places[index].lanes > 1 ? 4 : 0))
                            .offset(
                                x: Self.gutter + CGFloat(places[index].lane) * lane,
                                y: (CGFloat(spans[index].lowerBound) - CGFloat(first)) * Self.hour + 9
                            )
                    }
                    if records.isEmpty {
                        Text("Nothing was recorded.")
                            .foregroundStyle(.secondary)
                            .offset(x: Self.gutter, y: Self.hour * 1.35)
                    }
                }
                .frame(height: CGFloat(last - first) * Self.hour + 24)
                .overlay(alignment: .top) {
                    // Somewhere to scroll to: what is offset stays where it was.
                    Color.clear
                        .frame(height: 1)
                        .id("first")
                        .padding(.top, max(0, CGFloat((spans.first?.lowerBound ?? 0) - Double(first)) * Self.hour - 40))
                }
                .padding(.top, 6)
            }
            .onAppear {
                // An early or late meeting would be out of sight.
                if let begin = spans.first?.lowerBound, begin - Double(first) > 4 { proxy.scrollTo("first", anchor: .top) }
            }
        }
    }

    private func line(_ hour: Int) -> some View {
        let date = Calendar.current.date(bySettingHour: hour % 24, minute: 0, second: 0, of: day) ?? day
        return HStack(spacing: 8) {
            Text(date.formatted(.dateTime.hour()))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: Self.gutter - 28, alignment: .leading)
            Rectangle()
                .fill(Color(.separator))
                .frame(height: 0.5)
        }
        .padding(.leading, 20)
        .frame(height: 18)
        .accessibilityHidden(true)
    }

    private func block(_ record: TranscriptRecord, height: CGFloat) -> some View {
        let look = record.folder.map { FolderLook($0, among: folders) } ?? .unfiled
        return Button { open(record.id) } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(record.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(height > 110 ? 2 : 1)
                if height > 56, let gist = record.gist {
                    Text(gist)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(height > 72 ? max(2, Int((height - 30) / 18)) : 1)
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: height, alignment: .topLeading)
            .background {
                HStack(spacing: 0) {
                    look.color.frame(width: 4)
                    look.color.opacity(0.14)
                }
            }
            .background(Color.card)
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(PressedStyle(scale: 0.98))
        .accessibilityLabel("\(record.title), \(MeetingList.detail(of: record, showsFolder: true))")
    }
}
