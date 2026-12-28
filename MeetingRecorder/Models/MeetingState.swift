import Foundation

extension ProcessingJob {
    var failure: MeetingFailure? {
        guard case let .failed(message) = state else { return nil }
        return MeetingFailure(message: message)
    }
}

// "42%", for how far a transcript is.
enum Percentage {
    static func text(_ progress: Double) -> String {
        "\(Int(min(max(progress, 0), 1) * 100))%"
    }
}

// What there is to read in a finished meeting.
enum NotesState: Equatable, Sendable {
    case written
    // Notes are switched off, or this meeting never had any.
    case none
    case failed(MeetingFailure)
}

extension TranscriptRecord {
    var notesState: NotesState {
        if let message = analysisFailureMessage { return .failed(AnalysisPlaceholder.failure(from: message)) }
        guard let analysis, !analysis.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .none }
        return .written
    }

    // All there is to read beside the transcript, as Markdown: the written
    // notes, and what the person typed during the meeting.
    var readableNotes: String {
        [
            notesState == .written ? analysis : nil,
            ownNotes.map { "\(MeetingNote.ownNotesHeading)\n\n\($0)" },
        ].compactMap { $0 }.joined(separator: "\n\n")
    }
}
