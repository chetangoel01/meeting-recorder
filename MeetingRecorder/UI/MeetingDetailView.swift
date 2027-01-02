import SwiftUI

// An open meeting: the other meetings on the left, its notes in the middle and
// what was said on the right. A narrower window puts the transcript behind a
// switch, and then leaves the list out.
struct MeetingDetailView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var library: LibraryState
    let list: MeetingList
    let shown: UUID
    let layout: ReadingLayout

    var body: some View {
        let record = model.transcripts.first { $0.id == shown }
        let recording = record?.audioURL.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }

        HStack(spacing: 0) {
            if layout.hasList {
                MeetingListColumn(model: model, library: library, list: list, shown: shown)
                    .frame(width: layout.hasTranscript ? 240 : 220)
                Divider()
            }
            meeting(record)
                .overlay(alignment: .bottom) {
                    if let player = library.player, player.isReady {
                        PlayerBar(model: model, library: library, player: player)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 16)
                    }
                }
        }
        .onChange(of: recording, initial: true) { library.listen(to: recording) }
        // The recording would hear it.
        .onChange(of: model.isCapturing) { _, isCapturing in
            if isCapturing { library.player?.pause() }
        }
    }

    @ViewBuilder
    private func meeting(_ record: TranscriptRecord?) -> some View {
        if let record {
            HStack(spacing: 0) {
                FinishedMeetingView(
                    model: model,
                    library: library,
                    record: record,
                    look: record.folder.map { FolderLook($0, among: model.folders) },
                    tab: layout.hasTranscript ? .notes : tab(of: record),
                    hasSwitch: !layout.hasTranscript && record.hasNotesTab(in: model),
                    isWritingNotes: model.isWritingNotes(for: record.id),
                    player: library.player
                )
                if layout.hasTranscript {
                    Divider()
                    TranscriptColumn(model: model, library: library, record: record, player: library.player)
                        .frame(width: 318)
                }
            }
            .id(record.id)
        } else if let job = model.processingQueue.job(shown) {
            UnfinishedMeetingView(model: model, job: job, hasAPIKey: model.hasAPIKey)
                .id(job.id)
        }
    }

    private func tab(of record: TranscriptRecord) -> NoteTab {
        record.hasNotesTab(in: model) ? library.tab : .transcript
    }
}

// What fits beside each other, from the width that the sidebar leaves.
struct ReadingLayout: Equatable {
    let hasList: Bool
    let hasTranscript: Bool

    init(width: CGFloat) {
        hasList = width >= 650
        hasTranscript = width >= 910
    }
}

private extension TranscriptRecord {
    // A meeting without notes only has its transcript to show.
    @MainActor
    func hasNotesTab(in model: AppModel) -> Bool {
        notesState != .none || ownNotes != nil || model.isWritingNotes(for: id)
    }
}

// The bar above an open meeting.
struct MeetingToolbar: ToolbarContent {
    @ObservedObject var model: AppModel
    @ObservedObject var library: LibraryState
    let shown: UUID
    let layout: ReadingLayout

    var body: some ToolbarContent {
        let record = model.transcripts.first { $0.id == shown }

        ToolbarItem(placement: .navigation) {
            Button("Back", systemImage: "chevron.left", action: library.close)
                .help("Back to all meetings (Esc)")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if let record {
                let showsNotes = record.hasNotesTab(in: model) && (layout.hasTranscript || library.tab == .notes)
                ShareButton(record: record, tab: showsNotes ? .notes : .transcript)
                CopyButton(model: model, record: record, tab: showsNotes ? .notes : .transcript)
                InfoButton(model: model, record: record)
            }
            Menu {
                if let job = model.processingQueue.job(shown) {
                    UnfinishedMeetingActions(model: model, library: library, job: job)
                } else {
                    MeetingActions(model: model, library: library, record: record)
                }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .help("More actions")
        }
    }
}

// MARK: - The others

private struct MeetingListColumn: View {
    @ObservedObject var model: AppModel
    @ObservedObject var library: LibraryState
    let list: MeetingList
    let shown: UUID

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    LiveMeetingLine(model: model, library: library)
                    jobs("Needs Attention", list.needsAttention)
                    jobs("In Progress", list.inProgress)
                    ForEach(MeetingFeed(list.records).groups) { group in
                        header(group.title)
                        ForEach(group.records) { record in
                            row(record.id, title: record.title, detail: MeetingFeed.when(record))
                            .contextMenu { MeetingActions(model: model, library: library, record: record) }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 20)
            }
            .onAppear { proxy.scrollTo(shown, anchor: .center) }
            .onChange(of: shown) { proxy.scrollTo(shown) }
        }
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.top, 12)
            .padding(.bottom, 3)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func jobs(_ title: String, _ jobs: [ProcessingJob]) -> some View {
        if !jobs.isEmpty {
            header(title)
            ForEach(jobs) { job in
                row(job.id, title: job.title, detail: UnfinishedMeeting.shortStatus(job))
                .contextMenu { UnfinishedMeetingActions(model: model, library: library, job: job) }
            }
        }
    }

    private func row(_ id: UUID, title: String, detail: String) -> some View {
        Button { library.open(id) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .buttonStyle(SurfaceStyle(outline: .rect(cornerRadius: 10, style: .continuous), isSelected: id == shown))
        .accessibilityAddTraits(id == shown ? .isSelected : [])
        .id(id)
    }
}

