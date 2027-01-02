import SwiftUI

// For finding a meeting by its day.
struct CalendarView: View {
    let model: PhoneModel
    @State private var day = Calendar.current.startOfDay(for: .now)
    // Its first day.
    @State private var month = MonthGrid.month(of: .now)

    var body: some View {
        let finished = MeetingList.finished(model.transcripts, queue: model.queue)
        let days = Set(finished.map { Calendar.current.startOfDay(for: $0.startedAt) })
        let records = finished.filter { Calendar.current.isDate($0.startedAt, inSameDayAs: day) }

        List {
            Section {
                MonthGrid(month: month, day: $day, days: days) { show(month: $0, days) }
                    .listRowInsets(EdgeInsets(top: 13, leading: 28, bottom: 15, trailing: 28))
                    .listRowBackground(CardBackground())
                    .listRowSeparator(.hidden)
            }
            Section {
                if records.isEmpty {
                    Text("No meetings")
                        .foregroundStyle(.secondary)
                        .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                ForEach(records) { record in
                    NavigationLink(value: Place.meeting(record.id)) { MeetingRow(record: record, when: .onItsDay) }
                        .navigationLinkIndicatorVisibility(.hidden)
                        .modifier(CardRow())
                }
            } header: {
                GroupHeader(title: Self.title(day))
            }
        }
        .cardList()
        .recordArea(of: model)
        .navigationTitle("Calendar")
        .toolbarTitleDisplayMode(.large)
    }

    // The latest day with a meeting, so that there is something to see.
    private func show(month: Date, _ days: Set<Date>) {
        let calendar = Calendar.current
        self.month = month
        day = calendar.isDate(month, equalTo: .now, toGranularity: .month)
            ? calendar.startOfDay(for: .now)
            : days.filter { calendar.isDate($0, equalTo: month, toGranularity: .month) }.max() ?? month
    }

    private static func title(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        let style = Date.FormatStyle.dateTime.weekday(.wide).month(.wide).day()
        return day.formatted(MeetingFeed.isClear(day) ? style : style.year())
    }
}

private struct MonthGrid: View {
    let month: Date
    @Binding var day: Date
    let days: Set<Date>
    let show: (Date) -> Void

    static func month(of date: Date) -> Date {
        Calendar.current.dateInterval(of: .month, for: date)?.start ?? date
    }

    var body: some View {
        let calendar = Calendar.current
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                Text(month.formatted(.dateTime.month(.wide).year()))
                    .font(.headline)
                    .padding(.leading, 8)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                arrow("Month Before", "chevron.left", by: -1)
                arrow("Month After", "chevron.right", by: 1)
                    .disabled(calendar.isDate(month, equalTo: .now, toGranularity: .month))
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 0) {
                ForEach(0..<7, id: \.self) { index in
                    Text(calendar.veryShortStandaloneWeekdaySymbols[(index + calendar.firstWeekday - 1) % 7])
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                ForEach(Self.cells(of: month)) { cell in
                    if let date = cell.date { button(date) } else { Color.clear.frame(height: 44) }
                }
            }
        }
        // Seven of them have to fit.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private struct Cell: Identifiable {
        let id: Int
        let date: Date?
    }

    private static func cells(of month: Date) -> [Cell] {
        let calendar = Calendar.current
        let before = (calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7
        let count = calendar.range(of: .day, in: .month, for: month)?.count ?? 30
        return (0..<before).map { Cell(id: $0, date: nil) }
            + (0..<count).map { Cell(id: before + $0, date: calendar.date(byAdding: .day, value: $0, to: month)) }
    }

    private func arrow(_ title: String, _ symbol: String, by months: Int) -> some View {
        Button(title, systemImage: symbol) {
            show(Calendar.current.date(byAdding: .month, value: months, to: month) ?? month)
        }
        .labelStyle(.iconOnly)
        .fontWeight(.semibold)
        .frame(width: 44, height: 44)
        .contentShape(.rect)
        // The row has more than one button.
        .buttonStyle(.borderless)
        .tint(.primary)
    }

    private func button(_ date: Date) -> some View {
        let calendar = Calendar.current
        let isSelected = calendar.isDate(date, inSameDayAs: day)
        let hasMeetings = days.contains(date)
        let isFuture = date > .now

        return Button { day = date } label: {
            Text(date.formatted(.dateTime.day()))
                .font(.body)
                .fontWeight(hasMeetings || isSelected ? .semibold : .regular)
                .foregroundStyle(isSelected ? Color(.systemBackground) : Color.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .overlay(alignment: .bottom) {
                    if hasMeetings {
                        Circle()
                            .fill(isSelected ? Color(.systemBackground) : Color.secondary)
                            .frame(width: 4, height: 4)
                            .padding(.bottom, 6)
                    }
                }
                .background {
                    if isSelected {
                        Circle().fill(.primary).frame(width: 40, height: 40)
                    } else if calendar.isDateInToday(date) {
                        Circle().strokeBorder(.secondary, lineWidth: 1.5).frame(width: 40, height: 40)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(isFuture)
        .opacity(isFuture ? 0.3 : 1)
        .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
        .accessibilityValue(hasMeetings ? "Has meetings" : "No meetings")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("day-\(calendar.component(.day, from: date))")
    }
}
