import SwiftUI

@main
struct MeetingRecorderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared
    @StateObject private var library = LibraryState()

    init() {
        // The control may be what opens the app, so it has to work before
        // anything else does.
        RecordingControl.setRecording = { await AppModel.shared.setRecording($0) }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent(model: model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.menu)

        Window("Meeting Library", id: AppWindow.library.rawValue) {
            LibraryView(model: model, library: library)
        }
        // Wide enough for the list, the notes and the transcript of a meeting.
        .defaultSize(width: 1240, height: 760)
        // The app delegate decides when it opens. At login it doesn't, also
        // when it was still open at the last logout.
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commands {
            LibraryCommands(model: model, library: library)
        }

        Window("Welcome to Meeting Recorder", id: AppWindow.welcome.rawValue) {
            WelcomeView(model: model)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        // It has no place in the Window menu once it's done.
        .commandsRemoved()

        Settings {
            SettingsView(model: model)
        }
    }
}
