import AVFoundation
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
    @State private var player = RecordingPlayer()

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
        .safeAreaBar(edge: .bottom) {
            // A recording has the sound and this place for itself.
            if player.isReady, model.recorderState == .idle {
                PlayerBar(player: player, recorder: model.recorder)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: player.isReady)
        .task(id: record?.audioURL) {
            if let audio = record?.audioURL { await player.load(audio) }
        }
        .onChange(of: model.recorderState == .idle) { _, isIdle in
            if !isIdle { player.pause() }
        }
        // A call, or another app that plays something.
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main)) { _ in
            player.pause()
        }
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
                        item: record.sharedText(notes: tabInFront == .notes),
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
        .onDisappear {
            if model.meetingInFront == id { model.meetingInFront = nil }
            player.pause()
        }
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
                            record?.folder,
                            (record?.startedAt ?? job?.session.startedAt).map(Self.when),
                            record.flatMap { MeetingLength.text($0.duration) },
                        ].compactMap { $0 }.joined(separator: " · "),
                        dot: record?.folder.map { FolderLook($0, among: model.folders).color }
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
            PhoneNotesView(model: model, record: record)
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

    private static func when(_ date: Date) -> String {
        "\(MeetingFeed.day(date)), \(date.formatted(date: .omitted, time: .shortened))"
    }

    private func heading(_ title: String, _ detail: String, dot: Color?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .pageTitle()
                .contentTransition(.opacity)
                .textSelection(.enabled)
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if let dot {
                    Circle()
                        .fill(dot)
                        .frame(width: 8, height: 8)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 }
                }
                Text(detail)
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
            }
            .font(.subheadline)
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

// A fine line separates what belongs together.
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
    let model: PhoneModel
    let record: TranscriptRecord

    var body: some View {
        let sections = Self.ordered(Self.sections(of: NotesDocument(markdown: record.analysis ?? "").blocks))

        VStack(alignment: .leading, spacing: 20) {
            ForEach(Array(sections.enumerated()), id: \.offset) { index, blocks in
                // The first one is what the meeting was about. It is read first
                // and needs no name.
                if index == 0 {
                    lead(blocks)
                } else {
                    PlainSection { rows(blocks) }
                }
            }
        }
        .textSelection(.enabled)
    }

    private func lead(_ blocks: [NotesDocument.Block]) -> some View {
        var blocks = blocks
        if case let .heading(text) = blocks.first, blocks.count > 1, text.lowercased() == "summary" { blocks.removeFirst() }
        return VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                if index == 0, case let .paragraph(text) = block {
                    line(text).font(.title3)
                } else {
                    row(block)
                }
            }
        }
    }

    // What is to be done and what is still open come right after the summary,
    // as in the list. The file keeps its own order.
    private static func ordered(_ sections: [[NotesDocument.Block]]) -> [[NotesDocument.Block]] {
        guard let first = sections.first else { return [] }
        let rest = sections.dropFirst()
        func rank(_ blocks: [NotesDocument.Block]) -> Int {
            if blocks.contains(where: { if case .task = $0 { true } else { false } }) { return 0 }
            return isAboutQuestions(blocks) ? 1 : 2
        }
        return [first] + (0...2).flatMap { place in rest.filter { rank($0) == place } }
    }

    private static func isAboutQuestions(_ blocks: [NotesDocument.Block]) -> Bool {
        if case let .heading(text) = blocks.first { MeetingDigest.isAboutQuestions(text) } else { false }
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

    private func rows(_ blocks: [NotesDocument.Block]) -> some View {
        let areQuestions = Self.isAboutQuestions(blocks)
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                if areQuestions, case let .bullet(text, 0) = block {
                    QuestionRow(text: InlineMarkdown.plain(text))
                        .padding(.vertical, -6)
                } else {
                    row(block)
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ block: NotesDocument.Block) -> some View {
        switch block {
        case let .heading(text):
            Text(inline(text))
                .font(.headline)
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
        case let .task(task, level):
            TaskRow(model: model, record: record, task: task)
                .padding(.vertical, -6)
                .padding(.leading, CGFloat(level) * 18)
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

// MARK: - Listening

// At the bottom of a meeting whose sound was kept.
private struct PlayerBar: View {
    let player: RecordingPlayer
    let recorder: PhoneRecorder
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 13) {
            Button { player.isPlaying ? player.pause() : player.play(with: recorder) } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(Color(.systemBackground))
                    .frame(width: 48, height: 48)
                    .background(.primary, in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(PressedStyle())
            .accessibilityLabel(player.isPlaying ? "Pause Recording" : "Play Recording")
            TimelineView(.periodic(from: .now, by: player.isPlaying ? 0.1 : 3600)) { _ in
                let time = player.time
                HStack(spacing: 13) {
                    bars(until: time / player.duration)
                    Text(ElapsedTime.text(time > 0 ? time : player.duration))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 18)
        .frame(height: 72)
        // Glass would turn the button and the bars grey.
        .background { RaisedSurface(outline: .rect(cornerRadius: 24, style: .continuous)) }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
    }

    private func bars(until fraction: Double) -> some View {
        GeometryReader { space in
            HStack(spacing: 2) {
                ForEach(Array(player.levels.enumerated()), id: \.offset) { index, level in
                    Capsule()
                        .fill(.primary.opacity(Double(index) < fraction * Double(player.levels.count) ? 1 : 0.22))
                        .frame(height: 4 + CGFloat(level) * 30)
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { player.seek(to: $0.location.x / space.size.width) })
        }
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(ElapsedTime.text(player.time)) of \(ElapsedTime.text(player.duration))")
        .accessibilityAdjustableAction { direction in
            let step = 15 / player.duration
            player.seek(to: player.time / player.duration + (direction == .increment ? step : -step))
        }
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

// Something to do. The box writes into the file, so the
// Mac has it too.
private struct TaskRow: View {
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

private struct QuestionRow: View {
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
