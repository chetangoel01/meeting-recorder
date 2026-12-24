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
    // The live moments, the same ones the camera overlay shows.
    enum Stage: String, Codable, Hashable, Sendable {
        case question
        case starting
        case recording
        case callEnded
        case saving
        case saved
        case cannotRecord
    }

    enum Microphone: String, Codable, Hashable, Sendable {
        case on
        case off
        // It should be recording and isn't.
        case problem
    }

    var stage: Stage
    // A few words: the meeting's name, "Call ended", "Saved".
    var title: String
    // One short line under the title, or empty.
    var detail = ""
    // Set while recording, so the extension can run the timer itself
    // instead of the app pushing an update every second.
    var startedAt: Date? = nil
    var microphone = Microphone.on
    // The other side of the call is part of the recording.
    var callAudio = true
    // The meeting came from a browser rather than a native call app.
    var fromBrowser = false
    // Allowing system audio puts right what stands in the way.
    var offersSystemAudio = false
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
    case dontRecord
    case start
    case stop
    case keepRecording
    case toggleMicrophone
    case toggleCallAudio
    case allowSystemAudio
    case dismiss

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Meeting Recorder Action"
    static let caseDisplayRepresentations: [MeetingActivityAction: DisplayRepresentation] = [
        .record: "Record",
        .dontRecord: "Don’t Record",
        .start: "Start Recording",
        .stop: "Stop Recording",
        .keepRecording: "Keep Recording",
        .toggleMicrophone: "Microphone",
        .toggleCallAudio: "Call Audio",
        .allowSystemAudio: "Allow System Audio",
        .dismiss: "Dismiss",
    ]
}

// A button that, on macOS 27.3, runs its action through the intent. macOS
// starts a Live Activity only for the app in front, or for work a
// LiveActivityIntent started, so a recording begun this way can show in the
// Dynamic Island even though the app is in the background.
struct MeetingActivityButton: View {
    let title: String
    var systemImage: String? = nil
    let action: MeetingActivityAction
    let fallback: () -> Void

    var body: some View {
        if #available(macOS 27.3, *) {
            Button(intent: MeetingActivityActionIntent(action)) { label }
        } else {
            Button(action: fallback) { label }
        }
    }

    @ViewBuilder
    private var label: some View {
        if let systemImage {
            Label(title, systemImage: systemImage)
        } else {
            Text(title)
        }
    }
}

@MainActor
enum MeetingActivityActionRouter {
    // Installed by the app at launch. Returns once the activity shows what the
    // action has changed.
    static var handler: (@MainActor (MeetingActivityAction) async -> Void)?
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
        await MeetingActivityActionRouter.handler?(action)
        return .result()
    }
}
