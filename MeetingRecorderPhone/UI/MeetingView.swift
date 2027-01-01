import SwiftUI

// One meeting: its notes and transcript, or why it isn't finished.
struct MeetingView: View {
    let model: PhoneModel
    let id: UUID
    @Binding var naming: Naming?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tab = Tab.notes
    @State private var hasOpenedTranscript = false
    @State private var showsDetails = false
    @State private var editsNotes = false

    private enum Tab: String, CaseIterable {
        case notes = "Notes"
        case transcript = "Transcript"
    }

    var body: some View {
        let record = model.transcripts.first { $0.id == id }
        let job = model.queue.job(id)
        let tabInFront = record.map(shown) ?? .notes

        // Side by side, so each stays where it was scrolled to.
        ZStack {
            if record == nil || record.map(hasNotes) == true {
                page(record, job, isShown: tabInFront == .notes) {
                    if let record {
                        notes(record)
                        if let text = record.ownNotes { OwnNotes(text: text, isFirst: record.notesState == .none && !model.isWritingNotes(for: id)) }
                    } else if let job {
                        unfinished(job)
                    }
                }
            }
            if let record, tabInFront == .transcript || hasOpenedTranscript {
                page(record, job, isShown: tabInFront == .transcript) { PhoneTranscriptView(text: record.text) }
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .smooth(duration: 0.3), value: Stage(record, job, isWriting: model.isWritingNotes(for: id)))
        .onChange(of: tab) { if tab == .transcript { hasOpenedTranscript = true } }
        .overlay {
            if record == nil, job == nil {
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
                        item: record.sharedText(notes: tabInFront == .notes, actionItems: false),
                        subject: Text(record.title)
                    )
                    let isCopied = model.copied == id
                    Menu(isCopied ? "Copied" : "More", systemImage: isCopied ? "checkmark" : "ellipsis") {
                        MeetingActions(model: model, record: record, naming: $naming, showsDetails: $showsDetails, editsNotes: $editsNotes) { dismiss() }
                    }
                    .contentTransition(.symbolEffect(.replace))
                    .animation(.smooth(duration: 0.25), value: isCopied)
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

    private func page(
        _ record: TranscriptRecord?,
        _ job: ProcessingJob?,
        isShown: Bool,
        @ViewBuilder content: () -> some View
    ) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if record != nil || job != nil {
                    // The transcript is saved before the meeting has a name.
                    // Until then it keeps the one it had.
                    heading(
                        job?.title ?? record?.title ?? "",
                        [
                            (record?.startedAt ?? job?.session.startedAt)?.formatted(date: .abbreviated, time: .shortened),
                            record.flatMap { MeetingLength.text($0.duration) },
                            record?.folder,
                        ].compactMap { $0 }.joined(separator: " · ")
                    )
                }
                content()
                    .transition(.opacity)
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
        .opacity(isShown ? 1 : 0)
        .animation(nil, value: isShown)
        .allowsHitTesting(isShown)
        .accessibilityHidden(!isShown)
    }

    // MARK: - Finished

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
                ButtonRow {
                    if let fix = failure.fix {
                        Button(fix.title) { model.fix(fix) }
                            .buttonStyle(PillStyle())
                    }
                    Button("Try Again") { model.rewriteNotes(for: record) }
                        .buttonStyle(PillStyle(kind: .quiet))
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
            StatusCard {
                Text(status.headline)
                    .font(.headline)
                if let progress = status.progress {
                    ProgressView(value: progress)
                        .tint(.primary)
                        .animation(.easeOut(duration: 0.3), value: progress)
                        .accessibilityLabel(status.headline)
                }
                Text(status.explanation)
                    .foregroundStyle(.secondary)
                ButtonRow {
                    if let fix = status.fix {
                        Button(fix.title) { model.fix(fix) }
                            .buttonStyle(PillStyle())
                    }
                    if let retryTitle = status.retryTitle {
                        Button(retryTitle) { model.retry(job.id) }
                            .buttonStyle(PillStyle(kind: .quiet))
                    }
                }
            }
            if job.failure != nil, let recording = job.audioURL {
                ShareLink("Share Recording", item: recording)
            }
        }
    }

    private func heading(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .pageTitle()
                .contentTransition(.opacity)
                .textSelection(.enabled)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
        }
    }

