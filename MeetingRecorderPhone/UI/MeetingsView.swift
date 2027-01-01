import SwiftUI
import UniformTypeIdentifiers

enum HomeTab {
    case meetings, days
}

// The app's one screen: the meetings, with Record at the bottom. Days is the
// other side of it, for when something was recorded.
struct MeetingsView: View {
    @Bindable var model: PhoneModel
    @State private var path: [UUID] = []
    @State private var tab = HomeTab.meetings
    @State private var day = Calendar.current.startOfDay(for: .now)
    @State private var scope = LibraryScope.all
    @State private var search = ""
    @State private var isSearching = false
    @State private var isImporting = false
    @State private var naming: Naming?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack(path: $path) {
            // Both stay, so the list is where it was scrolled to.
            ZStack {
                MeetingRows(model: model, scope: $scope, search: search, naming: $naming) { path.append($0) }
                    .opacity(tab == .meetings ? 1 : 0)
                    .allowsHitTesting(tab == .meetings)
                    .accessibilityHidden(tab != .meetings)
                if tab == .days {
                    DaysView(model: model, day: $day) { path.append($0) }
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.2), value: tab)
            .recordingPanel(of: model, tab: $tab, search: ListSearch(text: $search, isOpen: $isSearching))
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle(tab == .meetings ? "Meetings" : DaysView.title(day))
            .toolbarTitleDisplayMode(.inlineLarge)
            .navigationDestination(for: UUID.self) { MeetingView(model: model, id: $0, naming: $naming) }
            .toolbar { toolbar }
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
            path = [id]
        }
        .onChange(of: model.folders) {
            if case let .folder(name) = scope, !model.folders.contains(name) { scope = .all }
        }
        // Opened again the next morning, Days begins with that morning.
        .onChange(of: tab) { if tab == .days { day = Calendar.current.startOfDay(for: .now) } }
        .modifier(RecordingResponses(model: model, search: ListSearch(text: $search, isOpen: $isSearching)))
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if tab == .days {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Week Before", systemImage: "chevron.left") { day = DaysView.moved(day, byWeeks: -1) }
                Button("Week After", systemImage: "chevron.right") { day = DaysView.moved(day, byWeeks: 1) }
                    .disabled(DaysView.isInThisWeek(day))
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Search", systemImage: "magnifyingglass") {
                    withAnimation(.recording(reduceMotion: reduceMotion)) { isSearching = true }
                }
                // Its field comes where the recording is.
                .disabled(model.recorderState != .idle || isSearching)
            }
            ToolbarItem(placement: .topBarTrailing) { more }
        }
    }

    private var more: some View {
        Menu("More", systemImage: "ellipsis") {
            Section {
                Button("Settings", systemImage: "gear") { model.sheet = .settings }
                Button("Import…", systemImage: "square.and.arrow.down") { isImporting = true }
            }
            Section {
                Button("New Folder…", systemImage: "folder.badge.plus") { naming = .newFolder(for: nil) }
                if case let .folder(name) = scope {
                    Button("Rename “\(name)”…", systemImage: "pencil") { naming = .folder(name) }
                    // Asked once more, like for a meeting.
                    Menu("Delete “\(name)”", systemImage: "trash") {
                        Section(Self.afterDeleting(meetings: model.transcripts.count { $0.folder == name })) {
                            Button("Delete Folder", systemImage: "trash", role: .destructive) { model.deleteFolder(name) }
                        }
                    }
                }
            }
        }
    }

    private static func afterDeleting(meetings: Int) -> String {
        switch meetings {
        case 0: "No meetings are in it."
        case 1: "Its meeting stays and becomes unfiled."
        default: "Its \(meetings) meetings stay and become unfiled."
        }
    }

    private func name(_ thing: Naming, _ name: String) {
        switch thing {
        case let .meeting(record):
            model.rename(record, to: name)
        case let .newFolder(record):
            guard let folder = model.createFolder(name) else { return }
            if let record { model.move(record, toFolder: folder) } else { scope = .folder(folder) }
        case let .folder(old):
            if let folder = model.renameFolder(old, to: name) { scope = .folder(folder) }
        }
    }
}

