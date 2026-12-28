import ActivityKit
import AppIntents
import Foundation

// The Live Activity of a recording, as far as the app and its extension share
// it: the app says what is going on, the extension draws it.
struct RecordingActivityAttributes: ActivityAttributes {
    enum Phase: Codable, Hashable, Sendable {
        // The moment a timer counts from. Pauses are left out, so it isn't
        // always when the recording began.
        case recording(since: Date)
        case paused(after: TimeInterval)
        // Something else has the microphone, such as a phone call.
        case interrupted(after: TimeInterval)
        case saving
    }

    // What tapping the activity opens.
    static let link = URL(string: "meetingrecorder://recording")!

    struct ContentState: Codable, Hashable, Sendable {
        // Nil when it is just a recording.
        var name: String?
        var phase: Phase
    }
}

// The buttons in the Live Activity. Their intents run in the app, which
// installs what they do.
@MainActor
enum RecordingButton {
    case pause, resume, stop

    static var press: ((RecordingButton) async -> Void)?
}

struct PauseRecordingIntent: LiveActivityIntent, AudioRecordingIntent {
    static let title: LocalizedStringResource = "Pause Recording"
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        await RecordingButton.press?(.pause)
        return .result()
    }
}

struct ResumeRecordingIntent: LiveActivityIntent, AudioRecordingIntent {
    static let title: LocalizedStringResource = "Resume Recording"
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        await RecordingButton.press?(.resume)
        return .result()
    }
}

struct FinishRecordingIntent: LiveActivityIntent, AudioRecordingIntent {
    static let title: LocalizedStringResource = "Finish Recording"
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        await RecordingButton.press?(.stop)
        return .result()
    }
}

// The control in Control Center can start a recording while the app is in the
// background, which the iPhone only allows to an audio recording intent.
extension RecordMeetingIntent: AudioRecordingIntent {}
