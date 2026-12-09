import AppKit
import SwiftUI

private enum LibrarySelection: Hashable {
    case all
    case unfiled
    case folder(String)
}

struct TranscriptHistoryView: View {
    @ObservedObject var model: AppModel
    @State private var selection: LibrarySelection = .all
    @State private var selectedRecordID: UUID?
    @State private var searchText = ""
    @State private var newFolderPrompted = false
    @State private var newFolderName = ""
    @State private var recordAwaitingFolder: TranscriptRecord?
    @State private var recordToRename: TranscriptRecord?
    @State private var renameTitle = ""
    @State private var folderToRename: String?
    @State private var folderRenameText = ""
    @State private var folderToDelete: String?
    @FocusState private var searchFocused: Bool

    var body: some View {
        NavigationSplitView {
            sidebar
        } content: {
            // Set here, on the column itself: inside recordList the split
            // view ignored it and kept the list at 200 pt.
            recordList
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 360)
        } detail: {
            if let record = selectedRecord {
                NoteDetailView(model: model, record: record)
            } else {
                ContentUnavailableView(
                    "Select a meeting",
                    systemImage: "text.document",
                    description: Text("Choose a meeting from the list.")
                )
            }
        }
        .onAppear {
            model.reloadTranscripts()
            selectedRecordID = model.requestedRecordID ?? selectedRecordID ?? filteredRecords.first?.id
        }
        // Opened from a "notes saved" notification: show that meeting.
        .onChange(of: model.libraryOpenRequest) {
            guard let id = model.requestedRecordID else { return }
            selection = .all
            selectedRecordID = id
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard model.canStartWork, let url = urls.first else { return false }
            model.importMeeting(from: url)
            return true
        }
        .alert("New folder", isPresented: $newFolderPrompted) {
            TextField("Folder name", text: $newFolderName)
            Button("Create") {
                let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                newFolderName = ""
                guard !name.isEmpty, let created = model.createFolder(name) else { return }
                if let record = recordAwaitingFolder {
                    model.moveTranscript(record, toFolder: created)
                    recordAwaitingFolder = nil
                }
            }
            Button("Cancel", role: .cancel) {
                newFolderName = ""
                recordAwaitingFolder = nil
            }
        } message: {
            Text(recordAwaitingFolder == nil
                ? "Folders appear in the sidebar and as subfolders on disk."
                : "The meeting will move into the new folder.")
        }
        .alert(model.libraryAlert ?? "", isPresented: Binding(
            get: { model.libraryAlert != nil },
            set: { if !$0 { model.libraryAlert = nil } }
        )) {
            Button("OK", role: .cancel) {}
        }
    }

    private var sidebar: some View {
        List(selection: $selection) {
            Section("Library") {
                Label("All meetings", systemImage: "tray.2")
                    .badge(model.transcripts.count)
                    .tag(LibrarySelection.all)
                Label("Unfiled", systemImage: "tray")
                    .badge(model.transcripts.filter { $0.folder == nil }.count)
                    .tag(LibrarySelection.unfiled)
            }
            if !model.folders.isEmpty {
                Section("Folders") {
                    ForEach(model.folders, id: \.self) { folder in
                        Label(folder, systemImage: "folder")
                            .badge(model.transcripts.filter { $0.folder == folder }.count)
                            .tag(LibrarySelection.folder(folder))
                            .contextMenu {
                                Button("Rename Folder…") {
                                    folderRenameText = folder
                                    folderToRename = folder
                                }
                                Button("Delete Folder…", role: .destructive) {
                                    folderToDelete = folder
                                }
                            }
                    }
                }
            }
        }
        .navigationTitle("Meetings")
        .navigationSplitViewColumnWidth(min: 180, ideal: 190, max: 240)
        // Notes-style footer: app-level actions live at the bottom of the
        // sidebar where the narrow toolbar can't crowd them — New Folder and
        // Import on the left, Settings on the right.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 16) {
                Button {
                    recordAwaitingFolder = nil
                    newFolderPrompted = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                }
                .help("New folder")
                Button(action: model.presentImportPanel) {
                    Image(systemName: "square.and.arrow.down")
                }
                .disabled(!model.canStartWork)
                .help("Import an audio recording or a transcript file — or drop one on this window")
                Spacer()
                SettingsLink {
                    Image(systemName: "gearshape")
                }
                .help("Settings")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .alert("Rename folder", isPresented: Binding(
            get: { folderToRename != nil },
            set: { if !$0 { folderToRename = nil } }
        )) {
            TextField("Folder name", text: $folderRenameText)
            Button("Rename") {
                if let folder = folderToRename,
                   let renamed = model.renameFolder(folder, to: folderRenameText),
                   selection == .folder(folder) {
                    selection = .folder(renamed)
                }
                folderToRename = nil
            }
            Button("Cancel", role: .cancel) { folderToRename = nil }
        }
        .alert("Delete “\(folderToDelete ?? "")”?", isPresented: Binding(
            get: { folderToDelete != nil },
            set: { if !$0 { folderToDelete = nil } }
        )) {
            Button("Delete Folder", role: .destructive) {
                if let folder = folderToDelete {
                    model.deleteFolder(folder)
                    if selection == .folder(folder) { selection = .unfiled }
                }
                folderToDelete = nil
            }
            Button("Cancel", role: .cancel) { folderToDelete = nil }
        } message: {
            Text("The meetings inside move to Unfiled. No meetings are deleted.")
        }
    }

    private var showsActivityRows: Bool {
        selection == .all && searchText.isEmpty
    }

    private var recordList: some View {
        List(selection: $selectedRecordID) {
            if case let .recording(session) = model.phase {
                RecordingRow(model: model, session: session)
                    .selectionDisabled()
            }
            // In-flight work belongs to the whole library, not to a folder
            // or a search, so it doesn't hide those views' empty states.
            if showsActivityRows {
                if case .saving = model.phase, let status = model.processingStatus {
                    ProcessingRow(status: status)
                        .selectionDisabled()
                }
                ForEach(model.processingJobs) { job in
                    JobRow(model: model, job: job)
                        .selectionDisabled()
                }
            }
            ForEach(filteredRecords) { record in
                MeetingRow(record: record, showsFolder: selection == .all)
                    .tag(record.id)
                    .contextMenu { contextMenu(for: record) }
            }
        }
        .listStyle(.inset)
        .searchable(text: $searchText, placement: .sidebar, prompt: "Search meetings")
        .searchFocused($searchFocused)
        .onChange(of: model.searchFocusToken) { searchFocused = true }
        .onDeleteCommand(perform: deleteSelectedRecord)
        .onChange(of: selection) { selectedRecordID = filteredRecords.first?.id }
        .onChange(of: searchText) {
            if selectedRecord == nil { selectedRecordID = filteredRecords.first?.id }
        }
        .overlay {
            if filteredRecords.isEmpty, !showsActivityRows || (model.processingStatus == nil && model.processingJobs.isEmpty), !model.phase.isRecording {
                if searchText.isEmpty {
                    ContentUnavailableView {
                        Label("No meetings here", systemImage: "waveform")
                    } description: {
                        Text("Completed meeting notes will appear here. Record from the menu bar, import a file, or drop one on this window.")
                    } actions: {
                        Button("Import Meeting…", action: model.presentImportPanel)
                            .disabled(!model.canStartWork)
                    }
                } else {
                    ContentUnavailableView(
                        "No matches",
                        systemImage: "magnifyingglass",
                        description: Text("No meeting titles or transcripts contain “\(searchText)”.")
                    )
                }
            }
        }
        .alert("Rename meeting", isPresented: Binding(
            get: { recordToRename != nil },
            set: { if !$0 { recordToRename = nil } }
        )) {
            TextField("Title", text: $renameTitle)
            Button("Rename") {
                if let record = recordToRename {
                    model.renameTranscript(record, to: renameTitle)
                }
                recordToRename = nil
            }
            Button("Cancel", role: .cancel) { recordToRename = nil }
        }
    }

    @ViewBuilder
    private func contextMenu(for record: TranscriptRecord) -> some View {
        Button("Rename…") {
            renameTitle = record.title
            recordToRename = record
        }
        Menu("Move to") {
            Button("Unfiled") { model.moveTranscript(record, toFolder: nil) }
                .disabled(record.folder == nil)
            ForEach(model.folders, id: \.self) { folder in
                Button(folder) { model.moveTranscript(record, toFolder: folder) }
                    .disabled(record.folder == folder)
            }
            Divider()
            Button("New folder…") {
                recordAwaitingFolder = record
                newFolderPrompted = true
            }
        }
        Divider()
        Button("Regenerate Notes") { model.regenerateNotes(for: record) }
            .disabled(model.regeneratingNoteIDs.contains(record.id))
        Button("Copy transcript") { model.copyTranscript(record) }
        if model.obsidianVaultURL != nil {
            Button("Open in Obsidian") { model.openInObsidian(record) }
        }
        Button("Show in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([record.markdownURL])
        }
        Divider()
        Button("Move to Trash", role: .destructive) {
            if selectedRecordID == record.id { selectedRecordID = nil }
            model.deleteTranscript(record)
        }
    }

    // Delete key / ⌘⌫ on the focused list: trash the selection and keep the
    // user in the list by selecting the nearest neighbor.
    private func deleteSelectedRecord() {
        guard let record = selectedRecord else { return }
        let records = filteredRecords
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            if index + 1 < records.count {
                selectedRecordID = records[index + 1].id
            } else if index > 0 {
                selectedRecordID = records[index - 1].id
            } else {
                selectedRecordID = nil
            }
        }
        model.deleteTranscript(record)
    }

    private var filteredRecords: [TranscriptRecord] {
        var records = model.transcripts
        switch selection {
        case .all:
            break
        case .unfiled:
            records = records.filter { $0.folder == nil }
        case let .folder(folder):
            records = records.filter { $0.folder == folder }
        }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return records }
        return records.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || $0.text.localizedCaseInsensitiveContains(query)
                || ($0.analysis?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    // Only a meeting that is in the visible list can be shown, so changing
    // folder or searching never leaves an unrelated meeting on screen.
    private var selectedRecord: TranscriptRecord? {
        filteredRecords.first { $0.id == selectedRecordID }
    }
}

