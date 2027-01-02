import SwiftUI
import UniformTypeIdentifiers

// Everything that opens from the list.
enum Place: Hashable {
    case folder(LibraryScope)
    case calendar
    case meeting(UUID)
}

// The app's one screen: the meetings, with Record at the bottom.
struct MeetingsView: View {
    @Bindable var model: PhoneModel
    @State private var path: [Place] = []
    @State private var isImporting = false
    @State private var naming: Naming?

    var body: some View {
        NavigationStack(path: $path) {
            MeetingsPage(model: model, scope: .all, path: $path, naming: $naming, isImporting: $isImporting)
                .navigationDestination(for: Place.self) { place in
                    switch place {
                    case let .folder(scope):
                        MeetingsPage(model: model, scope: scope, path: $path, naming: $naming, isImporting: $isImporting)
                            .id(scope)
                    case .calendar: CalendarView(model: model)
                    case let .meeting(id): MeetingView(model: model, id: id, naming: $naming)
                    }
                }
        }
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .settings: PhoneSettingsView(model: model)
            case .recording: RecordingView(model: model)
            }
        }
        .signInPage(of: model, isActive: model.sheet == nil)
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [.audiovisualContent, .plainText] + ["md", "markdown"].compactMap { UTType(filenameExtension: $0) },
            allowsMultipleSelection: true
        ) { result in
            for url in (try? result.get()) ?? [] { model.importMeeting(from: url) }
        }
        .naming($naming, perform: name)
        .phoneAlert(of: model, isActive: model.sheet == nil)
        .onChange(of: model.requestedMeeting, initial: true) {
            guard let id = model.requestedMeeting else { return }
            model.requestedMeeting = nil
            model.sheet = nil
            path = [.meeting(id)]
        }
        .onChange(of: model.folders) {
            guard case let .folder(.folder(name)) = path.first, !model.folders.contains(name) else { return }
            path = []
        }
        .modifier(RecordingResponses(model: model) { path = [] })
    }

    private func name(_ thing: Naming, _ name: String) {
        switch thing {
        case let .meeting(record):
            model.rename(record, to: name)
        case let .newFolder(record):
            guard let folder = model.createFolder(name) else { return }
            if let record { model.move(record, toFolder: folder) } else { path = [.folder(.folder(folder))] }
        case let .folder(old):
            if let folder = model.renameFolder(old, to: name) { path = [.folder(.folder(folder))] }
        }
    }
}

// All meetings, or those of a folder.
private struct MeetingsPage: View {
    let model: PhoneModel
    let scope: LibraryScope
    @Binding var path: [Place]
    @Binding var naming: Naming?
    @Binding var isImporting: Bool
    @State private var search = ""
    @State private var isSearching = false

    var body: some View {
        MeetingRows(model: model, scope: scope, search: isSearching ? search : "", naming: $naming)
            // Nobody starts a recording in the middle of a search, and the
            // keyboard needs the room. One that runs stays in reach.
            .recordArea(of: model, isHidden: isSearching)
            .searchable(text: $search, isPresented: $isSearching, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search")
            .autocorrectionDisabled()
            .scrollDismissesKeyboard(.immediately)
            .modifier(EndsSearch(model: model, search: $search, isSearching: $isSearching))
            .navigationTitle(scope == .all ? "Meetings" : scope.title)
            .toolbarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { more }
            }
    }

    // MARK: - Everything else

    private var more: some View {
        Menu("More", systemImage: "ellipsis") {
            Section {
                Button("Calendar", systemImage: "calendar") { path.append(.calendar) }
                Menu("Folders", systemImage: "folder") { folders }
                Button("Import…", systemImage: "square.and.arrow.down") { isImporting = true }
            }
            if case let .folder(name) = scope {
                Section {
                    Button("Rename “\(name)”…", systemImage: "pencil") { naming = .folder(name) }
                    // Asked once more, like for a meeting.
                    Menu("Delete “\(name)”", systemImage: "trash") {
                        Section(Self.afterDeleting(meetings: model.transcripts.count { $0.folder == name })) {
                            Button("Delete Folder", systemImage: "trash", role: .destructive) { model.deleteFolder(name) }
                        }
                    }
                }
            }
            Section {
                Button("Settings", systemImage: "gear") { model.sheet = .settings }
            }
        }
    }

