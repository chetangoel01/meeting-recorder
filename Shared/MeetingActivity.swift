import Foundation
#if canImport(ActivityKit)
import ActivityKit
#endif
import AppIntents
import SwiftUI

// What the system Live Activity shows. Compiled into both the app, which
// starts and updates the activity, and the widget extension, which draws it.
// The state is a plain value so the app can build and test it on any macOS;
// only the ActivityKit conformance below needs macOS 27.3.
struct MeetingActivityContent: Codable, Hashable, Sendable {
    enum Stage: String, Codable, Hashable, Sendable {
        case prompt
        case preparing
        case recording
        case saving
        case transcribing
        case analyzing
        case completed
        case failed
    }

    var stage: Stage
    // A few words: "Zoom", "Transcribing", "Notes saved".
    var title: String
    // One short line under the title, or empty.
    var detail: String
    // Set while recording, so the extension can run the timer itself
    // instead of the app pushing an update every second.
    var startedAt: Date?
    // 0–1 while transcribing; whole percents only, so updates stay rare.
    var progress: Double?
    var microphoneOn: Bool
    var hasWarning: Bool
    // Which actions the failure offers.
    var canRetry: Bool
    var needsSettings: Bool
    // The meeting came from a browser rather than a native call app.
    var fromBrowser: Bool

    init(
        stage: Stage,
        title: String,
        detail: String = "",
        startedAt: Date? = nil,
        progress: Double? = nil,
        microphoneOn: Bool = true,
        hasWarning: Bool = false,
        canRetry: Bool = false,
        needsSettings: Bool = false,
        fromBrowser: Bool = false
    ) {
        self.stage = stage
        self.title = title
        self.detail = detail
        self.startedAt = startedAt
        self.progress = progress
        self.microphoneOn = microphoneOn
        self.hasWarning = hasWarning
        self.canRetry = canRetry
        self.needsSettings = needsSettings
        self.fromBrowser = fromBrowser
    }

    // The finished states wait for the user; the rest are ongoing.
    var isResult: Bool { stage == .completed || stage == .failed }
}

#if canImport(ActivityKit)
@available(macOS 27.3, *)
struct MeetingActivityAttributes: ActivityAttributes {
    typealias ContentState = MeetingActivityContent
}
#endif

// The buttons on the Live Activity. Each one is a LiveActivityIntent, so the
// system runs it in the app's process, where the router below reaches the
// model. In the widget extension the router has no handler and does nothing.
enum MeetingActivityAction: String, AppEnum, Sendable {
    case record
    case recordManually
    case notAMeeting
    case stop
    case toggleMicrophone
    case copyTranscript
    case retry
    case revealAudio
    case openSettings
    case dismiss

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Meeting Recorder Action"
    static let caseDisplayRepresentations: [MeetingActivityAction: DisplayRepresentation] = [
        .record: "Record",
        .recordManually: "Start Recording",
        .notAMeeting: "Not a Meeting",
        .stop: "Stop Recording",
        .toggleMicrophone: "Microphone",
        .copyTranscript: "Copy Transcript",
        .retry: "Retry",
        .revealAudio: "Show Audio",
        .openSettings: "Settings",
        .dismiss: "Dismiss",
    ]
}

// A button that, on macOS 27.3, runs its action through the intent. macOS
// starts a Live Activity only for the app in front, or for work a
// LiveActivityIntent started, so a recording begun this way can show in the
// Dynamic Island even though the app is in the background.
struct MeetingActivityButton: View {
    let title: String
    let systemImage: String
    let action: MeetingActivityAction
    let fallback: () -> Void

    var body: some View {
        if #available(macOS 27.3, *) {
            Button(title, systemImage: systemImage, intent: MeetingActivityActionIntent(action))
        } else {
            Button(title, systemImage: systemImage, action: fallback)
        }
    }
}

@MainActor
enum MeetingActivityActionRouter {
    // Installed by the app at launch.
    static var handler: ((MeetingActivityAction) -> Void)?
}

@available(macOS 27.3, *)
struct MeetingActivityActionIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Meeting Recorder Action"
    static let isDiscoverable = false

    @Parameter(title: "Action")
    var action: MeetingActivityAction

    init() {}

    init(_ action: MeetingActivityAction) {
        self.action = action
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        MeetingActivityActionRouter.handler?(action)
        return .result()
    }
}
