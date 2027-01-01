import SwiftUI
import UniformTypeIdentifiers

// The app's one screen: the meetings, with Record at the bottom.
struct MeetingsView: View {
    @Bindable var model: PhoneModel
    @State private var path: [UUID] = []
    @State private var scope = LibraryScope.all
    @State private var search = ""
    @State private var isSearching = false
    @State private var isImporting = false
    @State private var naming: Naming?

    var body: some View {
        NavigationStack(path: $path) {
            MeetingRows(model: model, scope: scope, search: search, naming: $naming) { path.append($0) }
                .recordingPanel(of: model, search: ListSearch(text: $search, isOpen: $isSearching))
                .scrollDismissesKeyboard(.immediately)
                .navigationTitle(scope == .all ? "Meetings" : scope.title)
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
        .modifier(RecordingResponses(model: model, search: ListSearch(text: $search, isOpen: $isSearching)))
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu("Folders", systemImage: "folder") {
                Picker("Show", selection: $scope) {
                    ForEach([.all, .unfiled] + model.folders.map(LibraryScope.folder), id: \.self) { scope in
                        Label(scope.title, systemImage: scope.symbol).tag(scope)
                    }
                }
                .pickerStyle(.inline)
                Button("New Folder…", systemImage: "folder.badge.plus") { naming = .newFolder(for: nil) }
                if case let .folder(name) = scope {
                    Button("Rename Folder…", systemImage: "pencil") { naming = .folder(name) }
                    // Asked once more, like for a meeting.
                    Menu("Delete Folder", systemImage: "trash") {
                        Section(Self.afterDeleting(meetings: model.transcripts.count { $0.folder == name })) {
                            Button("Delete Folder", systemImage: "trash", role: .destructive) { model.deleteFolder(name) }
                        }
                    }
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu("More", systemImage: "ellipsis") {
                Button("Settings", systemImage: "gear") { model.sheet = .settings }
                Button("Import…", systemImage: "square.and.arrow.down") { isImporting = true }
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
    let scope: LibraryScope
    let search: String
    @Binding var naming: Naming?
    let open: (UUID) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let list = MeetingList(records: model.transcripts, queue: model.queue, scope: scope, search: search)
        // What a search finds is all worth the same.
        let latest = search.isEmpty ? list.groups.first?.records.first?.id : nil

        List {
            if !list.needsAttention.isEmpty {
                Section { unfinished(list.needsAttention) } header: { header("Needs Attention") }
            }
            if !list.inProgress.isEmpty {
                Section { unfinished(list.inProgress) } header: { header("In Progress") }
            }
            ForEach(list.groups) { group in
                Section { finished(group.records, latest: latest) } header: { header(group.title) }
            }
        }
        .listStyle(.plain)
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

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.medium))
            // A header is grey already, and .secondary would halve that.
            .foregroundStyle(Color(.secondaryLabel))
    }

    private func finished(_ records: [TranscriptRecord], latest: UUID?) -> some View {
        ForEach(records) { record in
            let isLatest = record.id == latest
            let row = MeetingRow(
                record: record,
                when: MeetingList.when(record),
                extent: MeetingList.extent(of: record, showsFolder: scope == .all),
                isNew: model.newMeetings.contains(record.id),
                isCopied: model.copied == record.id,
                isLatest: isLatest
            )
            Group {
                if isLatest {
                    // A link would turn the whole width grey behind the card.
                    Button { open(record.id) } label: { row }
                        .buttonStyle(PressedStyle(scale: 0.98))
                        .listRowInsets(.vertical, 6)
                } else {
                    NavigationLink(value: record.id) { row }
                        .navigationLinkIndicatorVisibility(.hidden)
                        .listRowInsets(.vertical, 10)
                }
            }
            .listRowSeparator(.hidden)
            .swipeActions { DeleteButton { model.delete(record) } }
            .contextMenu { MeetingActions(model: model, record: record, naming: $naming) }
        }
    }

    private func unfinished(_ jobs: [ProcessingJob]) -> some View {
        ForEach(jobs) { job in
            NavigationLink(value: job.id) { UnfinishedRow(job: job) }
                .navigationLinkIndicatorVisibility(.hidden)
                .listRowInsets(.vertical, 10)
                .listRowSeparator(.hidden)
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

private extension LibraryScope {
    var symbol: String {
        switch self {
        case .all: "tray.full"
        case .unfiled: "tray"
        case .folder: "folder"
        }
    }
}

// MARK: - Rows

// The name and what it was about. The latest meeting is on a card and says more.
private struct MeetingRow: View {
    let record: TranscriptRecord
    let when: String
    let extent: String
    let isNew: Bool
    let isCopied: Bool
    let isLatest: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var dot = 8

    var body: some View {
        let isLarge = typeSize.isAccessibilitySize
        let heading = isLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))

        VStack(alignment: .leading, spacing: isLatest ? 8 : 3) {
            heading {
                Text(record.title)
                    .font(isLatest ? .title3.weight(.semibold) : .headline)
                    .tracking(isLatest ? -0.4 : -0.2)
                    .lineLimit(isLarge ? nil : 2)
                    .frame(maxWidth: isLarge ? nil : .infinity, alignment: .leading)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if isNew {
                        Image(systemName: "circle.fill")
                            .font(.system(size: dot))
                            .foregroundStyle(.tint)
                            .accessibilityLabel("New")
                    }
                    Text(when)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            about
                .font(.subheadline)
                .lineSpacing(isLatest ? 2 : 0)
                // Only a taste of the notes, so the next meeting stays in
                // sight with large text, too. Nothing else is cut off.
                .lineLimit(isLatest ? (isLarge ? 4 : 3) : rowLines)
            if isLatest, !extent.isEmpty, hasMoreThanExtent {
                Text(extent)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(isLatest ? 18 : 0)
        .background {
            if isLatest { RaisedSurface(outline: .rect(cornerRadius: 22, style: .continuous)) }
        }
    }

    private var hasMoreThanExtent: Bool { isCopied || isMissingNotes || record.gist != nil }

    private var rowLines: Int? {
        guard typeSize.isAccessibilitySize else { return 1 }
        return isMissingNotes ? nil : 2
    }

    private var isMissingNotes: Bool {
        if case .failed = record.notesState { true } else { false }
    }

    private var about: Text {
        if isCopied { return Text("Copied").foregroundStyle(.secondary) }
        if case let .failed(failure) = record.notesState {
            let reason = Text(" · \(failure.reason)").foregroundStyle(.secondary)
            return Text("\(Text("No notes yet").foregroundStyle(.orange))\(reason)")
        }
        // Without notes, at least how long it was.
        return Text(record.gist ?? extent)
            .foregroundStyle(isLatest && record.gist != nil ? .primary : .secondary)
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
