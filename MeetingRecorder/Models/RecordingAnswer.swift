import Foundation

// What Spotlight, Shortcuts and Siri answer to Start Recording and Stop
// Recording.
enum RecordingAnswer: Equatable, Sendable {
    case started(RecordingSession)
    case alreadyRecording(RecordingSession)
    // Takes longer than anyone waits for an answer, for example because macOS
    // is asking about the microphone.
    case starting
    case notRecording
    case saving
    case saved(next: String?)
    // The recording is kept, but it won't turn into notes by itself.
    case unfinished(MeetingFailure)

    var text: String {
        switch self {
        case let .started(session):
            session.candidate.isIdentified ? "Recording “\(session.name)”." : "Recording."
        case let .alreadyRecording(session):
            session.candidate.isIdentified
                ? "“\(session.name)” is already being recorded."
                : "A recording is already running."
        case .starting:
            "Starting the recording…"
        case .notRecording:
            "Nothing is being recorded."
        case .saving:
            "Saving the recording…"
        case let .saved(next):
            ["Saved.", next].compactMap { $0 }.joined(separator: " ")
        case let .unfinished(failure):
            "Saved, but \(failure.reasonAfterBecause)."
        }
    }
}
