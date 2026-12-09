import AppKit
import SwiftUI

struct MenuBarContent: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let status = model.processingStatus {
            Text("\(status.title): \(status.detail)")
        }
        if model.processingQueue.queuedCount > 0 {
            Text(model.processingQueue.queuedCount == 1
                ? "1 meeting waiting to transcribe"
                : "\(model.processingQueue.queuedCount) meetings waiting to transcribe")
        }
        if !model.processingQueue.failed.isEmpty {
            Button("\(model.processingQueue.failed.count) failed — open library", systemImage: "exclamationmark.triangle") {
                openWindow(id: "transcripts")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        if model.processingStatus != nil || !model.processingJobs.isEmpty {
            Divider()
        }

        if model.phase.isRecording {
            Button("Stop recording", systemImage: "stop.circle.fill", action: model.stopRecording)
        } else {
            Button("Start recording", systemImage: "record.circle", action: model.startManualRecording)
                .disabled(!model.canStartWork)
        }

        Button("Import meeting…", systemImage: "square.and.arrow.down", action: model.presentImportPanel)
            .disabled(!model.canStartWork)

        Divider()

        Button("Meeting library…", systemImage: "text.document") {
            openWindow(id: "transcripts")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Show transcript folder", systemImage: "folder", action: model.revealTranscripts)

        Divider()

        SettingsLink {
            Label("Settings…", systemImage: "gearshape")
        }
        Button("Help", systemImage: "questionmark.circle") {
            NSWorkspace.shared.open(AppLinks.help)
        }
        Button("About Meeting Recorder", systemImage: "info.circle") {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.orderFrontStandardAboutPanel(nil)
        }
        Button("Quit Meeting Recorder", systemImage: "power") {
            NSApp.terminate(nil)
        }
    }
}
