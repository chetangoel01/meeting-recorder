import SwiftUI

// One meeting: its notes and transcript, or why it isn't finished.
struct MeetingView: View {
    let model: PhoneModel
    let id: UUID
    @Binding var naming: Naming?
    @Environment(\.dismiss) private var dismiss
    @State private var tab = Tab.notes
    @State private var showsDetails = false
    @State private var editsNotes = false

    private enum Tab: String, CaseIterable {
        case notes = "Notes"
        case transcript = "Transcript"
    }

    var body: some View {
        let record = model.transcripts.first { $0.id == id }

        ScrollView {
            Group {
                if let record {
                    page(record)
                } else if let job = model.queue.job(id) {
                    unfinished(job)
                }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
        .overlay {
            if record == nil, model.queue.job(id) == nil {
                ContentUnavailableView("This Meeting Is Gone", systemImage: "text.document")
            }
        }
        .recordingPanel(of: model)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let record {
                if hasNotes(record) {
                    ToolbarItem(placement: .principal) {
                        Picker("Show", selection: $tab) {
                            ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    ShareLink(
                        item: record.sharedText(notes: shown(record) == .notes, actionItems: false),
                        subject: Text(record.title)
                    )
                    Menu("More", systemImage: "ellipsis") {
                        MeetingActions(model: model, record: record, naming: $naming, showsDetails: $showsDetails, editsNotes: $editsNotes) { dismiss() }
                    }
                }
            }
        }
        .sheet(isPresented: $showsDetails) {
            if let record { MeetingDetails(record: record) }
        }
        .sheet(isPresented: $editsNotes) {
            if let record { OwnNotesSheet(model: model, record: record) }
        }
        .onAppear {
            model.meetingInFront = id
            model.markSeen(id)
        }
        .onDisappear { if model.meetingInFront == id { model.meetingInFront = nil } }
    }

    private func hasNotes(_ record: TranscriptRecord) -> Bool {
        record.notesState != .none || record.ownNotes != nil || model.isWritingNotes(for: record.id)
    }

    // A meeting without notes shows its transcript.
    private func shown(_ record: TranscriptRecord) -> Tab {
        hasNotes(record) ? tab : .transcript
    }

    // MARK: - Finished

    private func page(_ record: TranscriptRecord) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            heading(
                record.title,
                [
                    record.startedAt.formatted(date: .abbreviated, time: .shortened),
                    MeetingLength.text(record.duration),
                    record.folder,
                ].compactMap { $0 }.joined(separator: " · ")
            )
            switch shown(record) {
            case .notes:
                notes(record)
                if let text = record.ownNotes { OwnNotes(text: text) }
            case .transcript: PhoneTranscriptView(text: record.text)
            }
        }
    }

    @ViewBuilder
    private func notes(_ record: TranscriptRecord) -> some View {
        if model.isWritingNotes(for: record.id) {
            StatusCard {
                HStack(spacing: 10) {
                    ProgressView()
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
                HStack {
                    if let fix = failure.fix {
                        Button(fix.title) { model.fix(fix) }
                            .buttonStyle(.borderedProminent)
                    }
                    Button("Try Again") { model.rewriteNotes(for: record) }
                        .buttonStyle(.bordered)
                }
            }
        } else if record.notesState == .written {
            PhoneNotesView(markdown: record.analysis ?? "")
        }
    }

    // MARK: - Unfinished

    private func unfinished(_ job: ProcessingJob) -> some View {
        let status = UnfinishedMeeting(job, hasAPIKey: model.hasAPIKey)
        return VStack(alignment: .leading, spacing: 20) {
            heading(job.title, job.session.startedAt.formatted(date: .abbreviated, time: .shortened))
            StatusCard {
                Text(status.headline)
                    .font(.headline)
                if let progress = status.progress {
                    ProgressView(value: progress)
                        .accessibilityLabel(status.headline)
                }
                Text(status.explanation)
                    .foregroundStyle(.secondary)
                HStack {
                    if let fix = status.fix {
                        Button(fix.title) { model.fix(fix) }
                            .buttonStyle(.borderedProminent)
                    }
                    if let retryTitle = status.retryTitle {
                        Button(retryTitle) { model.retry(job.id) }
                            .buttonStyle(.bordered)
                    }
                }
            }
            if job.failure != nil, let recording = job.audioURL {
                ShareLink("Share Recording", item: recording)
            }
        }
    }

    private func heading(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.title.bold())
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

private struct StatusCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.fill.tertiary, in: .rect(cornerRadius: 20))
    }
}

// MARK: - Text

private struct PhoneNotesView: View {
    let markdown: String

