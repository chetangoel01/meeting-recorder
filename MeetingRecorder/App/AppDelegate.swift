import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var notchController: NotchPanelController?
    private var notifier: SystemNotifier?
    private var liveActivity: LiveActivityPresenter?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if AppRelocator.offerMoveIfNeeded() { return }
        notchController = NotchPanelController(model: .shared)
        notchController?.show()
        notifier = SystemNotifier(model: .shared)
        notifier?.start()
        liveActivity = LiveActivityPresenter(model: .shared)
        liveActivity?.start()
        AppModel.shared.start()
    }

    // Finder "Open With", drag-to-Dock, and `open -a` all land here. Each
    // file becomes a job in the background queue; files that arrive while a
    // recording is being captured or saved wait until it is done.
    @MainActor
    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        pendingOpens.append(contentsOf: urls)
        drainPendingOpens()
    }

    private var pendingOpens: [URL] = []

    @MainActor
    private func drainPendingOpens() {
        guard !pendingOpens.isEmpty else { return }
        guard AppModel.shared.canStartWork else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.drainPendingOpens() }
            return
        }
        let urls = pendingOpens
        pendingOpens.removeAll()
        for url in urls {
            AppModel.shared.importMeeting(from: url)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
