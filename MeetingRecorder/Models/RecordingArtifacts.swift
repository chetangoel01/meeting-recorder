import Foundation

// What a recording leaves behind, and what can go wrong on the way to a
// finished meeting.
enum RecordingError: LocalizedError {
    case alreadyRecording
    case couldNotCreateRecording
    // Nobody answered when macOS asked.
    case systemAudioNotAllowed
    case noAudioCaptured
    case captureInterrupted(String)
    case durationMismatch(expected: TimeInterval, actual: TimeInterval)
    case exportFailed(String)
    case mergeFailed(String)

    var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            return "A recording is already in progress."
        case .couldNotCreateRecording:
            return "The recording output could not be created."
        case .systemAudioNotAllowed:
            return "System audio recording is required to record other participants."
        case .noAudioCaptured:
            return "Recording stopped because no call audio was arriving."
        case let .captureInterrupted(message):
            return "Recording stopped when audio capture failed: \(message) Partial audio was kept."
        case let .durationMismatch(expected, actual):
            return "The saved audio is only \(Self.duration(actual)) of a \(Self.duration(expected)) recording. Partial audio was kept."
        case let .exportFailed(reason):
            return "The captured meeting could not be converted to an audio file: \(reason)"
        case let .mergeFailed(reason):
            return "The captured audio could not be merged (\(reason)). Every segment was kept and will be recovered the next time Meeting Recorder opens."
        }
    }

    private static func duration(_ value: TimeInterval) -> String {
        let seconds = max(0, Int(value.rounded()))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

struct RecordingDurationValidator {
    static func isComplete(expected: TimeInterval, actual: TimeInterval) -> Bool {
        guard expected >= 15 else { return actual >= max(1, expected - 3) }
        let permittedShortfall = max(8, expected * 0.03)
        return actual + permittedShortfall >= expected
    }
}

// The combined file is the retained recording; the per-source tracks share its
// timeline origin and exist only to attribute transcript lines to Me or Them.
struct RecordingArtifacts: Equatable, Codable, Sendable {
    let combinedURL: URL
    let microphoneURL: URL?
    let systemURL: URL?

    var trackURLs: [URL] {
        [microphoneURL, systemURL].compactMap { $0 }
    }
}

enum ProcessingError: LocalizedError {
    case missingAPIKey
    case unreadableTranscript
    case unsupportedFile

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "You aren’t signed in to OpenRouter."
        case .unreadableTranscript:
            return "The file is empty or isn’t plain text."
        case .unsupportedFile:
            return "Only audio, video and text files can be imported."
        }
    }
}
