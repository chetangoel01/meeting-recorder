import SwiftUI

// The library's reading pane: a meeting's notes and transcript, why it isn't
// finished, or how to get a first one.
struct MeetingDetailView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var library: LibraryState
    let list: MeetingList
    let shown: UUID?

    var body: some View {
        let record = model.transcripts.first { $0.id == shown }
        let job = shown.flatMap(model.processingQueue.job)

        Group {
            if let record {
                FinishedMeetingView(
                    model: model,
                    record: record,
                    tab: tab(for: record),
                    isWritingNotes: model.isWritingNotes(for: record.id)
                )
                .id(record.id)
            } else if let job {
                UnfinishedMeetingView(model: model, job: job, hasAPIKey: model.hasAPIKey)
                    .id(job.id)
            } else {
                nothingSelected
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .modifier(HardTopScrollEdge())
        .toolbar { toolbarItems(for: record, job: job) }
    }

    // A meeting without notes shows its transcript, whichever was open last.
    private func tab(for record: TranscriptRecord) -> NoteTab {
        hasNotesTab(record) ? library.tab : .transcript
    }

    private func hasNotesTab(_ record: TranscriptRecord) -> Bool {
        record.notesState != .none || record.ownNotes != nil || model.isWritingNotes(for: record.id)
    }

    // MARK: - Toolbar

    // The buttons stay where they are when nothing is open, dimmed, so the
    // rest of the toolbar never moves.
    @ToolbarContentBuilder
    private func toolbarItems(for record: TranscriptRecord?, job: ProcessingJob?) -> some ToolbarContent {
        if let record, hasNotesTab(record) {
            ToolbarItem(placement: .principal) {
                Picker("Show", selection: $library.tab) {
                    ForEach(NoteTab.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 180)
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if let record {
                let tab = tab(for: record)
                ShareButton(record: record, tab: tab)
                CopyButton(model: model, record: record, tab: tab)
                InfoButton(model: model, record: record)
            } else {
                Group {
                    Button("Share", systemImage: "square.and.arrow.up") {}
                    Button("Copy", systemImage: "doc.on.doc") {}
                    Button("Info", systemImage: "info.circle") {}
                }
                .disabled(true)
            }
            Menu {
                if let job {
                    UnfinishedMeetingActions(model: model, library: library, job: job)
                } else {
                    MeetingActions(model: model, library: library, record: record)
                }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .help("More actions")
            .disabled(shown == nil)
        }
    }

    // MARK: - Nothing to read

    // One message for the whole window. The list stays empty beside it.
    @ViewBuilder
    private var nothingSelected: some View {
        if !list.isEmpty {
            ContentUnavailableView("No Meeting Selected", systemImage: "text.document")
        } else if !library.search.isEmpty {
            ContentUnavailableView.search(text: library.search)
        } else if library.scope != .all {
            ContentUnavailableView(
                "No Meetings in “\(library.scope.title)”",
                systemImage: "folder",
                description: Text("Move To in a meeting’s menu puts it in a folder.")
            )
        } else if model.phase.isAvailable {
            ContentUnavailableView {
                Label("No Meetings Yet", systemImage: "waveform")
            } description: {
                Text("Meeting Recorder asks when a call starts. You can also start a recording yourself."
                    + (model.hasAPIKey ? "" : " For transcripts and notes, sign in to OpenRouter."))
            } actions: {
                HStack {
                    if model.hasAPIKey {
                        Button("Start Recording", action: model.startManualRecording)
                            .buttonStyle(.borderedProminent)
                        Button("Import Meeting…", action: model.presentImportPanel)
                    } else {
                        Button(MeetingFailure.Fix.signIn.title) { model.fix(.signIn) }
                            .buttonStyle(.borderedProminent)
                        Button("Start Recording", action: model.startManualRecording)
                    }
                }
                // The view is too narrow for both, and would cut their words.
                .fixedSize()
            }
        } else {
            ContentUnavailableView(
                "No Meetings Yet",
                systemImage: "waveform",
                description: Text("Your first one appears here when its recording is done.")
            )
        }
    }
}

// MARK: - A finished meeting

private struct FinishedMeetingView: View {
    // Not observed: a long meeting shouldn't be laid out again each time
    // something else in the app changes.
    let model: AppModel
    let record: TranscriptRecord
    let tab: NoteTab
    let isWritingNotes: Bool

    var body: some View {
        MeetingPage(title: record.title, detail: detail) {
            switch tab {
            case .notes: notes
            case .transcript: TranscriptView(text: record.text)
            }
        }
    }

    @ViewBuilder
    private var notes: some View {
        if isWritingNotes {
            StatusCard {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Writing notes…")
                        .foregroundStyle(.secondary)
                }
            }
            ownNotes
        } else if case let .failed(failure) = record.notesState {
            StatusCard {
                Text("No notes yet")
                    .font(.headline)
                Text("\(failure.reason). The transcript is ready.")
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    if let fix = failure.fix {
                        Button(fix.title) { model.fix(fix, forNotes: true) }
                            .buttonStyle(.borderedProminent)
                    }
                    Button("Try Again") { model.rewriteNotes(for: record) }
                }
            }
            ownNotes
        } else {
            NotesView(model: model, record: record)
        }
    }

    // They are there whatever happens to the written ones.
    @ViewBuilder
    private var ownNotes: some View {
        if let text = record.ownNotes {
            VStack(alignment: .leading, spacing: 10) {
                Text("My notes")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(text)
                    .textSelection(.enabled)
            }
        }
    }

    private var detail: String {
        [
            record.startedAt.formatted(date: .abbreviated, time: .shortened),
            MeetingLength.text(record.duration),
            record.sourceApplication,
            record.folder,
        ]
        .compactMap { $0 }
        .joined(separator: "  ·  ")
    }
}

// MARK: - An unfinished meeting

// Laid out as its notes will be, with what stands in their way.
private struct UnfinishedMeetingView: View {
    let model: AppModel
    let job: ProcessingJob
    let hasAPIKey: Bool

    var body: some View {
        let status = UnfinishedMeeting(job, hasAPIKey: hasAPIKey)
        let started = job.session.startedAt.formatted(date: .abbreviated, time: .shortened)

        MeetingPage(title: job.title, detail: "\(started)  ·  \(job.session.candidate.appName)") {
            StatusCard {
                Text(status.headline)
                    .font(.headline)
                if let progress = status.progress {
                    ProgressView(value: progress)
                        .frame(maxWidth: 260)
                        .accessibilityLabel(status.headline)
                }
                Text(status.explanation)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    if let fix = status.fix {
                        Button(fix.title) { model.fix(fix) }
                            .buttonStyle(.borderedProminent)
                    }
                    if let retryTitle = status.retryTitle {
                        Button(retryTitle) { model.retryJob(job.id) }
                    }
                    if job.failure != nil, let recording = job.audioURL {
                        Button("Show Recording") { model.reveal(recording) }
                    }
                }
            }
        }
    }
}

// MARK: - Shared parts

private struct MeetingPage<Content: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .font(.title.weight(.semibold))
                        .textSelection(.enabled)
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                content
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// Sits where the notes would be, and says why they aren't there.
private struct StatusCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
    }
}

