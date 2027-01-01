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
            // For the way back from a meeting. What is seen is `title`.
            .navigationTitle(title)
            .toolbarTitleDisplayMode(.inline)
            .toolbar(removing: .title)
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

    private var title: String {
        guard tab == .meetings else { return DaysView.title(day) }
        return scope == .all ? "Meetings" : scope.title
    }

    // The title says which folder the list shows, and opens the others.
    @ViewBuilder
    private var heading: some View {
        if tab == .meetings, !model.folders.isEmpty {
            Menu {
                Picker("Folder", selection: $scope) {
                    ForEach([.all] + model.folders.map(LibraryScope.folder) + [.unfiled], id: \.self) { scope in
                        Text(scope.title).tag(scope)
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    ScreenTitle(title)
                    Image(systemName: "chevron.down")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityHint("Shows the folders")
            .accessibilityIdentifier("folders")
            .accessibilityAddTraits(.isHeader)
        } else {
            ScreenTitle(title)
                .accessibilityAddTraits(.isHeader)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) { heading }
            .sharedBackgroundVisibility(.hidden)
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

private struct ScreenTitle: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        AtMost(width: 220) {
            Text(text)
                .font(.title.bold())
                .tracking(-0.8)
                .lineLimit(1)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}

// The bar offers its items less room than there is, and a title would be cut
// off. So this takes what its content needs, up to a width that leaves room
// for the buttons.
private struct AtMost: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(.unspecified)
        return CGSize(width: min(ideal.width, width), height: ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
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
        let feed = MeetingFeed(list.groups.flatMap(\.records), singlesOutLatest: false)

        List {
            if !list.needsAttention.isEmpty {
                Section { unfinished(list.needsAttention) } header: { GroupHeader(title: "Needs Attention") }
                    .listSectionSeparator(.hidden)
            }
            if !list.inProgress.isEmpty {
                Section { unfinished(list.inProgress) } header: { GroupHeader(title: "In Progress") }
                    .listSectionSeparator(.hidden)
            }
            ForEach(feed.groups) { group in
                Section { finished(group.records) } header: { GroupHeader(title: group.title) }
                    .listSectionSeparator(.hidden)
            }
        }
        // Unlike in a plain list, the headings scroll along.
        .listStyle(.grouped)
        .listSectionSpacing(0)
        .contentMargins(.top, 0, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(Color.page.ignoresSafeArea())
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

    private func finished(_ records: [TranscriptRecord]) -> some View {
        ForEach(records) { record in
            NavigationLink(value: record.id) {
                MeetingRow(
                    record: record,
                    isNew: model.newMeetings.contains(record.id),
                    isCopied: model.copied == record.id
                )
            }
            .navigationLinkIndicatorVisibility(.hidden)
            .modifier(PlainRow())
            .swipeActions { DeleteButton { model.delete(record) } }
            .contextMenu { MeetingActions(model: model, record: record, naming: $naming) }
        }
    }

    private func unfinished(_ jobs: [ProcessingJob]) -> some View {
        ForEach(jobs) { job in
            NavigationLink(value: job.id) { UnfinishedRow(job: job) }
                .navigationLinkIndicatorVisibility(.hidden)
                .modifier(PlainRow())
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

// One kind of row, on the page itself, with a fine line to the next one.
private struct PlainRow: ViewModifier {
    func body(content: Content) -> some View {
        content
            .listRowInsets(EdgeInsets(top: 13, leading: 20, bottom: 14, trailing: 20))
            .listRowBackground(Color.clear)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
}

private struct GroupHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            // A header is grey already, and .secondary would halve that.
            .foregroundStyle(Color(.secondaryLabel))
            .textCase(nil)
            .frame(maxWidth: .infinity, alignment: .leading)
            .listRowInsets(EdgeInsets(top: 14, leading: 20, bottom: 4, trailing: 20))
            .accessibilityAddTraits(.isHeader)
    }
}

// What it was, when, and two lines of what came out of it. The rest is one tap
// away.
private struct MeetingRow: View {
    let record: TranscriptRecord
    let isNew: Bool
    let isCopied: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let isLarge = typeSize.isAccessibilitySize
        let heading = isLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))

        VStack(alignment: .leading, spacing: 4) {
            heading {
                Text(record.title)
                    .font(.headline)
                    .tracking(-0.2)
                    .lineLimit(isLarge ? nil : 1)
                    .fixedSize(horizontal: false, vertical: isLarge)
                    .frame(maxWidth: isLarge ? nil : .infinity, alignment: .leading)
                Text(isCopied ? "Copied" : when)
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: !isLarge, vertical: false)
            }
            if let about {
                Text(about)
                    .font(.subheadline)
                    .foregroundStyle(.primary.opacity(0.7))
                    .lineLimit(isLarge ? 3 : 2)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isNew ? "New" : "")
    }

    private var when: String {
        [MeetingFeed.day(record.startedAt), MeetingLength.text(record.duration)].compactMap { $0 }.joined(separator: " · ")
    }

    private var about: String? {
        if case let .failed(failure) = record.notesState { return "No notes yet. \(failure.reason)" }
        return record.gist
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
