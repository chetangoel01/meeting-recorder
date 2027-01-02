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
    @State private var isTitleAway = false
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
        // The transcript is saved before the meeting has a name. Until then it
        // keeps the one it had.
        let title = job?.title ?? record?.title ?? ""
        let audio = record?.audioURL ?? job?.audioURL

        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if record != nil || job != nil { heading(title, record, job) }
                content(record, job)
                    .transition(.opacity)
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.top, 4)
            .padding(.bottom, 30)
            .frame(maxWidth: .infinity)
        }
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 40 } action: { isTitleAway = $1 }
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .smooth(duration: 0.3), value: Stage(record, job, isWriting: model.isWritingNotes(for: id)))
        .overlay {
            if record == nil, job == nil {
                ContentUnavailableView("This Meeting Is Gone", systemImage: "text.document")
            }
        }
        .background(Color.page.ignoresSafeArea())
        // A recording has the sound and this place for itself.
        .recordArea(of: model, hasOther: player.isReady) { PlayerBar(player: player, recorder: model.recorder) }
        .task(id: audio) {
            if let audio { await player.load(audio) }
        }
        .onChange(of: model.recorderState == .idle) { _, isIdle in
            if !isIdle { player.pause() }
        }
        // A call, or another app that plays something.
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main)) { _ in
            player.pause()
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        // Small in the bar, once the large one has scrolled away.
        .toolbar(removing: isTitleAway ? nil : .title)
        .toolbar {
            if let record {
                ToolbarItem(placement: .topBarTrailing) {
                    let isCopied = model.copied == id
                    Menu(isCopied ? "Copied" : "More", systemImage: isCopied ? "checkmark" : "ellipsis") {
                        ShareLink(
                            shown(record) == .notes ? "Share Notes…" : "Share Transcript…",
                            item: record.sharedText(notes: shown(record) == .notes),
                            subject: Text(record.title)
                        )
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

    private func heading(_ title: String, _ record: TranscriptRecord?, _ job: ProcessingJob?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .pageTitle()
                .contentTransition(.opacity)
                .textSelection(.enabled)
            Text(
                [
                    (record?.startedAt ?? job?.session.startedAt).map(Self.when),
                    record.flatMap { MeetingLength.text($0.duration) },
                    record?.folder,
                ].compactMap { $0 }.joined(separator: " · ")
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .contentTransition(.opacity)
            .padding(.top, 5)
            if let record, hasNotes(record) {
                Picker("Show", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .padding(.top, 18)
            }
        }
        .padding(.horizontal, 20)
    }

    private static func when(_ date: Date) -> String {
        "\(MeetingFeed.day(date)), \(date.formatted(date: .omitted, time: .shortened))"
    }

    @ViewBuilder
    private func content(_ record: TranscriptRecord?, _ job: ProcessingJob?) -> some View {
        if let record {
            if shown(record) == .notes {
                VStack(alignment: .leading, spacing: 26) {
                    notes(record)
                    if let text = record.ownNotes { OwnNotes(text: text) }
                }
                .padding(.top, 26)
                .padding(.horizontal, 20)
            } else {
                PhoneTranscriptView(text: record.text, player: player) { seconds in
                    player.seek(to: seconds / player.duration)
                    if model.recorderState == .idle { player.play(with: model.recorder) }
                }
                .padding(.top, 12)
            }
        } else if let job {
            VStack(alignment: .leading, spacing: 26) {
                unfinished(job)
                if let text = job.ownNotes { OwnNotes(text: text) }
            }
            .padding(.top, 26)
            .padding(.horizontal, 20)
        }
    }

    // MARK: - Finished

    @ViewBuilder
    private func notes(_ record: TranscriptRecord) -> some View {
        if model.isWritingNotes(for: record.id) {
            NotesSection("Summary") {
                Text("Writing notes…")
                    .foregroundStyle(.secondary)
            }
        } else if case let .failed(failure) = record.notesState {
            NotesSection("No notes yet") {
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
            NotesSection(status.headline + (job.failure == nil ? "…" : "")) {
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

// A heading and what belongs to it, on the page itself.
private struct NotesSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Text

private struct PhoneNotesView: View {
    let model: PhoneModel
    let record: TranscriptRecord

    var body: some View {
        let sections = Self.ordered(Self.sections(of: NotesDocument(markdown: record.analysis ?? "").blocks))

        VStack(alignment: .leading, spacing: 26) {
            ForEach(Array(sections.enumerated()), id: \.offset) { index, blocks in
                if case let .heading(text) = blocks.first {
                    NotesSection(InlineMarkdown.plain(text)) { rows(Array(blocks.dropFirst())) }
                } else {
                    NotesSection(index == 0 ? "Summary" : "") { rows(blocks) }
                }
            }
        }
        .textSelection(.enabled)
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
        VStack(alignment: .leading, spacing: 11) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in row(block) }
        }
    }

    @ViewBuilder
    private func row(_ block: NotesDocument.Block) -> some View {
        switch block {
        case .heading:
            EmptyView()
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
                .padding(.vertical, -4)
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
        .background(Color.card, in: .rect(cornerRadius: 16, style: .continuous))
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
        NotesSection("My notes") {
            Text(text)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
    }
}

// Each passage says when it was. Where the sound was kept, a tap plays it from
// there.
private struct PhoneTranscriptView: View {
    let text: String
    let player: RecordingPlayer
    let play: (TimeInterval) -> Void
    @State private var current: Int?

    private struct Passage: Identifiable {
        let id: Int
        let block: TranscriptDocument.Block
        let start: TimeInterval?
    }

    var body: some View {
        let passages = TranscriptDocument(markdown: text).blocks.enumerated().map {
            Passage(id: $0, block: $1, start: $1.timestamp.flatMap(TranscriptDocument.seconds))
        }
        let starts = passages.map(\.start)

        // An hour of talk is a lot of text to lay out at once.
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(passages) { passage in
                if player.isReady, let start = passage.start, start < player.duration {
                    Button { play(start) } label: { row(passage.block) }
                        .buttonStyle(PressedStyle(scale: 0.99))
                        .background {
                            if passage.id == current {
                                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.card)
                            }
                        }
                        .accessibilityHint("Plays the recording from here")
                        .accessibilityAddTraits(passage.id == current ? .isSelected : [])
                        // A button's text can't be selected.
                        .contextMenu {
                            Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = passage.block.text }
                        }
                } else {
                    row(passage.block)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(.horizontal, 8)
        .onChange(of: player.position, initial: true) { mark(starts) }
        .task(id: player.isPlaying) {
            while player.isPlaying, !Task.isCancelled {
                mark(starts)
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    // The passage that is heard. None before anything was played.
    private func mark(_ starts: [TimeInterval?]) {
        let time = player.time
        let heard = player.isPlaying || time > 0
            // What is played from a passage begins a hair before it.
            ? starts.lastIndex { $0.map { $0 <= time + 0.1 } ?? false }
            : nil
        if heard != current { current = heard }
    }

    private func row(_ block: TranscriptDocument.Block) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if block.speaker != nil || block.timestamp != nil {
                HStack(spacing: 6) {
                    if let speaker = block.speaker { Text(speaker).fontWeight(.semibold) }
                    if let timestamp = block.timestamp { Text(timestamp).monospacedDigit() }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            Text(block.text)
                .foregroundStyle(.primary)
                .lineSpacing(3)
                .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .contentShape(.rect)
    }
}

// MARK: - Listening

// At the bottom of a meeting whose sound was kept.
private struct PlayerBar: View {
    let player: RecordingPlayer
    let recorder: PhoneRecorder

    var body: some View {
        HStack(spacing: 10) {
            Button { player.isPlaying ? player.pause() : player.play(with: recorder) } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 24))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(PressedStyle())
            .accessibilityLabel(player.isPlaying ? "Pause Recording" : "Play Recording")
            TimelineView(.periodic(from: .now, by: player.isPlaying ? 0.1 : 3600)) { _ in
                let time = player.time
                HStack(spacing: 12) {
                    digits(ElapsedTime.text(time))
                    track(until: time / player.duration)
                    digits("-" + ElapsedTime.text(player.duration - time))
                }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 20)
        .padding(.vertical, 9)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private func digits(_ text: String) -> some View {
        Text(text)
            .font(.footnote.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
            .accessibilityHidden(true)
    }

    private func track(until fraction: Double) -> some View {
        GeometryReader { space in
            Capsule()
                .fill(.fill.secondary)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(.primary)
                        .frame(width: space.size.width * min(max(fraction, 0), 1))
                }
                .clipShape(.capsule)
                .frame(height: 6)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged { player.seek(to: $0.location.x / space.size.width) })
        }
        .frame(height: 44)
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