private struct HardTopScrollEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            // A solid backing under the toolbar for text-heavy panes, the
            // way Mail and Notes do it, in place of a hairline in one view.
            content.scrollEdgeEffectStyle(.hard, for: .top)
        } else {
            content
        }
    }
}

// MARK: - Toolbar buttons

private struct ShareButton: View {
    let record: TranscriptRecord
    let tab: NoteTab

    var body: some View {
        ShareLink(item: record.sharedText(notes: tab == .notes), subject: Text(record.title))
            .help(tab == .notes ? "Share notes" : "Share transcript")
    }
}

private struct CopyButton: View {
    let model: AppModel
    let record: TranscriptRecord
    let tab: NoteTab
    @State private var hasCopied = false

    var body: some View {
        Button("Copy", systemImage: hasCopied ? "checkmark" : "doc.on.doc") {
            if tab == .notes { model.copyNotes(record) } else { model.copyTranscript(record) }
            hasCopied = true
        }
        .contentTransition(.symbolEffect(.replace))
        .help(tab == .notes ? "Copy notes" : "Copy transcript")
        .task(id: hasCopied) {
            guard hasCopied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            hasCopied = false
        }
    }
}

// Facts that aren't read on every visit are one click away.
private struct InfoButton: View {
    let model: AppModel
    let record: TranscriptRecord
    @State private var isPresented = false

