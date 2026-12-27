import SwiftUI

@main
struct MeetingRecorderPhoneApp: App {
    @UIApplicationDelegateAdaptor private var delegate: PhoneAppDelegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            MeetingsView(model: .shared)
                .onOpenURL { PhoneModel.shared.importMeeting(from: $0) }
        }
        .onChange(of: scenePhase, initial: true) {
            if scenePhase == .active { PhoneModel.shared.becameActive() }
        }
    }
}

final class PhoneAppDelegate: NSObject, UIApplicationDelegate {
    // Also runs when iOS opens the app in the background, for the control or
    // for a background task.
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        PhoneModel.shared.start()
        return true
    }
}