    @ViewBuilder
    private var folders: some View {
        if !model.folders.isEmpty {
            Picker("Folder", selection: Binding(
                get: { scope },
                set: { path = $0 == .all ? [] : [.folder($0)] }
            )) {
                ForEach([.all] + model.folders.map(LibraryScope.folder) + [.unfiled], id: \.self) { scope in
                    Text(scope.title).tag(scope)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        Button("New Folder…", systemImage: "folder.badge.plus") { naming = .newFolder(for: nil) }
    }

    private static func afterDeleting(meetings: Int) -> String {
        switch meetings {
        case 0: "No meetings are in it."
        case 1: "Its meeting stays and becomes unfiled."
        default: "Its \(meetings) meetings stay and become unfiled."
        }
    }
}

// The list itself. A view of its own, so that it is only worked out again when
// a meeting, the folder or the search changes, and not for every sheet.
private struct MeetingRows: View {
    let model: PhoneModel
    let scope: LibraryScope
    let search: String
    @Binding var naming: Naming?
    // With rows in it from the start, iOS opens the app with the small title:
    // it only makes room for the large one above a search field that always
    // shows while the list is empty.
    @State private var isLaidOut = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let list = MeetingList(records: model.transcripts, queue: model.queue, scope: scope, search: search)
        ScrollViewReader { proxy in
            List {
                if !isLaidOut {
                    EmptyView()
                } else if search.isEmpty {
                    ForEach(Self.sections(of: list)) { section in
                        Section { rows(section.entries) } header: { GroupHeader(title: section.title) }
                    }
                } else {
                    // What was found needs no headings, but each its day.
                    Section {
                        rows((list.needsAttention + list.inProgress).map(Entry.unfinished) + list.groups().flatMap(\.records).map(Entry.finished))
                    }
                }
            }
            .cardList()
            .modifier(ScrollsToNewest(model: model, proxy: proxy, first: Self.sections(of: list).first?.entries.first?.id))
        }
        // Not in onAppear, which comes before the title and the field have a place.
        .onScrollGeometryChange(for: Bool.self) { $0.contentInsets.top > 0 } action: { _, hasBar in
            if hasBar { isLaidOut = true }
        }
        // Meetings that come, move and go, but not what a search leaves.
        .animation(.recording(reduceMotion: reduceMotion), value: Arrangement(model))
        .overlay {
            if list.isEmpty, typeSize.isAccessibilitySize {
                ScrollView { nothing }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollDisabled(false)
            } else if list.isEmpty {
                nothing
            }
        }
        // Pulled down, the title would leave the words in the middle behind.
        .scrollDisabled(list.isEmpty)
    }

    // MARK: - Sections

    private enum Entry: Identifiable {
        case unfinished(ProcessingJob)
        case finished(TranscriptRecord)

        var id: UUID {
            switch self {
            case let .unfinished(job): job.id
            case let .finished(record): record.id
            }
        }
    }

    private struct Part: Identifiable {
        let title: String
        var entries: [Entry]
        var id: String { title }
    }

    // What was just recorded is on top of today's meetings from the start, and
    // stays there when its notes are done. Older ones, from a file or from
    // before a crash, wait above all the others.
    private static func sections(of list: MeetingList) -> [Part] {
        let today = list.inProgress.filter { Calendar.current.isDateInToday($0.session.startedAt) }
            .sorted { $0.session.startedAt > $1.session.startedAt }
        let others = list.inProgress.filter { !Calendar.current.isDateInToday($0.session.startedAt) }
        var groups = list.groups().map { Part(title: $0.title, entries: $0.records.map(Entry.finished)) }
        if !today.isEmpty {
            if groups.first?.title != "Today" { groups.insert(Part(title: "Today", entries: []), at: 0) }
            groups[0].entries.insert(contentsOf: today.map(Entry.unfinished), at: 0)
        }
        return [
            Part(title: "Needs Attention", entries: list.needsAttention.map(Entry.unfinished)),
            Part(title: "In Progress", entries: others.map(Entry.unfinished)),
        ].filter { !$0.entries.isEmpty } + groups
    }

    // MARK: - Rows

    private func rows(_ entries: [Entry]) -> some View {
        ForEach(entries) { entry in
            switch entry {
            case let .finished(record): finished(record)
            case let .unfinished(job): unfinished(job)
            }
        }
    }

    private func finished(_ record: TranscriptRecord) -> some View {
        NavigationLink(value: Place.meeting(record.id)) {
            MeetingRow(
                record: record,
                when: search.isEmpty ? .inList : .anywhere,
                isNew: model.newMeetings.contains(record.id),
                isCopied: model.copied == record.id
            )
        }
        .navigationLinkIndicatorVisibility(.hidden)
        .modifier(CardRow())
        .swipeActions { DeleteButton { model.delete(record) } }
        .contextMenu { MeetingActions(model: model, record: record, naming: $naming) }
    }

    private func unfinished(_ job: ProcessingJob) -> some View {
        NavigationLink(value: Place.meeting(job.id)) { UnfinishedRow(job: job) }
            .navigationLinkIndicatorVisibility(.hidden)
            .modifier(CardRow())
            .swipeActions {
                if model.queue.canRemove(job.id) { DeleteButton { model.delete(job) } }
            }
    }

    // MARK: - An empty list

    @ViewBuilder
    private var nothing: some View {
        if !search.isEmpty {
            ContentUnavailableView.search(text: search)
        } else if scope != .all {
            ContentUnavailableView("No Meetings Here", systemImage: "folder")
        } else if model.isMovingNotes {
            ProgressView("Looking in iCloud…")
        } else if let problem = model.cloudProblem {
            ContentUnavailableView {
                Label("iCloud Isn’t Available", systemImage: "icloud.slash")
            } description: {
                Text("\(problem) New notes stay on this iPhone until then.")
            } actions: {
                Button("Try Again", action: model.connectToCloud)
            }
        } else {
            NoMeetings(model: model)
        }
    }
}

// What a recording does besides its time and buttons. In views of their own,
// because the whole list would otherwise be worked out again each time.
private struct RecordingResponses: ViewModifier {
    let model: PhoneModel
    // Where the recording goes.
    let showList: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: model.recorderState) { old, new in
                if case .saving = old, new == .idle, model.alert == nil { showList() }
            }
            .sensoryFeedback(trigger: model.recorderState) { old, new in
                switch (old, new) {
                case (.starting, .recording): .impact(weight: .medium)
                case let (.recording(old), .recording(new)): old.pause == new.pause ? nil : .impact(weight: .light)
                case (.saving, .idle): model.alert == nil ? .success : .error
                case (.starting, .idle): .error
                default: nil
                }
            }
            .sensoryFeedback(.success, trigger: model.copied) { $1 != nil }
    }
}

