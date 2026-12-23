import AppKit
import SwiftUI

struct MenuBarContent: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // A re-signed or new install loses its grants; say so here rather
        // than when a recording fails.
        if model.needsRecordingAccess {
            Button("Recording Access Needed…", systemImage: "exclamationmark.triangle", action: model.openSettings)
            Divider()
        }

        // A meeting waiting for an answer comes first, so the question is
        // still here after its notification banner has gone.
        if case let .prompt(candidate) = model.phase {
            Section(candidate.trigger == .calendar ? "\(candidate.appName) is starting" : "\(candidate.appName) call detected") {
                MeetingActivityButton(
                    title: "Record This Meeting",
                    systemImage: "record.circle",
                    action: .record,
                    fallback: model.recordPromptedMeeting
                )
                Button("Not Now", systemImage: "xmark", action: model.dismissPrompt)
            }
            Divider()
        }

        if case let .recording(session) = model.phase {
            Section("Recording \(session.candidate.appName)") {
                if let warning = model.recordingWarning {
                    Label(warning, systemImage: "exclamationmark.triangle")
                }
                Toggle("Microphone", isOn: Binding(
                    get: { model.microphoneIncluded },
                    set: { _ in model.toggleMicrophoneIncluded() }
                ))
                Toggle("System Audio", isOn: Binding(
                    get: { model.systemAudioIncluded },
                    set: { _ in model.toggleSystemAudioIncluded() }
                ))
            }
            Divider()
        }

        if let status = model.processingStatus {
            Text("\(status.title): \(status.detail)")
        }
        if model.processingQueue.queuedCount > 0 {
            Text(model.processingQueue.queuedCount == 1
                ? "1 meeting waiting to transcribe"
                : "\(model.processingQueue.queuedCount) meetings waiting to transcribe")
        }
        if !model.processingQueue.failed.isEmpty {
            Button("\(model.processingQueue.failed.count) Failed — Open Library", systemImage: "exclamationmark.triangle") {
                openWindow(id: "transcripts")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        if model.processingStatus != nil || !model.processingJobs.isEmpty {
            Divider()
        }

        if model.phase.isRecording {
            Button("Stop Recording", systemImage: "stop.circle.fill", action: model.stopRecording)
        } else {
            MeetingActivityButton(
                title: "Start Recording",
                systemImage: "record.circle",
                action: .recordManually,
                fallback: model.startManualRecording
            )
                .disabled(!model.canStartWork)
        }

        Button("Import Meeting…", systemImage: "square.and.arrow.down", action: model.presentImportPanel)
            .disabled(!model.canStartWork)

        Divider()

        Button("Meeting Library…", systemImage: "text.document") {
            openWindow(id: "transcripts")
            NSApp.activate(ignoringOtherApps: true)
        }

        Divider()

        // Opened from a menu bar app, Settings has to bring the app forward
        // or it lands behind the frontmost window.
        Button("Settings…", action: model.openSettings)
            .keyboardShortcut(",")
        Button("Help", systemImage: "questionmark.circle") {
            NSWorkspace.shared.open(AppLinks.help)
        }
        Button("About Meeting Recorder", systemImage: "info.circle") {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "Meeting Recorder"])
        }
        Button("Quit Meeting Recorder") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}
