import AppIntents
import Foundation
import notify

// The control in Control Center, as far as the app and its extension share
// it: the extension draws it, the app does the recording.
@MainActor
enum RecordingControl {
    static let kind = "RecordMeeting"
    // Installed by the app at launch. The extension never calls it.
    static var setRecording: ((Bool) async -> Void)?
}

// Starts and stops the recording. As a LiveActivityIntent it runs in the app,
// which macOS opens in the background if need be, and the recording can show
// as a Live Activity although another app is in front.
@available(macOS 27.3, *)
struct RecordMeetingIntent: SetValueIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Record Meeting"
    static let isDiscoverable = false

    @Parameter(title: "Recording")
    var value: Bool

    // macOS asks for the control's state as soon as this returns, so it waits
    // for the outcome.
    @MainActor
    func perform() async throws -> some IntentResult {
        await RecordingControl.setRecording?(value)
        return .result()
    }
}

// Whether a meeting is being recorded. The extension can't ask the app, so the
// app leaves the answer in the state of a Darwin notification: a number that
// other processes can read. macOS forgets it once the app is gone, so a crash
// doesn't leave the control switched on.
enum RecordingStatus {
    static func isRecording() -> Bool {
        var token: Int32 = 0
        var state: UInt64 = 0
        guard notify_register_check(name, &token) == NOTIFY_STATUS_OK else { return false }
        defer { notify_cancel(token) }
        notify_get_state(token, &state)
        return state != 0
    }

    // For the app, which holds on to the notification for as long as it runs.
    static func set(_ isRecording: Bool) {
        guard let token else { return }
        notify_set_state(token, isRecording ? 1 : 0)
    }

    private static let token: Int32? = {
        var token: Int32 = 0
        return notify_register_check(name, &token) == NOTIFY_STATUS_OK ? token : nil
    }()

    // One for each user of the Mac, and for each copy of the app that has an
    // identifier of its own. The extension's identifier extends the app's.
    private static let name: String = {
        let identifier = Bundle.main.bundleIdentifier ?? ""
        let suffix = ".LiveActivity"
        let app = identifier.hasSuffix(suffix) ? String(identifier.dropLast(suffix.count)) : identifier
        return "user.uid.\(getuid()).\(app).recording"
    }()
}
