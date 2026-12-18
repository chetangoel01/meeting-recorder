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
        .defaultSize(width: 1040, height: 640)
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

struct MenuBarIcon: View {
    @ObservedObject var model: AppModel
    let symbolName: String
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var handledSettingsRequest = 0

    @State private var handledLibraryRequest = 0
    @State private var now = Date.now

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
                            .setFrame(NSRect(x: 236, y: 160, width: 1040, height: 640), display: true)
                    }
                }
#endif
            }
    }

    // While recording, the item becomes a red dot and a running timer — the
    // ongoing state macOS apps keep in the menu bar. Everything else uses a
    // template symbol that follows the menu bar's appearance.
    //
    // A MenuBarExtra label only renders a single image or text reliably; an
    // HStack or an open-ended timer Text collapses the item to nothing. So
    // the dot and the time are drawn into one image, re-rendered each second.
    @ViewBuilder
    private var label: some View {
        if case .recording = model.phase, model.settings.showsNotchOverlay || model.liveActivityOwnsControls {
            // The overlay beside the camera, or the system Live Activity,
            // already shows the time; the menu bar keeps only the red dot,
            // so the time isn't shown twice.
            Image(nsImage: Self.recordingDotOnly)
                .accessibilityLabel("Meeting Recorder, recording")
        } else if case let .recording(session) = model.phase {
            Image(nsImage: Self.recordingImage(elapsed: now.timeIntervalSince(session.startedAt)))
                .accessibilityLabel("Meeting Recorder, recording")
                .task(id: session.startedAt) {
                    now = .now
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(1))
                        now = .now
                    }
                }
        } else {
            Label("Meeting Recorder", systemImage: symbolName)
        }
    }

    private static let recordingDotOnly: NSImage = {
        let dot: CGFloat = 8
        let image = NSImage(size: NSSize(width: dot, height: 16), flipped: false) { rect in
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: NSRect(x: 0, y: (rect.height - dot) / 2, width: dot, height: dot)).fill()
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "Recording"
        return image
    }()

    static func elapsedText(_ elapsed: TimeInterval) -> String {
        let total = max(0, Int(elapsed))
        let hours = total / 3600, minutes = (total % 3600) / 60, seconds = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }

    // The dot keeps its red; the digits are drawn at draw time in the label
    // colour, so they follow a light or dark menu bar.
    private static func recordingImage(elapsed: TimeInterval) -> NSImage {
        let text = elapsedText(elapsed) as NSString
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let textSize = text.size(withAttributes: [.font: font])
        let dot: CGFloat = 8, gap: CGFloat = 5
        let size = NSSize(width: ceil(dot + gap + textSize.width), height: max(16, ceil(textSize.height)))
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: NSRect(x: 0, y: (rect.height - dot) / 2, width: dot, height: dot)).fill()
            text.draw(
                at: NSPoint(x: dot + gap, y: (rect.height - textSize.height) / 2),
                withAttributes: [.font: font, .foregroundColor: NSColor.labelColor]
            )
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "Recording, \(elapsedText(elapsed))"
        return image
    }
}