// A recording goes on while another meeting is read. The bar above has its
// time and Stop, so this only leads back to its notes. What needs an answer
// has its buttons here, too.
private struct LiveMeetingLine: View {
    @ObservedObject var model: AppModel
    @ObservedObject var library: LibraryState

    var body: some View {
        switch model.liveMoment {
        case nil, .saved, .starting, .saving:
            EmptyView()
        case let .recording(session, _):
            Button { library.show(.meetings(.all)) } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(session.name)
                        .font(.system(size: 13, weight: .semibold))
                    Label("Recording. Write a note", systemImage: "circle.fill")
                        .labelStyle(DotLabelStyle())
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            }
            .buttonStyle(SurfaceStyle(outline: .rect(cornerRadius: 12, style: .continuous)))
        case let .question(candidate):
            question("Record this meeting?", candidate.name) {
                Button("Don’t Record", action: model.dismissPrompt)
                Button("Record", action: model.recordPromptedMeeting)
                    .buttonStyle(.borderedProminent)
            }
        case let .callEnded(session):
            question("Call ended", "\(session.name). Still recording.") {
                Button("Keep Recording", action: model.keepRecording)
                Button("Stop", action: model.stopRecording)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
            }
        case let .cannotRecord(problem):
            question(problem.title, problem.explanation) {
                Button("OK", action: model.dismissStatus)
                if let fix = problem.fix {
                    Button(fix.title) { model.fix(fix) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func question(_ title: String, _ detail: String, @ViewBuilder buttons: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) { buttons() }
                .controlSize(.small)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card, in: .rect(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

private struct DotLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
                .font(.system(size: 7))
                .foregroundStyle(.red)
            configuration.title
        }
    }
}

// MARK: - A finished meeting

private struct FinishedMeetingView: View {
    // Not observed: a long meeting shouldn't be laid out again each time
    // something else in the app changes.
    let model: AppModel
    let library: LibraryState
    let record: TranscriptRecord
    let look: FolderLook?
    let tab: NoteTab
    let hasSwitch: Bool
    let isWritingNotes: Bool
    let player: RecordingPlayer?

    var body: some View {
        MeetingPage(title: record.title, detail: detail, dot: look?.color, hasPlayer: player?.isReady == true) {
            if hasSwitch {
                Picker("Show", selection: Binding(get: { library.tab }, set: { library.tab = $0 })) {
                    ForEach(NoteTab.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            switch tab {
            case .notes: notes
            case .transcript: TranscriptView(model: model, library: library, text: record.text, player: player)
                    .padding(.horizontal, -10)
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
        } else if record.notesState == .none {
            StatusCard {
                Text("This meeting has no notes.")
                    .foregroundStyle(.secondary)
                Button("Write Notes") { model.rewriteNotes(for: record) }
            }
        } else {
            NotesView(model: model, record: record)
        }
        // They are there whatever happens to the written ones.
        if let text = record.ownNotes {
            OwnNotesView(model: model, library: library, text: text, player: player)
        }
    }

    private var detail: String {
        [
            record.folder,
            "\(MeetingFeed.day(record.startedAt)), \(record.startedAt.formatted(date: .omitted, time: .shortened))",
            MeetingLength.text(record.duration),
            record.sourceApplication,
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }
}

private struct TranscriptColumn: View {
    let model: AppModel
    let library: LibraryState
    let record: TranscriptRecord
    let player: RecordingPlayer?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Transcript")
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 10)
                        .accessibilityAddTraits(.isHeader)
                    TranscriptView(model: model, library: library, text: record.text, player: player) { line in
                        withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(line, anchor: .center) }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 22)
                .padding(.bottom, player?.isReady == true ? PlayerBar.room : 28)
            }
        }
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

        MeetingPage(title: job.title, detail: "\(started) · \(job.session.candidate.appName)") {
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
    var dot: Color?
    var hasPlayer = false
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .meetingTitle(27)
                        .textSelection(.enabled)
                        .accessibilityAddTraits(.isHeader)
                    HStack(spacing: 7) {
                        if let dot {
                            Circle()
                                .fill(dot)
                                .frame(width: 8, height: 8)
                        }
                        Text(detail)
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                }
                content
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.top, 24)
            .padding(.bottom, hasPlayer ? PlayerBar.room : 28)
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
            .background(.fill.quaternary, in: .rect(cornerRadius: 12, style: .continuous))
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
