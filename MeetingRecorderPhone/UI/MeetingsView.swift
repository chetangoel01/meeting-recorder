import SwiftUI
import UniformTypeIdentifiers

// The app's one screen: the meetings, with Record at the bottom.
struct MeetingsView: View {
    @Bindable var model: PhoneModel
    @State private var path: [UUID] = []
    @State private var scope = LibraryScope.all
    @State private var search = ""
    @State private var isImporting = false
    @State private var naming: Naming?

    var body: some View {
        let list = MeetingList(records: model.transcripts, queue: model.queue, scope: scope, search: search)

        NavigationStack(path: $path) {
            List {
                if !list.needsAttention.isEmpty {
                    Section("Needs Attention") { unfinished(list.needsAttention) }
                }
                if !list.inProgress.isEmpty {
                    Section("In Progress") { unfinished(list.inProgress) }
                }
                ForEach(list.groups) { group in
                    Section(group.title) { finished(group.records) }
                }
            }
            .listStyle(.plain)
            .overlay { if list.isEmpty { nothing } }
            .navigationTitle(scope == .all ? "Meetings" : scope.title)
            .navigationDestination(for: UUID.self) { MeetingView(model: model, id: $0, naming: $naming) }
            .searchable(text: $search, prompt: "Search")
            .toolbar { toolbar }
        }
        .safeAreaInset(edge: .bottom) {
            if model.recorderState != .idle {
                RecordingPanel(model: model)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: model.recorderState == .idle)
        .sheet(isPresented: $model.showsSettings) { PhoneSettingsView(model: model) }
        .signInPage(of: model, isActive: !model.showsSettings)
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [.audiovisualContent, .plainText] + ["md", "markdown"].compactMap { UTType(filenameExtension: $0) },
            allowsMultipleSelection: true
        ) { result in
            for url in (try? result.get()) ?? [] { model.importMeeting(from: url) }
        }
        .naming($naming, perform: name)
        .phoneAlert(of: model, isActive: !model.showsSettings)
        .onChange(of: model.requestedMeeting, initial: true) {
            guard let id = model.requestedMeeting else { return }
            model.requestedMeeting = nil
            model.showsSettings = false
            path = [id]
        }
        .onChange(of: model.folders) {
            if case let .folder(name) = scope, !model.folders.contains(name) { scope = .all }
        }
        .sensoryFeedback(.impact, trigger: model.activeRecording != nil)
    }

    // MARK: - Rows

    private func finished(_ records: [TranscriptRecord]) -> some View {
        ForEach(records) { record in
            NavigationLink(value: record.id) {
                MeetingRow(
                    record: record,
                    detail: MeetingList.detail(of: record, showsFolder: scope == .all),
                    isNew: model.newMeetings.contains(record.id)
                )
            }
            .swipeActions { DeleteButton { model.delete(record) } }
            .contextMenu { MeetingActions(model: model, record: record, naming: $naming) }
        }
    }

    private func unfinished(_ jobs: [ProcessingJob]) -> some View {
        ForEach(jobs) { job in
            NavigationLink(value: job.id) { UnfinishedRow(job: job) }
                .swipeActions {
                    if model.queue.canRemove(job.id) { DeleteButton { model.delete(job) } }
                }
        }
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
                    Button("Delete Folder", systemImage: "trash", role: .destructive) { model.deleteFolder(name) }
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu("More", systemImage: "ellipsis") {
                Button("Settings", systemImage: "gear") { model.showsSettings = true }
                Button("Import…", systemImage: "square.and.arrow.down") { isImporting = true }
            }
        }
        DefaultToolbarItem(kind: .search, placement: .bottomBar)
        if model.recorderState == .idle {
            ToolbarSpacer(.fixed, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) {
                Button("Start Recording", systemImage: "record.circle", action: model.recordTapped)
                    .buttonStyle(.glassProminent)
                    .tint(.red)
            }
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
            ContentUnavailableView {
                Label("No Meetings Yet", systemImage: "waveform")
            } description: {
                Text(model.hasAPIKey
                    ? "Record a meeting, and its transcript and notes appear here."
                    : "Record a meeting, and its transcript and notes appear here. For those, sign in to OpenRouter.")
            } actions: {
                if !model.hasAPIKey {
                    Button(MeetingFailure.Fix.signIn.title) { model.fix(.signIn) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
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

private struct MeetingRow: View {
    let record: TranscriptRecord
    let detail: String
    let isNew: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if isNew {
                    Image(systemName: "circle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.tint)
                        .accessibilityLabel("New")
                }
                Text(record.title)
                    .font(.headline)
                    .lineLimit(2)
                if case .failed = record.notesState {
                    Spacer(minLength: 4)
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .accessibilityLabel("No notes yet")
                }
            }
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
    }
}

private struct UnfinishedRow: View {
    let job: ProcessingJob

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(job.title)
                .font(.headline)
                .lineLimit(1)
            HStack(spacing: 6) {
                if job.failure != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                } else if case let .transcribing(progress) = job.state {
                    ProgressView(value: progress)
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
        .padding(.vertical, 2)
    }
}