// The in-flight meeting, pinned above finished ones so recordings and imports
// visibly land in the library instead of appearing out of nowhere.
// Live recording status while a capture is running: the same controls the
// notch offers, so the library window is a complete place to watch from.
private struct RecordingRow: View {
    @ObservedObject var model: AppModel
    let session: RecordingSession

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(Self.recordingColor)
                        .frame(width: 9, height: 9)
                        .accessibilityHidden(true)
                    Text("Recording")
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                        .layoutPriority(2)
                    Text(Self.elapsedString(context.date.timeIntervalSince(session.startedAt)))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                        .lineLimit(1)
                        .layoutPriority(1)
                    Spacer(minLength: 4)
                    Button(action: model.stopRecording) {
                        Image(systemName: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Self.recordingColor)
                    .controlSize(.small)
                    .help("Stop recording")
                    .accessibilityLabel("Stop recording")
                }
                HStack(spacing: 8) {
                    if let warning = model.recordingWarning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(Color(red: 0.85, green: 0.55, blue: 0.10))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else {
                        Text(session.candidate.appName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                    Toggle(isOn: Binding(
                        get: { model.microphoneIncluded },
                        set: { _ in model.toggleMicrophoneIncluded() }
                    )) {
                        Image(systemName: model.microphoneIncluded ? "mic.fill" : "mic.slash.fill")
                    }
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .help(model.microphoneIncluded ? "Exclude microphone from recording" : "Include microphone in recording")
                    Toggle(isOn: Binding(
                        get: { model.systemAudioIncluded },
                        set: { _ in model.toggleSystemAudioIncluded() }
                    )) {
                        Image(systemName: model.systemAudioIncluded ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    }
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .help(model.systemAudioIncluded ? "Exclude call audio from recording" : "Include call audio in recording")
                }
            }
            .padding(.vertical, 6)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recording in progress")
    }

    private static let recordingColor = Color(red: 0.92, green: 0.20, blue: 0.22)

    private static func elapsedString(_ duration: TimeInterval) -> String {
        let seconds = max(0, Int(duration))
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let remainingSeconds = seconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainingSeconds)
        }
        return String(format: "%02d:%02d", minutes, remainingSeconds)
    }
}

