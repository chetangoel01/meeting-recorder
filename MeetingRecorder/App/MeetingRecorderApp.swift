import SwiftUI

@main
struct MeetingRecorderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent(model: model)
        } label: {
            MenuBarLabel(model: model)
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
}

private struct LibraryCommands: Commands {
    @ObservedObject var model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Import Meeting…", action: model.presentImportPanel)
                .keyboardShortcut("o")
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
