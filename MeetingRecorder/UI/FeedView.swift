import SwiftUI

// All meetings at a glance: what is going on, what isn't finished, and then one
// kind of row, by week. What is to be done and still open is inside a meeting.
struct FeedView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var library: LibraryState
    let list: MeetingList

    static let margin: CGFloat = 22
    // Longer lines are hard to read.
    private static let widest: CGFloat = 760

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    LiveMeetingCard(model: model)
                    unfinished("Needs Attention", list.needsAttention)
                    unfinished("In Progress", list.inProgress)
                    ForEach(MeetingFeed(list.records).groups) { group in
                        FeedHeader(title: group.title)
                        ForEach(group.records) { record in
                            FeedRow(
                                record: record,
                                isWriting: model.isWritingNotes(for: record.id)
                            )
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                            .modifier(RowSurface(
                                isFirst: record.id == group.records.first?.id,
                                isSelected: library.selection == record.id,
                                label: FeedRow.label(record, isNew: model.newMeetings.contains(record.id))
                            ) { library.open(record.id) })
                            .contextMenu { MeetingActions(model: model, library: library, record: record) }
                        }
                    }
                }
                .padding(.top, 10)
                .frame(maxWidth: Self.widest)
                .padding(.horizontal, Self.margin)
                .padding(.bottom, 30)
                .frame(maxWidth: .infinity)
            }
            .overlay {
                if list.isEmpty, !showsLiveCard { NoMeetings(model: model, library: library) }
            }
            .onAppear {
                // Back from a meeting, its row is where it was left.
                if let selection = library.selection { proxy.scrollTo(selection, anchor: .center) }
            }
            .onChange(of: library.selection) { _, selection in
                if let selection { proxy.scrollTo(selection) }
            }
            // Another folder starts at its top.
            .id(library.place)
        }
    }

    private var showsLiveCard: Bool {
        switch model.liveMoment {
        case nil, .saved: false
        default: true
        }
    }

    @ViewBuilder
    private func unfinished(_ title: String, _ jobs: [ProcessingJob]) -> some View {
        if !jobs.isEmpty {
            FeedHeader(title: title)
            ForEach(jobs) { job in
                UnfinishedRow(model: model, job: job, hasAPIKey: model.hasAPIKey)
                    .modifier(RowSurface(
                        isFirst: job.id == jobs.first?.id,
                        isSelected: library.selection == job.id,
                        label: "\(job.title), \(UnfinishedMeeting(job, hasAPIKey: model.hasAPIKey).headline)"
                    ) { library.open(job.id) })
                    .contextMenu { UnfinishedMeetingActions(model: model, library: library, job: job) }
            }
        }
    }
}

private struct FeedHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, RowSurface.inset)
            .padding(.top, 18)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Rows

// What it was, when, and two lines of what came out of it.
private struct FeedRow: View {
    let record: TranscriptRecord
    let isWriting: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(record.title)
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(MeetingFeed.when(record))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .lineLimit(1)
            if let about {
                Text(about)
                    .foregroundStyle(.primary.opacity(0.7))
                    .lineSpacing(2)
                    .lineLimit(2)
            }
        }
    }

    private var about: String? {
        if isWriting { return "Writing notes…" }
        if case let .failed(failure) = record.notesState { return "No notes yet. \(failure.reason)." }
        return record.gist
    }

    static func label(_ record: TranscriptRecord, isNew: Bool) -> String {
        [isNew ? "New" : nil, record.title, MeetingFeed.when(record), record.gist].compactMap { $0 }.joined(separator: ", ")
    }
}

// A failed meeting says why, and has the step that helps. One that is on its
// way says how far it is.
private struct UnfinishedRow: View {
    let model: AppModel
    let job: ProcessingJob
    let hasAPIKey: Bool

    var body: some View {
        let status = UnfinishedMeeting(job, hasAPIKey: hasAPIKey)

        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(job.title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Text(job.failure == nil ? UnfinishedMeeting.shortStatus(job) : status.explanation)
                    .monospacedDigit()
                    .foregroundStyle(.primary.opacity(0.7))
                    .lineSpacing(2)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            if let retryTitle = status.retryTitle {
                Button(retryTitle) { model.retryJob(job.id) }
            }
            if let fix = status.fix {
                Button(fix.title) { model.fix(fix) }
            }
        }
    }
}

// Lies on the page itself, with a fine line to the one above. The whole of it
// can be pressed, and what has an action of its own lies on top.
private struct RowSurface: ViewModifier {
    static let inset: CGFloat = 12

    let isFirst: Bool
    let isSelected: Bool
    let label: String
    let action: () -> Void

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, Self.inset)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                Button(action: action) { Color.clear }
                    .buttonStyle(SurfaceStyle(outline: .rect(cornerRadius: 10, style: .continuous), isSelected: isSelected))
                    .accessibilityLabel(label)
            }
            .overlay(alignment: .top) {
                if !isFirst { Divider().padding(.horizontal, Self.inset) }
            }
    }
}

// MARK: - Nothing to show

private struct NoMeetings: View {
    let model: AppModel
    let library: LibraryState

    var body: some View {
        if !library.search.isEmpty {
            ContentUnavailableView.search(text: library.search)
        } else if library.scope != .all {
            ContentUnavailableView(
                "No Meetings in “\(library.scope.title)”",
                systemImage: "folder",
                description: Text("Move To in a meeting’s menu puts it in a folder.")
            )
        } else {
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
                .fixedSize()
            }
        }
    }
}