private struct ProcessingRow: View {
    let status: ProcessingStatus

    var body: some View {
        HStack(spacing: 10) {
            if let progress = status.progress {
                ProgressView(value: progress)
                    .progressViewStyle(.circular)
                    .controlSize(.small)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(status.title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(status.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

// A meeting in the background queue: waiting, transcribing, writing notes,
// or failed with its Retry. Failed jobs stay here until retried or removed,
// so dismissing a failure on the notch never loses the way back to its audio.
private struct JobRow: View {
    @ObservedObject var model: AppModel
    let job: ProcessingJob

    var body: some View {
        let status = AppModel.status(for: job)
        // The error is the text that matters, so it gets the row's width and
        // the actions sit underneath it.
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                switch job.state {
                case .failed:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityLabel("Failed")
                case .queued:
                    Image(systemName: "clock")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Waiting")
                case let .transcribing(progress):
                    ProgressView(value: progress)
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                case .analyzing:
                    ProgressView()
                        .controlSize(.small)
                }
                Text(status.title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
            }
            Text(status.detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            if case .failed = job.state {
                HStack(spacing: 8) {
                    Button("Retry") { model.retryJob(job.id) }
                        .controlSize(.small)
                    Menu {
                        if let audioURL = job.audioURL {
                            Button("Show Audio in Finder") { model.revealAudio(audioURL) }
                        }
                        Button("Remove from Queue") { model.removeJob(job.id) }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.button)
                    .buttonStyle(.borderless)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("The audio stays in the Recordings folder when removed")
                }
            }
        }
        .padding(.vertical, 4)
    }
}

// The title gets the full width (up to two lines); date, length and folder
// share a quiet second line, so titles aren't cut short by the date.
private struct MeetingRow: View {
    let record: TranscriptRecord
    let showsFolder: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(record.title)
                .font(.body.weight(.medium))
                .lineLimit(2)
            HStack(spacing: 4) {
                Text(Self.compactDate(record.startedAt))
                if record.duration > 0 {
                    Text("·")
                    Text("\(max(1, Int(record.duration / 60))) min")
                }
                if showsFolder, let folder = record.folder {
                    Text("·")
                    Text(folder)
                }
                if record.duration == 0, !showsFolder || record.folder == nil {
                    Text("·")
                    Text(record.sourceApplication)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(.vertical, 4)
    }

    private static func compactDate(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if Calendar.current.isDate(date, equalTo: .now, toGranularity: .year) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

private struct NoteDetailView: View {
    @ObservedObject var model: AppModel
    let record: TranscriptRecord
    @State private var infoPresented = false
    @State private var renamePrompted = false
    @State private var renameTitle = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(record.title)
                        .font(.title.weight(.semibold))
                        .textSelection(.enabled)
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, 20)

                if visibleTab == .notes {
                    if model.regeneratingNoteIDs.contains(record.id) {
                        StatusCard {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Writing notes…")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else if let failure = record.analysisFailureMessage {
                        StatusCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("No meeting notes")
                                    .font(.headline)
                                Text(failure)
                                    .foregroundStyle(.secondary)
                                Button("Regenerate Notes") {
                                    model.regenerateNotes(for: record)
                                }
                            }
                        }
                    } else if let analysis = record.analysis {
                        MarkdownSectionsView(markdown: analysis)
                    }
                } else {
                    TranscriptView(text: record.text)
                }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(record.id)
        .background(Color(nsColor: .textBackgroundColor))
        .modifier(SoftTopScrollEdge())
        .toolbar {
            ToolbarItem(placement: .principal) {
                if record.analysis != nil {
                    Picker("Section", selection: Binding(
                        get: { visibleTab },
                        set: { model.noteTab = $0 }
                    )) {
                        Text(NoteTab.notes.rawValue).tag(NoteTab.notes)
                        Text(NoteTab.transcript.rawValue).tag(NoteTab.transcript)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 180)
                }
            }
            ToolbarItemGroup {
                Button("Copy", systemImage: "doc.on.doc") {
                    if visibleTab == .notes, let analysis = record.analysis {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(analysis, forType: .string)
                    } else {
                        model.copyTranscript(record)
                    }
                }
                .help(visibleTab == .notes ? "Copy meeting notes" : "Copy transcript")

                Button("Info", systemImage: "info.circle") {
                    infoPresented.toggle()
                }
                .help("Meeting details")
                .popover(isPresented: $infoPresented, arrowEdge: .bottom) {
                    MeetingInfoView(record: record)
                }

                Menu {
                    Button("Regenerate Notes", systemImage: "arrow.clockwise") {
                        model.regenerateNotes(for: record)
                    }
                    .disabled(model.regeneratingNoteIDs.contains(record.id))
                    Button("Rename…", systemImage: "pencil") {
                        renameTitle = record.title
                        renamePrompted = true
                    }
                    Divider()
                    if model.obsidianVaultURL != nil {
                        Button("Open in Obsidian", systemImage: "arrow.up.forward.app") {
                            model.openInObsidian(record)
                        }
                    }
                    Button("Show in Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([record.markdownURL])
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .menuIndicator(.hidden)
                .help("More actions")
            }
        }
        .alert("Rename meeting", isPresented: $renamePrompted) {
            TextField("Title", text: $renameTitle)
            Button("Rename") { model.renameTranscript(record, to: renameTitle) }
            Button("Cancel", role: .cancel) {}
        }
    }

    // Notes-less records (legacy imports, analysis disabled) read as
    // transcript-only regardless of the picker's stored state.
    private var visibleTab: NoteTab {
        record.analysis == nil ? .transcript : model.noteTab
    }

    private var subtitle: String {
        var parts = [record.startedAt.formatted(date: .abbreviated, time: .shortened)]
        if record.duration > 0 {
            parts.append("\(max(1, Int(record.duration / 60))) min")
        }
        parts.append(record.sourceApplication)
        if let folder = record.folder {
            parts.append(folder)
        }
        return parts.joined(separator: "  ·  ")
    }
}

// A quiet in-document card for non-content states (regenerating, failed
// analysis) so errors live where the notes would be, with the fix in reach.
private struct StatusCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(.quaternary.opacity(0.5))
            )
    }
}

// Metadata that informs but isn't read every visit: kept out of the header,
// one ⓘ away.
private struct MeetingInfoView: View {
    let record: TranscriptRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            infoRow("Recorded", record.startedAt.formatted(date: .abbreviated, time: .shortened))
            if record.duration > 0 {
                infoRow("Duration", "\(max(1, Int(record.duration / 60))) min")
            }
            infoRow("Source", record.sourceApplication)
            infoRow("Folder", record.folder ?? "Unfiled")
            if !record.attendees.isEmpty {
                infoRow("Attendees", record.attendees.joined(separator: "\n"))
            }
            if let cost = record.cost {
                infoRow("Cost", String(format: "$%.4f", cost))
            }
            Divider()
            HStack(spacing: 8) {
                if let audioURL = record.audioURL,
                   FileManager.default.fileExists(atPath: audioURL.path) {
                    Button("Show Audio") {
                        NSWorkspace.shared.activateFileViewerSelecting([audioURL])
                    }
                }
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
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

// A deliberately small renderer for the note's known shapes: "##" headings,
// bullets, checkboxes, and paragraphs, with inline Markdown inside each line.
private struct MarkdownSectionsView: View {
    let markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(markdown.components(separatedBy: "\n").enumerated()), id: \.offset) { index, line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("## ") {
                    Text(String(trimmed.dropFirst(3)))
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .padding(.top, index == 0 ? 0 : 14)
                } else if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("- [x] ") {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: trimmed.hasPrefix("- [x] ") ? "checkmark.square.fill" : "square")
                            .font(.system(size: 12))
                            .foregroundStyle(trimmed.hasPrefix("- [x] ") ? Color.accentColor : Color.secondary)
                        inlineText(String(trimmed.dropFirst(6)))
                    }
                    .padding(.leading, 2)
                } else if trimmed.hasPrefix("- ") {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle()
                            .fill(.tertiary)
                            .frame(width: 4, height: 4)
                            .offset(y: -3)
                        inlineText(String(trimmed.dropFirst(2)))
                    }
                    .padding(.leading, 2)
                } else if !trimmed.isEmpty {
                    inlineText(trimmed)
                }
            }
        }
        .textSelection(.enabled)
    }

    private func inlineText(_ line: String) -> some View {
        Text((try? AttributedString(markdown: line)) ?? AttributedString(line))
            .font(.body)
            .lineSpacing(3)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// Renders "**Speaker** [0:00]" blocks as a conversation: speaker and time on
// a quiet label line, the utterance as readable body text.
struct TranscriptView: View {
    private struct Block: Identifiable {
        let id: Int
        let speaker: String?
        let timestamp: String?
        let text: String
    }

    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(blocks) { block in
                VStack(alignment: .leading, spacing: 4) {
                    if let speaker = block.speaker {
                        HStack(spacing: 6) {
                            Text(speaker)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(speaker == "Me" ? Color.accentColor : Color.secondary)
                            if let timestamp = block.timestamp {
                                Text(timestamp)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    Text(block.text)
                        .font(.body)
                        .lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .textSelection(.enabled)
    }

    private var blocks: [Block] {
        Self.parse(text).enumerated().map { index, block in
            Block(id: index, speaker: block.speaker, timestamp: block.timestamp, text: block.text)
        }
    }

    struct ParsedBlock: Equatable {
        let speaker: String?
        let timestamp: String?
        let text: String
    }

    // "**Speaker** [0:00]" on its own line, or "**Speaker:** text" with the
    // utterance on the same line: anything after the name and an optional
    // [m:ss] is the start of the body.
    static func parse(_ text: String) -> [ParsedBlock] {
        text.components(separatedBy: "\n\n").map { paragraph in
            let lines = paragraph.components(separatedBy: "\n")
            guard let header = lines.first,
                  header.hasPrefix("**"),
                  let nameEnd = header.range(of: "**", range: header.index(header.startIndex, offsetBy: 2)..<header.endIndex)
            else {
                return ParsedBlock(speaker: nil, timestamp: nil, text: paragraph)
            }
            var speaker = String(header[header.index(header.startIndex, offsetBy: 2)..<nameEnd.lowerBound])
                .trimmingCharacters(in: .whitespaces)
            if speaker.hasSuffix(":") { speaker.removeLast() }
            var remainder = header[nameEnd.upperBound...].trimmingCharacters(in: .whitespaces)
            if remainder.hasPrefix(":") { remainder = String(remainder.dropFirst()).trimmingCharacters(in: .whitespaces) }
            var timestamp: String?
            if remainder.hasPrefix("["), let close = remainder.firstIndex(of: "]") {
                timestamp = String(remainder[remainder.index(after: remainder.startIndex)..<close])
                remainder = String(remainder[remainder.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            }
            let body = ([remainder].filter { !$0.isEmpty } + lines.dropFirst()).joined(separator: "\n")
            return ParsedBlock(speaker: speaker, timestamp: timestamp, text: body)
        }
    }
}

// Notes and Transcript share one scroll view; give its top edge the same
// system scroll-edge effect in both.
private struct SoftTopScrollEdge: ViewModifier {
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