// The list itself. A view of its own, so that it is only worked out again when
// a meeting, the folder or the search changes, and not for every sheet.
private struct MeetingRows: View {
    let model: PhoneModel
    @Binding var scope: LibraryScope
    let search: String
    @Binding var naming: Naming?
    let open: (UUID) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let list = MeetingList(records: model.transcripts, queue: model.queue, scope: scope, search: search)
        let feed = MeetingFeed(list.groups.flatMap(\.records), singlesOutLatest: search.isEmpty)

        List {
            if !list.needsAttention.isEmpty {
                Section { unfinished(list.needsAttention) } header: { GroupHeader(title: "Needs Attention") }
            }
            if !list.inProgress.isEmpty {
                Section { unfinished(list.inProgress) } header: { GroupHeader(title: "In Progress") }
            }
            if let latest = feed.latest {
                Section { latestCard(latest) }
            }
            ForEach(feed.groups) { group in
                Section { finished(group.records) } header: { GroupHeader(title: group.title, extent: group.extent) }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(14)
        .contentMargins(.top, 4, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(Color.page.ignoresSafeArea())
        .safeAreaBar(edge: .top, spacing: 0) {
            if !model.folders.isEmpty { FolderChips(folders: model.folders, scope: $scope) }
        }
        // Meetings that come, move and go, but not what a search leaves.
        .animation(.recording(reduceMotion: reduceMotion), value: Arrangement(model))
        .overlay {
            if list.isEmpty, typeSize.isAccessibilitySize {
                ScrollView { nothing }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollDisabled(false)
            } else if list.isEmpty {
                // In the middle of the screen, so it stays where it is
                // whatever is at the bottom.
                nothing.ignoresSafeArea(.container, edges: .bottom)
            }
        }
        // Pulled down, the title would leave the words in the middle behind.
        .scrollDisabled(list.isEmpty)
    }

    // MARK: - Rows

    private func look(_ record: TranscriptRecord) -> FolderLook {
        record.folder.map { FolderLook($0, among: model.folders) } ?? .unfiled
    }

    // The latest meeting lies open: what it was about, what is to be done and
    // what nobody knows yet.
    @ViewBuilder
    private func latestCard(_ record: TranscriptRecord) -> some View {
        let digest = MeetingDigest(record)
        let shownTasks = Array(digest.tasks.prefix(3))

        Button { open(record.id) } label: {
            LatestMeeting(
                record: record,
                digest: digest,
                look: look(record),
                isNew: model.newMeetings.contains(record.id),
                isCopied: model.copied == record.id
            )
        }
        .buttonStyle(.plain)
        .modifier(CardRow(top: 14, bottom: shownTasks.isEmpty && digest.questions.isEmpty ? 14 : 10))
        .swipeActions { DeleteButton { model.delete(record) } }
        .contextMenu { MeetingActions(model: model, record: record, naming: $naming) }

        ForEach(shownTasks, id: \.self) { task in
            TaskRow(model: model, record: record, task: task)
                .modifier(CardRow(top: 0, bottom: 0))
        }
        if digest.tasks.count > shownTasks.count {
            Button("\(digest.tasks.count - shownTasks.count) more") { open(record.id) }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
                .modifier(CardRow(top: 11, bottom: 11))
        }
        if let question = digest.questions.first {
            Button { open(record.id) } label: { QuestionRow(text: question) }
                .buttonStyle(.plain)
                .modifier(CardRow(top: 0, bottom: 0))
        }
    }

    private func finished(_ records: [TranscriptRecord]) -> some View {
        ForEach(records) { record in
            NavigationLink(value: record.id) {
                MeetingRow(
                    record: record,
                    look: look(record),
                    isNew: model.newMeetings.contains(record.id),
                    isCopied: model.copied == record.id
                )
            }
            .navigationLinkIndicatorVisibility(.hidden)
            .modifier(CardRow(top: 13, bottom: 13))
            .swipeActions { DeleteButton { model.delete(record) } }
            .contextMenu { MeetingActions(model: model, record: record, naming: $naming) }
        }
    }

    private func unfinished(_ jobs: [ProcessingJob]) -> some View {
        ForEach(jobs) { job in
            NavigationLink(value: job.id) { UnfinishedRow(job: job) }
                .navigationLinkIndicatorVisibility(.hidden)
                .modifier(CardRow(top: 13, bottom: 13))
                .swipeActions {
                    if model.queue.canRemove(job.id) { DeleteButton { model.delete(job) } }
                }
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

// What a recording does besides its panel. In a view of its own, because the
// whole list would otherwise be worked out again each time, while it moves.
private struct RecordingResponses: ViewModifier {
    let model: PhoneModel
    let search: ListSearch
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .onChange(of: model.recorderState == .idle) { _, isIdle in
                // Without its field, a search couldn't be ended.
                if !isIdle, search.isOpen { search.close(reduceMotion: reduceMotion) }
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

private struct NoMeetings: View {
    let model: PhoneModel

    var body: some View {
        ContentUnavailableView {
            Label("No Meetings Yet", systemImage: "waveform")
        } description: {
            Text((model.recorderState == .idle
                ? "Record a meeting, and its transcript and notes appear here."
                : "The transcript and notes of this recording appear here after it ends.")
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

private struct CardRow: ViewModifier {
    let top: CGFloat
    let bottom: CGFloat

    func body(content: Content) -> some View {
        content
            .listRowInsets(EdgeInsets(top: top, leading: 16, bottom: bottom, trailing: 16))
            .listRowBackground(Color.card)
    }
}

private struct GroupHeader: View {
    let title: String
    var extent: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        layout {
            Text(title)
                .font(.title3.weight(.semibold))
                .tracking(-0.4)
                .foregroundStyle(Color(.label))
                .frame(maxWidth: typeSize.isAccessibilitySize ? nil : .infinity, alignment: .leading)
            if let extent {
                Text(extent)
                    .font(.subheadline)
                    // A header is grey already, and .secondary would halve that.
                    .foregroundStyle(Color(.secondaryLabel))
            }
        }
        .textCase(nil)
        .listRowInsets(EdgeInsets(top: 12, leading: 6, bottom: 9, trailing: 6))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

// Which folder the list shows. They scroll sideways and stay at the top.
private struct FolderChips: View {
    let folders: [String]
    @Binding var scope: LibraryScope

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 7) {
                    chip("All", .all)
                    ForEach(folders, id: \.self) { chip($0, .folder($0)) }
                    chip("Unfiled", .unfiled)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }
            .scrollIndicators(.hidden)
            // They scroll, but one should be seen whole.
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .onChange(of: scope) {
                withAnimation(.smooth(duration: 0.3)) { proxy.scrollTo(scope) }
            }
        }
    }

    private func chip(_ title: String, _ scope: LibraryScope) -> some View {
        let isSelected = self.scope == scope
        return Button { self.scope = scope } label: {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(isSelected ? Color(.systemBackground) : .primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(minHeight: 36)
                .background(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.card), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(PressedStyle())
        .animation(.easeOut(duration: 0.15), value: isSelected)
        .id(scope)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// What there is to say when the notes aren't there.
private struct MissingNotes: View {
    let record: TranscriptRecord

    var body: some View {
        if case let .failed(failure) = record.notesState {
            let reason = Text(" · \(failure.reason)").foregroundStyle(.secondary)
            Text("\(Text("No notes yet").foregroundStyle(.orange))\(reason)")
        }
    }
}

private struct NewDot: View {
    @ScaledMetric(relativeTo: .subheadline) private var side = 8

    var body: some View {
        Image(systemName: "circle.fill")
            .font(.system(size: side))
            .foregroundStyle(.tint)
            .accessibilityLabel("New")
    }
}

private struct LatestMeeting: View {
    let record: TranscriptRecord
    let digest: MeetingDigest
    let look: FolderLook
    let isNew: Bool
    let isCopied: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let isLarge = typeSize.isAccessibilitySize

        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 13) {
                if !isLarge { FolderTile(look: look) }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(record.title)
                            .font(.title3.weight(.semibold))
                            .tracking(-0.4)
                            .lineLimit(isLarge ? nil : 2)
                        if isNew { NewDot() }
                    }
                    Text(isCopied ? "Copied" : when)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if case .failed = record.notesState {
                MissingNotes(record: record)
                    .font(.subheadline)
            } else if let gist = digest.gist {
                Text(gist)
                    .lineSpacing(2)
                    // A taste of the notes. All of it is one tap away.
                    .lineLimit(5)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    private var when: String {
        let time = record.startedAt.formatted(date: .omitted, time: .shortened)
        let extent = MeetingList.extent(of: record, showsFolder: false)
        return ["\(MeetingFeed.day(record.startedAt)), \(time)", extent].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

// Something to do, here and in the notes. The box writes into the file, so the
// Mac has it too.
struct TaskRow: View {
    let model: PhoneModel
    let record: TranscriptRecord
    let task: NotesDocument.Task
    @ScaledMetric(relativeTo: .body) private var side = 21

    var body: some View {
        Button { model.setTask(task, done: !task.isDone, in: record) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 11) {
                Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: side))
                    .foregroundStyle(task.isDone ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                    .contentTransition(.symbolEffect(.replace))
                Text(InlineMarkdown.plain(task.text))
                    .foregroundStyle(task.isDone ? .secondary : .primary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 11)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .animation(.smooth(duration: 0.2), value: task.isDone)
        .sensoryFeedback(.selection, trigger: task.isDone)
        // The notes are being written, and the box would be gone with the old ones.
        .disabled(model.isWritingNotes(for: record.id))
        .accessibilityLabel(InlineMarkdown.plain(task.text))
        .accessibilityValue(task.isDone ? "Done" : "Not done")
        .accessibilityAddTraits(task.isDone ? .isSelected : [])
    }
}

struct QuestionRow: View {
    let text: String
    @ScaledMetric(relativeTo: .body) private var side = 21

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 11) {
            Image(systemName: "questionmark.circle")
                .font(.system(size: side))
                .foregroundStyle(.orange)
                .accessibilityLabel("Open question")
            Text(text)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 11)
        .contentShape(.rect)
    }
}

private struct MeetingRow: View {
    let record: TranscriptRecord
    let look: FolderLook
    let isNew: Bool
    let isCopied: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let digest = MeetingDigest(record)
        let isLarge = typeSize.isAccessibilitySize
        let heading = isLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))

        HStack(alignment: .top, spacing: 13) {
            if !isLarge { FolderTile(look: look) }
            VStack(alignment: .leading, spacing: 3) {
                heading {
                    Text(record.title)
                        .font(.headline)
                        .tracking(-0.2)
                        .lineLimit(isLarge ? nil : 2)
                        .frame(maxWidth: isLarge ? nil : .infinity, alignment: .leading)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if isNew { NewDot() }
                        Text(MeetingFeed.day(record.startedAt))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Group {
                    if case .failed = record.notesState {
                        MissingNotes(record: record)
                    } else if let gist = digest.gist {
                        Text(gist)
                            .foregroundStyle(.primary.opacity(0.75))
                            .lineLimit(2)
                    }
                }
                .font(.subheadline)
                facts(digest, isLarge: isLarge)
                    .padding(.top, 3)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func facts(_ digest: MeetingDigest, isLarge: Bool) -> some View {
        let layout = isLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
            : AnyLayout(HStackLayout(spacing: 13))
        layout {
            if isCopied {
                fact("Copied", "checkmark")
            } else {
                fact(MeetingLength.text(record.duration) ?? record.sourceApplication, record.duration > 0 ? "clock" : "doc.text")
                if digest.openTasks > 0 { fact("\(digest.openTasks) to do", "checkmark.circle") }
                if !digest.questions.isEmpty {
                    fact("\(digest.questions.count) open", "questionmark.circle")
                        .foregroundStyle(.orange)
                }
            }
        }
        .foregroundStyle(.secondary)
    }

    private func fact(_ text: String, _ symbol: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(text).lineLimit(1)
        }
        .font(.footnote)
    }
}

private struct UnfinishedRow: View {
    let job: ProcessingJob
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(job.title)
                .font(.headline)
                .tracking(-0.2)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            HStack(alignment: typeSize.isAccessibilitySize ? .firstTextBaseline : .center, spacing: 6) {
                if job.failure != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                } else if case let .transcribing(progress) = job.state {
                    ProgressView(value: progress)
                        .tint(.primary)
                        .animation(.easeOut(duration: 0.3), value: progress)
                        .frame(width: 60)
                        .accessibilityHidden(true)
                } else if job.state.isRunning {
                    ProgressView()
                        .controlSize(.mini)
                }
                Text(UnfinishedMeeting.shortStatus(job))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
        }
    }
}
