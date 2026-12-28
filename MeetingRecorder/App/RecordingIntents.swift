import AppIntents

// Start Recording and Stop Recording for Spotlight, Shortcuts and Siri. They
// run in the app, which macOS opens in the background if need be.
struct StartRecordingIntent: AudioRecordingIntent {
    static let title: LocalizedStringResource = "Start Recording"
    static let description: IntentDescription? = "Records the call you’re in, and your microphone."
    // Not for someone who walks past a locked Mac.
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let answer = try await AppModel.shared.startRecordingAndWait()
        return .result(dialog: "\(answer.text)")
    }
}

// The recording can then show as a Live Activity although another app is in
// front.
@available(macOS 27.3, *)
extension StartRecordingIntent: LiveActivityIntent {}

struct StopRecordingIntent: AudioRecordingIntent {
    static let title: LocalizedStringResource = "Stop Recording"
    static let description: IntentDescription? = "Stops the recording and saves it. Its notes are written after that."
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let answer = try await AppModel.shared.stopRecordingAndWait()
        return .result(dialog: "\(answer.text)")
    }
}

// Makes both available without setting anything up first.
struct RecordingShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartRecordingIntent(),
            phrases: [
                "Start recording with \(.applicationName)",
                "Record this call with \(.applicationName)",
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

extension CaptureProblem: Error, CustomLocalizedStringResourceConvertible {
    var localizedStringResource: LocalizedStringResource { "\(explanation)" }
}
