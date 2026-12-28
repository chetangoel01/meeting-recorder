import SwiftUI

// The middle of the library: what is being recorded, what isn't finished, and
// the finished meetings by day.
struct MeetingListView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var library: LibraryState
    let list: MeetingList
    @FocusState private var searchIsFocused: Bool

    var body: some View {
        List(selection: $library.selection) {
            LiveMeetingRow(model: model)
                .selectionDisabled()

            if !list.needsAttention.isEmpty {
                Section("Needs Attention") { unfinished(list.needsAttention) }
            }
            if !list.inProgress.isEmpty {
                Section("In Progress") { unfinished(list.inProgress) }
            }
            ForEach(list.groups) { group in
                Section(group.title) {
                    ForEach(group.records) { record in
                        MeetingRow(
                            record: record,
                            detail: MeetingList.detail(of: record, showsFolder: library.scope == .all),
                            isNew: model.newMeetings.contains(record.id)
                        )
                        .tag(record.id)
                        .contextMenu { MeetingActions(model: model, library: library, record: record) }
                    }
                }
            }
        }
        .listStyle(.inset)
        .navigationTitle(library.scope.title)
        .navigationSubtitle(list.count == 1 ? "1 meeting" : "\(list.count) meetings")
        .searchable(text: $library.search, placement: .sidebar, prompt: "Search meetings")
        .searchFocused($searchIsFocused)
        .onChange(of: library.searchRequest) { searchIsFocused = true }
        .onDeleteCommand(perform: trashSelection)
        .toolbar {
            // A running recording has its Stop in the list.
            if model.canStartRecording {
                ToolbarItem(placement: .primaryAction) {
                    Button("Start Recording", systemImage: "record.circle", action: model.startManualRecording)
                        .help("Start recording")
                }
            }
        }
    }

    private func unfinished(_ jobs: [ProcessingJob]) -> some View {
        ForEach(jobs) { job in
            UnfinishedMeetingRow(job: job)
                .tag(job.id)
                .contextMenu { UnfinishedMeetingActions(model: model, library: library, job: job) }
        }
    }

    // The Delete key, while the list has the focus.
    private func trashSelection() {
        guard let selection = library.selection else { return }
        if let job = model.processingQueue.job(selection) {
            library.trash(job, from: model)
        } else if let record = model.transcripts.first(where: { $0.id == selection }) {
            library.trash(record, from: model)
        }
    }
}

extension LibraryState {
    // The next meeting takes the place of one that goes, so the Delete key can
    // be pressed again.
    func trash(_ record: TranscriptRecord, from model: AppModel) {
        let next = neighbor(of: record.id, in: model)
        model.trashTranscript(record)
        if selection == record.id { selection = next }
    }

    func trash(_ job: ProcessingJob, from model: AppModel) {
        let next = neighbor(of: job.id, in: model)
        model.trashUnfinished(job)
        if selection == job.id, model.processingQueue.job(job.id) == nil { selection = next }
    }

    func removeKeepingAudio(_ job: ProcessingJob, from model: AppModel) {
        let next = neighbor(of: job.id, in: model)
        model.removeKeepingAudio(job)
        if selection == job.id, model.processingQueue.job(job.id) == nil { selection = next }
    }

    private func neighbor(of meeting: UUID, in model: AppModel) -> UUID? {
        MeetingList(records: model.transcripts, queue: model.processingQueue, scope: scope, search: search)
            .neighbor(of: meeting)
    }
}

// MARK: - Rows

// The title gets the full width, up to two lines. Time, length and folder
// share a quieter line under it.
private struct MeetingRow: View {
    let record: TranscriptRecord
    let detail: String
    let isNew: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if isNew {
                    Image(systemName: "circle.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(.tint)
                        .accessibilityLabel("New")
                }
                Text(record.title)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                if case let .failed(failure) = record.notesState {
                    Spacer(minLength: 4)
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .help("No notes yet. \(failure.reason).")
                        .accessibilityLabel("No notes yet")
                }
            }
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 4)
    }
}