    // How far the meeting is. A step to the next one cross-fades.
    private struct Stage: Equatable {
        let title: String?
        let notes: NotesState?
        let headline: String?
        let isWriting: Bool

        init(_ record: TranscriptRecord?, _ job: ProcessingJob?, isWriting: Bool) {
            title = job?.title ?? record?.title
            notes = record?.notesState
            headline = job.map { UnfinishedMeeting($0).headline }
            self.isWriting = isWriting
        }
    }
}

// Large text needs a line for each button.
private struct ButtonRow<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout())
        layout { content }
    }
}

private struct StatusCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .raised()
    }
}

// Below the card, a fine line separates what belongs together.
private struct PlainSection<Content: View>: View {
    var hasLine = true
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, hasLine ? 18 : 0)
            .overlay(alignment: .top) {
                if hasLine { Divider() }
            }
    }
}

// MARK: - Text

private struct PhoneNotesView: View {
    let markdown: String

    var body: some View {
        let sections = Self.sections(of: NotesDocument(markdown: markdown).withoutActionItems.blocks)

        VStack(alignment: .leading, spacing: 18) {
            ForEach(Array(sections.enumerated()), id: \.offset) { index, blocks in
                // The first one is the summary, and often all that is read.
                if index == 0 {
                    rows(blocks, isSummary: true)
                        .padding(18)
                        .raised()
                } else {
                    PlainSection(hasLine: index > 1) { rows(blocks, isSummary: false) }
                }
            }
        }
        .textSelection(.enabled)
    }

    // Each starts with its heading.
    private static func sections(of blocks: [NotesDocument.Block]) -> [[NotesDocument.Block]] {
        blocks.reduce(into: []) { sections, block in
            if case .heading = block {
                sections.append([block])
            } else if sections.isEmpty {
                sections.append([block])
            } else {
                sections[sections.count - 1].append(block)
            }
        }
    }

    private func rows(_ blocks: [NotesDocument.Block], isSummary: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                row(block, isSummary: isSummary)
            }
        }
    }

    @ViewBuilder
    private func row(_ block: NotesDocument.Block, isSummary: Bool) -> some View {
        switch block {
        case let .heading(text):
            Text(inline(text))
                .font(isSummary ? .subheadline.weight(.medium) : .headline)
                .foregroundStyle(isSummary ? .secondary : .primary)
                .accessibilityAddTraits(.isHeader)
        case let .paragraph(text):
            line(text)
        case let .bullet(text, level):
            item(text, mark: "•", level: level)
        case let .numbered(text, number, level):
            item(text, mark: "\(number).", level: level)
        case let .quote(text):
            line(text)
                .foregroundStyle(.secondary)
                .padding(.leading, 14)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(.quaternary)
                        .frame(width: 3)
                }
        case let .table(table):
            rows(of: table)
        // Things to do are for the Mac.
        case .task:
            EmptyView()
        }
    }

    // An iPhone is too narrow for columns, so every row is a short block that
    // starts with its first cell.
    private func rows(of table: NotesDocument.Table) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(table.rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { Divider() }
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(table.fields(of: row).enumerated()), id: \.offset) { index, field in
                        if index == 0 {
                            line(field.value)
                                .fontWeight(.semibold)
                        } else {
                            let name = Text(inline(field.name + ": ")).foregroundStyle(.secondary)
                            Text("\(field.name.isEmpty ? Text(verbatim: "") : name)\(Text(inline(field.value)))")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(16)
        .background(.fill.tertiary, in: .rect(cornerRadius: 20))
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
    let isFirst: Bool

    var body: some View {
        PlainSection(hasLine: !isFirst) {
            Text("My notes")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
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
                                .foregroundStyle(speaker == "Me" ? .primary : .secondary)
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
                if let cost = record.cost { LabeledContent("Cost", value: CostEstimate.paid(cost)) }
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