// The new meeting wouldn't be among what was found.
private struct EndsSearch: ViewModifier {
    let model: PhoneModel
    @Binding var search: String
    @Binding var isSearching: Bool

    func body(content: Content) -> some View {
        content.onChange(of: model.recorderState == .idle) { _, isIdle in
            guard isIdle, isSearching else { return }
            search = ""
            isSearching = false
        }
    }
}

private struct ScrollsToNewest: ViewModifier {
    let model: PhoneModel
    let proxy: ScrollViewProxy
    let first: UUID?

    func body(content: Content) -> some View {
        content.onChange(of: model.recorderState == .idle) { _, isIdle in
            if isIdle, let first { withAnimation { proxy.scrollTo(first, anchor: .bottom) } }
        }
    }
}

private struct NoMeetings: View {
    let model: PhoneModel

    var body: some View {
        ContentUnavailableView {
            Text("No Meetings Yet")
        } description: {
            Text((model.recorderState == .idle
                ? "Press the red button to record one. Its notes appear here."
                : "The notes of this recording appear here after it ends.")
                + (model.hasAPIKey ? "" : " For those, sign in to OpenRouter."))
                .contentTransition(.opacity)
                .animation(.easeOut(duration: 0.2), value: model.recorderState == .idle)
        } actions: {
            if !model.hasAPIKey {
                Button(MeetingFailure.Fix.signIn.title) { model.fix(.signIn) }
                    .buttonStyle(PillStyle())
            }
        }
    }
}