// A failed meeting says why under its name. One that is on its way says how
// far it is beside it.
private struct UnfinishedMeetingRow: View {
    let job: ProcessingJob

    var body: some View {
        if job.failure != nil {
            VStack(alignment: .leading, spacing: 3) {
                Text(job.title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Label {
                    Text(UnfinishedMeeting.shortStatus(job))
                        .foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityLabel("Needs attention")
                }
                .labelStyle(.titleAndIcon)
                .font(.caption)
                .lineLimit(1)
            }
            .padding(.vertical, 4)
        } else {
            HStack(spacing: 8) {
                Text(job.title)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if case let .transcribing(progress) = job.state {
                    ProgressView(value: progress)
                        .frame(width: 44)
                        .accessibilityHidden(true)
                }
                Text(UnfinishedMeeting.shortStatus(job))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .padding(.vertical, 2)
        }
    }
}

// What is going on right now, with the same choices as beside the camera and
// in the menu, so the library is a complete place to record from.
private struct LiveMeetingRow: View {
    @ObservedObject var model: AppModel

    var body: some View {
        switch model.liveMoment {
        case nil, .saved:
            // What was saved is already on its way below.
            EmptyView()
        case let .question(candidate):
            row("Record this meeting?", detail: candidate.name) {
                Button("Don’t Record", action: model.dismissPrompt)
                Button("Record", action: model.recordPromptedMeeting)
                    .buttonStyle(.borderedProminent)
            }
        case .starting:
            busy("Starting Recording…")
        case let .recording(session, sides):
            RecordingRow(model: model, session: session, sides: sides)
        case let .callEnded(session):
            row("Call ended", detail: "\(session.name). Still recording.") {
                Button("Keep Recording", action: model.keepRecording)
                Button("Stop", action: model.stopRecording)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
            }
        case .saving:
            busy("Saving Recording…")
        case let .cannotRecord(problem):
            row(problem.title, detail: problem.explanation) {
                Button("OK", action: model.dismissStatus)
                if let fix = problem.fix {
                    Button(fix.title) { model.fix(fix) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func row(
        _ title: String,
        detail: String,
        @ViewBuilder buttons: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) { buttons() }
                .controlSize(.small)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }

    private func busy(_ title: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(title)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }
}

private struct RecordingRow: View {
    @ObservedObject var model: AppModel
    let session: RecordingSession
    let sides: CallSides

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(.red)
                    .frame(width: 9, height: 9)
                    .accessibilityHidden(true)
                Text("Recording")
                    .font(.body.weight(.semibold))
                    .layoutPriority(1)
                TimelineView(.periodic(from: session.startedAt, by: 1)) { context in
                    Text(ElapsedTime.text(context.date.timeIntervalSince(session.startedAt)))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button("Stop Recording", systemImage: "stop.fill", action: model.stopRecording)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .help("Stop recording")
            }
            HStack(spacing: 8) {
                if sides.hasProblem, let missing = sides.missing {
                    Label(missing, systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(.orange)
                        .help(missing)
                } else if session.candidate.isIdentified {
                    Text(session.name)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Toggle(isOn: Binding(
                    get: { model.microphoneIncluded },
                    set: { _ in model.toggleMicrophoneIncluded() }
                )) {
                    Label("Microphone", systemImage: model.microphoneIncluded ? "mic.fill" : "mic.slash.fill")
                }
                .help(model.microphoneIncluded ? "Turn the microphone off" : "Turn the microphone on")
                Toggle(isOn: Binding(
                    get: { model.systemAudioIncluded },
                    set: { _ in model.toggleSystemAudioIncluded() }
                )) {
                    Label("Call Audio", systemImage: model.systemAudioIncluded ? "speaker.wave.2.fill" : "speaker.slash.fill")
                }
                .help(model.systemAudioIncluded ? "Turn call audio off" : "Turn call audio on")
            }
            .font(.caption)
            .lineLimit(1)
            .toggleStyle(.button)
        }
        .labelStyle(.iconOnly)
        .controlSize(.small)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recording in progress")
    }
}
