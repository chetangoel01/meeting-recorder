import AppIntents

// Start and Stop Recording for the Action button, Siri and Shortcuts.
struct StartRecordingIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Start Recording"
    static let description: IntentDescription? = "Records the meeting you’re in with the microphone."

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = PhoneModel.shared
        guard model.activeRecording == nil else { return .result(dialog: "A recording is already running.") }
        try await model.startRecording()
        return .result(dialog: "Recording.")
    }
}

struct StopRecordingIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop Recording"
    static let description: IntentDescription? = "Stops the recording and saves it. Its notes are written after that."

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = PhoneModel.shared
        guard model.activeRecording != nil else { return .result(dialog: "Nothing is being recorded.") }
        await model.stopRecording()
        return .result(dialog: "The recording is saved.")
    }
}

struct RecordingShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartRecordingIntent(),
            phrases: [
                "Start recording with \(.applicationName)",
                "Record this meeting with \(.applicationName)",
            ],
            shortTitle: "Start Recording",
            systemImageName: "record.circle"
        )
        AppShortcut(
            intent: StopRecordingIntent(),
            phrases: [
                "Stop recording with \(.applicationName)",
                "Stop the recording in \(.applicationName)",
            ],
            shortTitle: "Stop Recording",
            systemImageName: "stop.circle"
        )
    }

    static let shortcutTileColor = ShortcutTileColor.red
}

extension RecordingProblem: CustomLocalizedStringResourceConvertible {
    var localizedStringResource: LocalizedStringResource { "\(errorDescription ?? title)" }
}