// Where every meeting is in the list, apart from the folder and the search.
private struct Arrangement: Equatable {
    let unfinished: [UUID]
    let failed: [UUID]
    let finished: [UUID]

    @MainActor
    init(_ model: PhoneModel) {
        unfinished = model.queue.jobs.map(\.id)
        failed = model.queue.failed.map(\.id)
        finished = model.transcripts.map(\.id)
    }
}

// MARK: - Rows

extension View {
    // Cards on the page, and headings that scroll along.
    func cardList() -> some View {
        listStyle(.grouped)
            .listSectionSpacing(0)
            .contentMargins(.top, 0, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .background(Color.page.ignoresSafeArea())
    }
}

// One kind of row: a card.
struct CardRow: ViewModifier {
    func body(content: Content) -> some View {
        content
            .listRowInsets(EdgeInsets(top: 22, leading: 36, bottom: 22, trailing: 36))
            .listRowBackground(CardBackground())
            .listRowSeparator(.hidden)
    }
}

struct CardBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Color.card)
            // In line with the title and the search field.
            .padding(.horizontal, 20)
            .padding(.vertical, 5)
    }
}

struct GroupHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.title3.weight(.semibold))
            .tracking(-0.4)
            .foregroundStyle(Color(.label))
            .textCase(nil)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .listRowInsets(EdgeInsets(top: 22, leading: 20, bottom: 9, trailing: 20))
            .accessibilityAddTraits(.isHeader)
    }
}

// What it was, when, and for how long. What came out of it is one tap away.
struct MeetingRow: View {
    // What is around it says the rest of the date.
    enum When { case inList, onItsDay, anywhere }

    let record: TranscriptRecord
    let when: When
    var isNew = false
    var isCopied = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(record.title)
                .font(.headline)
                .tracking(-0.2)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            Text(isCopied ? "Copied" : detail)
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isNew ? "New" : "")
    }

    private var detail: String {
        let time = record.startedAt.formatted(date: .omitted, time: .shortened)
        let when = switch self.when {
        case .onItsDay: time
        case .anywhere: "\(MeetingFeed.day(record.startedAt)), \(time)"
        // Further back, the year is only said when it isn't clear.
        case .inList:
            Date.now.timeIntervalSince(record.startedAt) < 7 * 24 * 3600
                ? MeetingList.when(record)
                : MeetingFeed.day(record.startedAt)
        }
        // Why, and what to do about it, is inside.
        let problem: String? = if case .failed = record.notesState { "No notes" } else { nil }
        return [when, MeetingList.extent(of: record, showsFolder: false), problem]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

private struct UnfinishedRow: View {
    let job: ProcessingJob
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(job.title)
                .font(.headline)
                .tracking(-0.2)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            HStack(alignment: typeSize.isAccessibilitySize ? .firstTextBaseline : .center, spacing: 6) {
                if job.failure != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                }
                // How far it is stands inside.
                Text(job.state.isRunning ? UnfinishedMeeting(job).headline + "…" : UnfinishedMeeting.shortStatus(job))
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
            }
            .font(.subheadline)
        }
    }
}