    var body: some View {
        let blocks = NotesDocument(markdown: markdown).withoutActionItems.blocks

        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                row(block, isFirst: index == 0)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func row(_ block: NotesDocument.Block, isFirst: Bool) -> some View {
        switch block {
        case let .heading(text):
            Text(inline(text))
                .font(.title3.weight(.semibold))
                .padding(.top, isFirst ? 0 : 12)
                .accessibilityAddTraits(.isHeader)
        case let .paragraph(text):
            line(text)
        case let .bullet(text, level):
            item(text, mark: "•", level: level)
        case let .numbered(text, number, level):
            item(text, mark: "\(number).", level: level)
        // Things to do are for the Mac.
        case .task:
            EmptyView()
        }
    }

    private func item(_ text: String, mark: String, level: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(mark)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            line(text)
        }
        .padding(.leading, CGFloat(level) * 18)
    }

    private func line(_ text: String) -> some View {
        Text(inline(text))
            .lineSpacing(3)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

// As they were typed.
private struct OwnNotes: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("My notes")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .padding(.top, 2)
    }
}

private struct PhoneTranscriptView: View {
    let text: String

    var body: some View {
        let blocks = TranscriptDocument(markdown: text).blocks

        // An hour of talk is a lot of text to lay out at once.
        LazyVStack(alignment: .leading, spacing: 16) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                VStack(alignment: .leading, spacing: 3) {
                    if let speaker = block.speaker {
                        HStack(spacing: 6) {
                            Text(speaker)
                                .fontWeight(.semibold)
                                .foregroundStyle(speaker == "Me" ? Color.accentColor : .secondary)
                            if let timestamp = block.timestamp {
                                Text(timestamp)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .font(.footnote)
                    }
                    Text(block.text)
                        .lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .textSelection(.enabled)
    }
}

// MARK: - Actions

// What can be done with a finished meeting, in its menu and in the list.
struct MeetingActions: View {
    let model: PhoneModel
    let record: TranscriptRecord
    @Binding var naming: Naming?
    var showsDetails: Binding<Bool>?
    var editsNotes: Binding<Bool>?
    var deleted: () -> Void = {}

    var body: some View {
        let hasNotes = record.notesState == .written
        // Its notes are being written, into the file where it is now.
        let isUnfinished = model.queue.job(record.id) != nil

        Section {
            if !record.readableNotes.isEmpty {
                Button("Copy Notes", systemImage: "doc.on.doc") { model.copyNotes(record) }
            }
            Button("Copy Transcript", systemImage: hasNotes ? "text.quote" : "doc.on.doc") { model.copyTranscript(record) }
            if let audio = record.audioURL, FileManager.default.fileExists(atPath: audio.path) {
                ShareLink("Share Recording", item: audio)
            }
        }
        Section {
            if let editsNotes {
                Button(record.ownNotes == nil ? "Add My Notes…" : "Edit My Notes…", systemImage: "square.and.pencil") {
                    editsNotes.wrappedValue = true
                }
                .disabled(isUnfinished || model.isWritingNotes(for: record.id))
            }
            Button("Rename…", systemImage: "pencil") { naming = .meeting(record) }
                .disabled(isUnfinished)
            Menu("Move To", systemImage: "folder") {
                Picker("Folder", selection: Binding(
                    get: { record.folder },
                    set: { model.move(record, toFolder: $0) }
                )) {
                    Text("Unfiled").tag(String?.none)
                    ForEach(model.folders, id: \.self) { Text($0).tag(Optional($0)) }
                }
                .pickerStyle(.inline)
                Button("New Folder…", systemImage: "folder.badge.plus") { naming = .newFolder(for: record) }
            }
            .disabled(isUnfinished)
            Button(hasNotes ? "Write Notes Again" : "Write Notes", systemImage: "arrow.clockwise") {
                model.rewriteNotes(for: record)
            }
            .disabled(model.isWritingNotes(for: record.id))
            if let showsDetails {
                Button("Details", systemImage: "info.circle") { showsDetails.wrappedValue = true }
            }
        }
        DeleteButton {
            deleted()
            model.delete(record)
        }
        .disabled(isUnfinished)
    }
}

// There is no Trash on the iPhone, so deleting takes a second tap.
struct DeleteButton: View {
    let action: () -> Void

    var body: some View {
        Menu("Delete", systemImage: "trash") {
            Button("Delete Meeting", systemImage: "trash", role: .destructive, action: action)
        }
        .tint(.red)
    }
}

private struct MeetingDetails: View {
    let record: TranscriptRecord
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                LabeledContent("Recorded", value: record.startedAt.formatted(date: .abbreviated, time: .shortened))
                if let length = MeetingLength.text(record.duration) { LabeledContent("Length", value: length) }
                LabeledContent("Source", value: record.sourceApplication)
                LabeledContent("Folder", value: record.folder ?? "Unfiled")
                if let cost = record.cost { LabeledContent("Cost", value: String(format: "$%.4f", cost)) }
                if !record.attendees.isEmpty {
                    Section("Attendees") { ForEach(record.attendees, id: \.self) { Text($0) } }
                }
            }
            .navigationTitle("Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", role: .close) { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
