import SwiftUI

// A week of meetings at their hours: for when something was recorded, and for
// how long.
struct WeekView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var library: LibraryState

    private static let hour: CGFloat = 64
    private static let gutter: CGFloat = 54
    // So that the name of the shortest one fits.
    private static let least: CGFloat = 26

    var body: some View {
        let week = RecordedWeek(
            MeetingList.finished(model.transcripts, queue: model.processingQueue),
            around: library.week,
            shortest: Self.least / Self.hour
        )

        VStack(spacing: 0) {
            heading(week)
            dayNames(week)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    hours(week)
                        .overlay(alignment: .top) {
                            // Somewhere to scroll to: what is offset stays where it was.
                            Color.clear
                                .frame(height: 1)
                                .id("first")
                                .padding(.top, max(0, offset(of: firstHour(week), in: week) - 20))
                        }
                }
                .onAppear { proxy.scrollTo("first", anchor: .top) }
                .onChange(of: library.week) { proxy.scrollTo("first", anchor: .top) }
            }
        }
    }

    private func firstHour(_ week: RecordedWeek) -> Double {
        week.days.flatMap(\.blocks).map(\.begin).min() ?? Double(week.hours.lowerBound)
    }

    private func offset(of hour: Double, in week: RecordedWeek) -> CGFloat {
        CGFloat(hour - Double(week.hours.lowerBound)) * Self.hour + 10
    }

    private func heading(_ week: RecordedWeek) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(week.title)
                .meetingTitle(20)
                .accessibilityAddTraits(.isHeader)
            Text(week.extent)
                .foregroundStyle(.secondary)
            Spacer()
            if !week.isThisWeek {
                Button("This Week") { library.week = .now }
            }
            ControlGroup {
                Button("Previous Week", systemImage: "chevron.left") { library.week = RecordedWeek.moved(library.week, by: -1) }
                    .help("Previous week (←)")
                Button("Next Week", systemImage: "chevron.right") { library.week = RecordedWeek.moved(library.week, by: 1) }
                    .help("Next week (→)")
                    .disabled(week.isThisWeek)
            }
            .labelStyle(.iconOnly)
            .fixedSize()
        }
        .lineLimit(1)
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 14)
    }

    private func dayNames(_ week: RecordedWeek) -> some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: Self.gutter, height: 1)
            ForEach(week.days) { day in
                let isToday = Calendar.current.isDateInToday(day.date)
                HStack(spacing: 6) {
                    Text(day.date, format: .dateTime.weekday(.abbreviated))
                        .foregroundStyle(.secondary)
                    Text(day.date, format: .dateTime.day())
                        .fontWeight(.semibold)
                        .foregroundStyle(isToday ? Color.page : .primary)
                        .padding(.horizontal, isToday ? 7 : 0)
                        .padding(.vertical, 2)
                        .background(isToday ? AnyShapeStyle(.primary) : AnyShapeStyle(.clear), in: .capsule)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(day.date.formatted(date: .complete, time: .omitted))
            }
        }
        .padding(.trailing, 12)
        .padding(.bottom, 9)
    }

    private func hours(_ week: RecordedWeek) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Color.clear.frame(width: Self.gutter)
            ForEach(week.days) { day in
                GeometryReader { space in
                    ForEach(day.blocks) { block in
                        let lane = (space.size.width - 6) / CGFloat(block.place.lanes)
                        let height = CGFloat(block.end - block.begin) * Self.hour - 2
                        WeekBlock(
                            record: block.record,
                            look: block.record.folder.map { FolderLook($0, among: model.folders) } ?? .unfiled,
                            height: height,
                            isNarrow: lane < 70
                        ) { library.open(block.record.id) }
                            .contextMenu { MeetingActions(model: model, library: library, record: block.record) }
                            .frame(width: max(0, lane - (block.place.lanes > 1 ? 2 : 0)), height: height)
                            .offset(x: 3 + CGFloat(block.place.lane) * lane, y: offset(of: block.begin, in: week))
                    }
                }
                .frame(maxWidth: .infinity)
                .overlay(alignment: .leading) { Divider() }
            }
        }
        .padding(.trailing, 12)
        .frame(height: CGFloat(week.hours.count - 1) * Self.hour + 24)
        .background(alignment: .top) { lines(week) }
    }

    private func lines(_ week: RecordedWeek) -> some View {
        ZStack(alignment: .top) {
            ForEach(Array(week.hours), id: \.self) { hour in
                let date = Calendar.current.date(bySettingHour: hour % 24, minute: 0, second: 0, of: .now) ?? .now
                HStack(spacing: 8) {
                    Text(date, format: .dateTime.hour())
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(width: Self.gutter - 12, alignment: .trailing)
                    Rectangle()
                        .fill(.separator)
                        .frame(height: 1)
                }
                .frame(height: 20)
                .offset(y: CGFloat(hour - week.hours.lowerBound) * Self.hour)
                .accessibilityHidden(true)
            }
        }
    }
}

// A block is as high as the meeting was long.
private struct WeekBlock: View {
    let record: TranscriptRecord
    let look: FolderLook
    let height: CGFloat
    // No room for a second line that says anything.
    let isNarrow: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                Text(record.title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(height > 56 && !isNarrow ? 2 : 1)
                if height > 44, !isNarrow {
                    Text([
                        record.startedAt.formatted(date: .omitted, time: .shortened), MeetingLength.text(record.duration),
                    ].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 5)
            .padding(.vertical, height > 34 ? 6 : 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                HStack(spacing: 0) {
                    look.color.frame(width: 4)
                    look.color.opacity(isHovered ? 0.24 : 0.14)
                }
            }
            .background(Color.page)
            .clipShape(.rect(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(record.title)
        .accessibilityLabel("\(record.title), \(MeetingList.detail(of: record, showsFolder: true))")
    }
}
