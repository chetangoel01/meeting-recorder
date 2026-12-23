import SwiftUI

@main
struct MeetingRecorderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared
    @StateObject private var library = LibraryState()

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent(model: model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.menu)

        Window("Meeting Library", id: "transcripts") {
            LibraryView(model: model, library: library)
        }
        .defaultSize(width: 1040, height: 640)
        // The app delegate decides when it opens. At login it doesn't, also
        // when it was still open at the last logout.
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commands {
            LibraryCommands(model: model, library: library)
        }

        Settings {
            SettingsView(model: model)
        }
    }
}
