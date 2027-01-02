import BackgroundTasks
import UIKit

// Time to transcribe and write notes after the user has left the app. iOS
// gives half a minute to any app, longer to work that was started by hand in
// the app, and a turn later on when the iPhone isn't busy.
@MainActor
final class BackgroundTime {
    private static let prefix = Bundle.main.bundleIdentifier ?? ""
    private static let nowID = prefix + ".transcribe"
    private static let laterID = prefix + ".finish"

    // It's another chance to work through the queue.
    var began: () -> Void = {}
    // Time is up, and the work has to stop.
    var expired: () -> Void = {}

    private var assertion = UIBackgroundTaskIdentifier.invalid
    private var continued: BGContinuedProcessingTask?
    private var later: BGProcessingTask?

    // iOS wants to know before the app has finished launching.
    func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.nowID, using: .main) { task in
            nonisolated(unsafe) let task = task
            MainActor.assumeIsolated { self.start(task) }
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.laterID, using: .main) { task in
            nonisolated(unsafe) let task = task
            MainActor.assumeIsolated { self.start(task) }
        }
    }

    // The queue has something to do.
    func begin(_ title: String) {
        if assertion == .invalid {
            assertion = UIApplication.shared.beginBackgroundTask(withName: "Transcribe") { [weak self] in
                self?.assertionExpired()
            }
        }
        // Only taken from an app that is in front.
        guard continued == nil, UIApplication.shared.applicationState == .active else { return }
        // It waits for the system, and a panel or a row is usually moving.
        Task.detached { [id = Self.nowID] in
            let request = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: "Transcribing")
            try? BGTaskScheduler.shared.submit(request)
        }
    }

    // iOS ends work first that doesn't seem to get anywhere.
    func report(_ progress: Double, _ title: String, _ subtitle: String) {
        guard let continued else { return }
        continued.progress.totalUnitCount = 1000
        continued.progress.completedUnitCount = max(continued.progress.completedUnitCount, Int64(progress * 1000))
        if continued.title != title || continued.subtitle != subtitle {
            continued.updateTitle(title, subtitle: subtitle)
        }
    }

    // Nothing is left to do, or no time to do it in.
    func end(isDone: Bool) {
        if !isDone {
            let request = BGProcessingTaskRequest(identifier: Self.laterID)
            request.requiresNetworkConnectivity = true
            try? BGTaskScheduler.shared.submit(request)
        }
        continued?.setTaskCompleted(success: isDone)
        continued = nil
        later?.setTaskCompleted(success: isDone)
        later = nil
        endAssertion()
    }

    private func start(_ task: BGTask) {
        task.expirationHandler = { [weak self] in
            Task { @MainActor in self?.expired() }
        }
        if let task = task as? BGContinuedProcessingTask { continued = task }
        if let task = task as? BGProcessingTask { later = task }
        began()
    }

    private func assertionExpired() {
        if continued == nil, later == nil {
            expired()
        }
        endAssertion()
    }

    private func endAssertion() {
        guard assertion != .invalid else { return }
        UIApplication.shared.endBackgroundTask(assertion)
        assertion = .invalid
    }
}
