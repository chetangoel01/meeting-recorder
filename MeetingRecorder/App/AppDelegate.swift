import AppKit
import Combine
import WidgetKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var notchController: NotchPanelController?
    private var notifier: SystemNotifier?
    private var liveActivity: LiveActivityPresenter?
    private var cancellables = Set<AnyCancellable>()
    // Files the app was opened with, until the model has read its queue.
    private var pendingOpens: [URL] = []
    private var hasStarted = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if AppRelocator.offerMoveIfNeeded() { return }
        let model = AppModel.shared
        notchController = NotchPanelController(model: model)
        notchController?.show()
        notifier = SystemNotifier(model: model)
        notifier?.start()
        liveActivity = LiveActivityPresenter(model: model)
        liveActivity?.start()
        showInDockWhileAWindowIsOpen(model)
        showInControlCenter(model)
        model.start()
        hasStarted = true
        if !isLoginLaunch, !isDemo { model.openFirstWindow() }
        for url in pendingOpens { model.importMeeting(from: url) }
        pendingOpens = []
    }

    // Opened at login, the app is only its icon. Opened by hand, it shows its
    // window, as any app does.
    private var isLoginLaunch: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == kAEOpenApplication else {
            return false
        }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    // Started with a flag that says what to show or do.
    private var isDemo: Bool {
#if DEBUG
        ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("--") && $0 != "--store-root" }
#else
        false
#endif
    }

    // Finder "Open With", drag-to-Dock, and `open -a` all land here. Each
    // file becomes a job in the background queue, also while recording.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard hasStarted else {
            pendingOpens += urls
            return
        }
        for url in urls { AppModel.shared.importMeeting(from: url) }
    }

    // MARK: - Windows

    // Opening the app again, from Finder, Spotlight or the Dock, shows its
    // window. It's the way in when the menu bar icon is hidden or behind the
    // camera.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        AppModel.shared.openFirstWindow()
        return false
    }

    // With its library open the app is an app like any other: its menus are
    // in the menu bar and its icon is in the Dock. The same goes for the
    // welcome window, which would otherwise get lost behind System Settings.
    private func showInDockWhileAWindowIsOpen(_ model: AppModel) {
        model.$openWindows
            .map { !$0.isEmpty }
            .removeDuplicates()
            .dropFirst()
            // The library follows the welcome window. In between there is
            // none, and the Dock icon shouldn't blink.
            .map { isOpen in
                Just(isOpen).delay(for: .milliseconds(isOpen ? 0 : 300), scheduler: DispatchQueue.main)
            }
            .switchToLatest()
            .removeDuplicates()
            .sink { isOpen in
                NSApp.setActivationPolicy(isOpen ? .regular : .accessory)
                // The menu bar only takes over the app's menus once it is
                // activated under its new policy.
                if isOpen { NSApp.activate(ignoringOtherApps: true) }
            }
            .store(in: &cancellables)
    }

    // The control there is on while a meeting is recorded, however that began.
    private func showInControlCenter(_ model: AppModel) {
        model.$phase
            .map(\.isRecording)
            .removeDuplicates()
            .sink { isRecording in
                RecordingStatus.set(isRecording)
                if #available(macOS 26.0, *) {
                    ControlCenter.shared.reloadControls(ofKind: RecordingControl.kind)
                }
            }
            .store(in: &cancellables)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: - Quitting

    // Quitting in the middle of a meeting would leave its end unrecorded, so
    // it asks first and then saves what there is.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let model = AppModel.shared
        guard model.isCapturing else { return .terminateNow }
        if case let .recording(session) = model.phase, !isLoggingOut, !confirmsQuitting(session) {
            return .terminateCancel
        }
        Task {
            await model.finishBeforeQuitting()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func confirmsQuitting(_ session: RecordingSession) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Stop recording and quit?"
        alert.informativeText = """
            \(session.candidate.hasOwnName ? "“\(session.name)”" : "Your meeting") is still being recorded. \
            The recording so far is saved, and its notes are written the next time you open Meeting Recorder.
            """
        alert.addButton(withTitle: "Stop and Quit")
        alert.addButton(withTitle: "Keep Recording").keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    // Logging out, restarting and shutting down have already been confirmed,
    // and an alert would hold them up. The recording is saved without asking.
    private var isLoggingOut: Bool {
        NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
    }
}
