import SwiftUI

@main
struct MeetingRecorderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent(model: model)
        } label: {
            MenuBarIcon(model: model, symbolName: menuBarSymbol)
        }
        .menuBarExtraStyle(.menu)

        Window("Meeting Library", id: "transcripts") {
            TranscriptHistoryView(model: model)
        }
        .defaultSize(width: 900, height: 560)
        .commands {
            LibraryCommands(model: model)
        }

        Settings {
            SettingsView(model: model)
        }
    }

    private static let promptSymbol = ["record.circle.badge.questionmark", "smallcircle.filled.circle"]
        .first { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil } ?? "record.circle"

    private var menuBarSymbol: String {
        if case .prompt = model.phase {
            // A meeting is waiting for an answer; the badge persists after
            // the notification banner has gone.
            Self.promptSymbol
        } else if model.phase.isRecording {
            "record.circle.fill"
        } else if model.processingStatus != nil {
            "waveform.circle"
        } else {
            "record.circle"
        }
    }
}

private struct LibraryCommands: Commands {
    @ObservedObject var model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Import Meeting…", action: model.presentImportPanel)
                .keyboardShortcut("o")
                .disabled(!model.canStartWork)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Find", action: model.requestSearchFocus)
                .keyboardShortcut("f")
        }
        CommandGroup(before: .toolbar) {
            Button("Show Notes") { model.noteTab = .notes }
                .keyboardShortcut("1")
            Button("Show Transcript") { model.noteTab = .transcript }
                .keyboardShortcut("2")
            Divider()
        }
        CommandGroup(replacing: .help) {
            Button("Meeting Recorder Help") {
                NSWorkspace.shared.open(AppLinks.help)
            }
            Button("Report an Issue…") {
                NSWorkspace.shared.open(AppLinks.issues)
            }
        }
    }
}

private struct MenuBarIcon: View {
    @ObservedObject var model: AppModel
    let symbolName: String
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var handledSettingsRequest = 0

    @State private var handledLibraryRequest = 0

    var body: some View {
        label
            // The label lives for the whole session, so it is the one view
            // that can always reach openSettings — including at launch, when
            // AppModel asks for Settings before any window exists.
            .task(id: model.settingsOpenRequest) {
                guard model.settingsOpenRequest > handledSettingsRequest else { return }
                handledSettingsRequest = model.settingsOpenRequest
                try? await Task.sleep(for: .milliseconds(400))
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            }
            .task(id: model.libraryOpenRequest) {
                guard model.libraryOpenRequest > handledLibraryRequest else { return }
                handledLibraryRequest = model.libraryOpenRequest
                openWindow(id: "transcripts")
                NSApp.activate(ignoringOtherApps: true)
            }
            .task {
#if DEBUG
                let arguments = ProcessInfo.processInfo.arguments
                if let flagIndex = arguments.firstIndex(of: "--import"),
                   arguments.indices.contains(flagIndex + 1) {
                    AppModel.shared.importMeeting(from: URL(filePath: arguments[flagIndex + 1]))
                }
                if ProcessInfo.processInfo.arguments.contains("--demo-library") {
                    openWindow(id: "transcripts")
                    NSApp.activate(ignoringOtherApps: true)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        NSApp.windows
                            .first { $0.title == "Meeting Library" }?
                            .setFrame(NSRect(x: 306, y: 200, width: 900, height: 560), display: true)
                    }
                }
#endif
            }
    }

    // While recording, the item becomes a red dot and a running timer — the
    // ongoing state macOS apps keep in the menu bar. Everything else uses a
    // template symbol that follows the menu bar's appearance.
    @ViewBuilder
    private var label: some View {
        if case let .recording(session) = model.phase {
            HStack(spacing: 4) {
                Image(nsImage: Self.recordingDot)
                Text(timerInterval: session.startedAt...Date.distantFuture, countsDown: false)
                    .monospacedDigit()
            }
            .accessibilityLabel("Meeting Recorder, recording")
        } else {
            Label("Meeting Recorder", systemImage: symbolName)
        }
    }

    // Menu bar extras render as templates; the recording dot is the one
    // place colour carries meaning, so it is drawn as a non-template image.
    private static let recordingDot: NSImage = {
        let configuration = NSImage.SymbolConfiguration(pointSize: 10, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.systemRed]))
        let image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: "Recording")?
            .withSymbolConfiguration(configuration) ?? NSImage()
        image.isTemplate = false
        return image
    }()
}