    var body: some View {
        Button("Info", systemImage: "info.circle") { isPresented.toggle() }
            .help("Meeting details")
            .popover(isPresented: $isPresented, arrowEdge: .bottom) { info }
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 8) {
            row("Recorded", record.startedAt.formatted(date: .abbreviated, time: .shortened))
            if let length = MeetingLength.text(record.duration) { row("Length", length) }
            row("Source", record.sourceApplication)
            row("Folder", record.folder ?? "Unfiled")
            if !record.attendees.isEmpty {
                row("Attendees", record.attendees.joined(separator: "\n"))
            }
            if let cost = record.cost {
                row("Cost", String(format: "$%.4f", cost))
            }
            if let recording = record.audioURL, FileManager.default.fileExists(atPath: recording.path) {
                Divider()
                Button("Show Recording") { model.reveal(recording) }
                    .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 76, alignment: .leading)
            Text(value)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.callout)
    }
}

// MARK: - Menus

// What can be done with a finished meeting. The same items are in the
// Meeting menu, in the toolbar and in the menu of its row.
struct MeetingActions: View {
    let model: AppModel
    let library: LibraryState
    let record: TranscriptRecord?

    var body: some View {
        Group {
            Button("Rename…", systemImage: "pencil") {
                if let record { library.askForName(of: .meeting(record)) }
            }
            .disabled(isUnfinished)
            Menu("Move To", systemImage: "folder") {
                Button("Unfiled") { move(to: nil) }
                    .disabled(record?.folder == nil)
                ForEach(model.folders, id: \.self) { folder in
                    Button(folder) { move(to: folder) }
                        .disabled(record?.folder == folder)
                }
                Divider()
                Button("New Folder…") {
                    if let record { library.askForName(of: .newFolder(for: record)) }
                }
            }
            .disabled(isUnfinished)
            Divider()
            Button("Copy Notes", systemImage: "doc.on.doc") {
                if let record { model.copyNotes(record) }
            }
            .disabled(!hasNotes)
            Button("Copy Notes as Markdown") {
                if let record { model.copyMarkdown(record.readableNotes) }
            }
            .disabled(!hasNotes)
            Button("Copy Transcript") {
                if let record { model.copyTranscript(record) }
            }
            Divider()
            Button(record?.notesState == .written ? "Write Notes Again" : "Write Notes", systemImage: "arrow.clockwise") {
                if let record { model.rewriteNotes(for: record) }
            }
            .disabled(record.map { model.isWritingNotes(for: $0.id) } ?? true)
            if model.obsidianVaultURL != nil {
                Button("Open in Obsidian", systemImage: "arrow.up.forward.app") {
                    if let record { model.openInObsidian(record) }
                }
            }
            Button("Show in Finder", systemImage: "magnifyingglass") {
                if let record { model.reveal(record.markdownURL) }
            }
            Divider()
            Button("Move to Trash", systemImage: "trash", role: .destructive) {
                if let record { library.trash(record, from: model) }
            }
            .disabled(isUnfinished)
        }
        .disabled(record == nil)
    }

    private var hasNotes: Bool { record.map { !$0.readableNotes.isEmpty } ?? false }

    // Its notes are still being written, into the file where it is now.
    private var isUnfinished: Bool {
        record.map { model.processingQueue.job($0.id) != nil } ?? true
    }

    private func move(to folder: String?) {
        if let record { model.moveTranscript(record, toFolder: folder) }
    }
}

struct UnfinishedMeetingActions: View {
    let model: AppModel
    let library: LibraryState
    let job: ProcessingJob

    var body: some View {
        let status = UnfinishedMeeting(job, hasAPIKey: model.hasAPIKey)

        if let fix = status.fix {
            Button(fix.title) { model.fix(fix) }
        }
        Button(status.retryTitle ?? "Try Again", systemImage: "arrow.clockwise") { model.retryJob(job.id) }
            .disabled(status.retryTitle == nil)
        if let recording = job.audioURL {
            Button("Show Recording", systemImage: "magnifyingglass") { model.reveal(recording) }
        }
        Divider()
        Group {
            if job.audioURL != nil {
                Button("Remove and Keep Audio", systemImage: "minus.circle") {
                    library.removeKeepingAudio(job, from: model)
                }
            }
            Button("Move to Trash", systemImage: "trash", role: .destructive) { library.trash(job, from: model) }
        }
        .disabled(!model.processingQueue.canRemove(job.id))
    }
}
