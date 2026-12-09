import AppKit
import Combine
import UserNotifications

// What one system notification says. Kept free of UserNotifications types so
// the wording and routing can be tested without a notification center.
struct SystemNotice: Equatable {
    enum Kind: String {
        case prompt = "meeting-prompt"
        case saved = "meeting-saved"
        case failed = "meeting-failed"
        case failedRetryable = "meeting-failed-retryable"
        case warning = "recording-warning"
    }

    let kind: Kind
    let title: String
    let body: String
    let recordID: UUID?
    let playsSound: Bool

    // One slot per kind of message: a new prompt replaces the old one, a new
    // result replaces the last result, so Notification Center never piles up
    // stale questions.
    var identifier: String {
        switch kind {
        case .prompt: "prompt"
        case .saved, .failed, .failedRetryable: "status"
        case .warning: "warning"
        }
    }

    // The notice for a phase, or nil when the phase is something the menu bar
    // item already shows (capture, transcription) or nothing at all.
    static func forPhase(_ phase: RecorderPhase) -> SystemNotice? {
        switch phase {
        case let .prompt(candidate):
            let body = candidate.trigger == .calendar
                ? "\(candidate.appName) is starting."
                : "\(candidate.appName) call detected."
            return SystemNotice(kind: .prompt, title: "Record this meeting?", body: body, recordID: nil, playsSound: true)
        case let .completed(record):
            return SystemNotice(kind: .saved, title: "Notes saved", body: record.title, recordID: record.id, playsSound: false)
        case let .failed(message, audioURL):
            return SystemNotice(
                kind: audioURL == nil ? .failed : .failedRetryable,
                title: "Meeting notes couldn't be finished",
                body: message,
                recordID: nil,
                playsSound: true
            )
        case .idle, .preparing, .recording, .saving, .transcribing, .analyzing:
            return nil
        }
    }

    // With the overlay on, live moments (the prompt, a recording warning)
    // show there, next to the camera, and a notification would only repeat
    // them. Results are always posted so they stay in Notification Center
    // with their actions, but with the overlay on they arrive quietly (see
    // bannerShown), because the overlay has already announced them.
    func isPosted(withOverlay overlay: Bool) -> Bool {
        switch kind {
        case .prompt, .warning: !overlay
        case .saved, .failed, .failedRetryable: true
        }
    }

    func bannerShown(withOverlay overlay: Bool) -> Bool {
        !overlay
    }

    static func forRecordingWarning(_ warning: String) -> SystemNotice {
        SystemNotice(kind: .warning, title: "Recording needs attention", body: warning, recordID: nil, playsSound: true)
    }
}

// Speaks for the app through macOS itself: one-off events (a meeting to
// record, notes saved, a failure) arrive as standard notifications with
// action buttons, while ongoing state lives in the menu bar item. This is the
// complement to the camera overlay: where the overlay is on, it takes the live
// moments and this posts only results.
@MainActor
final class SystemNotifier: NSObject, UNUserNotificationCenterDelegate {
    private enum Action {
        static let record = "record"
        static let notNow = "not-now"
        static let open = "open"
        static let retry = "retry"
    }

    private let model: AppModel
    private let center = UNUserNotificationCenter.current()
    private var cancellables = Set<AnyCancellable>()

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    func start() {
        center.delegate = self
        center.setNotificationCategories(Self.categories)
        Task { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }

        model.$phase
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] phase in self?.phaseDidChange(to: phase) }
            .store(in: &cancellables)

        model.$recordingWarning
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] warning in self?.recordingWarningDidChange(to: warning) }
            .store(in: &cancellables)
    }

    private static var categories: Set<UNNotificationCategory> {
        let record = UNNotificationAction(
            identifier: Action.record,
            title: "Record",
            options: [],
            icon: UNNotificationActionIcon(systemImageName: "record.circle")
        )
        let notNow = UNNotificationAction(identifier: Action.notNow, title: "Not Now", options: [])
        let open = UNNotificationAction(
            identifier: Action.open,
            title: "Open",
            options: [.foreground],
            icon: UNNotificationActionIcon(systemImageName: "text.document")
        )
        let retry = UNNotificationAction(
            identifier: Action.retry,
            title: "Try Again",
            options: [],
            icon: UNNotificationActionIcon(systemImageName: "arrow.clockwise")
        )
        return [
            UNNotificationCategory(
                identifier: SystemNotice.Kind.prompt.rawValue,
                actions: [record, notNow],
                intentIdentifiers: [],
                options: [.customDismissAction]
            ),
            UNNotificationCategory(identifier: SystemNotice.Kind.saved.rawValue, actions: [open], intentIdentifiers: []),
            UNNotificationCategory(identifier: SystemNotice.Kind.failed.rawValue, actions: [open], intentIdentifiers: []),
            UNNotificationCategory(identifier: SystemNotice.Kind.failedRetryable.rawValue, actions: [retry, open], intentIdentifiers: []),
            UNNotificationCategory(identifier: SystemNotice.Kind.warning.rawValue, actions: [], intentIdentifiers: []),
        ]
    }

    private func phaseDidChange(to phase: RecorderPhase) {
        // A question that has been answered, or whose call ended, must not
        // linger in Notification Center.
        if case .prompt = phase {} else {
            withdraw("prompt")
        }
        let overlay = model.settings.showsNotchOverlay
        guard let notice = SystemNotice.forPhase(phase), notice.isPosted(withOverlay: overlay) else { return }
        post(notice, quietly: !notice.bannerShown(withOverlay: overlay))
    }

    private func recordingWarningDidChange(to warning: String?) {
        guard let warning, SystemNotice.forRecordingWarning(warning).isPosted(withOverlay: model.settings.showsNotchOverlay) else {
            withdraw("warning")
            return
        }
        post(.forRecordingWarning(warning))
    }

    private func post(_ notice: SystemNotice, quietly: Bool = false) {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.categoryIdentifier = notice.kind.rawValue
        content.threadIdentifier = notice.identifier
        var userInfo: [String: Any] = [:]
        if quietly {
            // Straight to Notification Center: no banner, no sound.
            content.interruptionLevel = .passive
            userInfo["quiet"] = true
        } else if notice.playsSound {
            content.sound = .default
        }
        if let recordID = notice.recordID {
            userInfo["recordID"] = recordID.uuidString
        }
        content.userInfo = userInfo
        let request = UNNotificationRequest(identifier: notice.identifier, content: content, trigger: nil)
        center.add(request)
    }

    private func withdraw(_ identifier: String) {
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    // The app is a menu bar accessory, so it counts as frontmost more often
    // than a normal app; banners still have to show.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let quiet = notification.request.content.userInfo["quiet"] as? Bool ?? false
        return quiet ? [.list] : [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let action = response.actionIdentifier
        let category = response.notification.request.content.categoryIdentifier
        let recordID = (response.notification.request.content.userInfo["recordID"] as? String).flatMap(UUID.init)
        await MainActor.run {
            self.handle(action: action, category: category, recordID: recordID)
        }
    }

    private func handle(action: String, category: String, recordID: UUID?) {
        switch (SystemNotice.Kind(rawValue: category), action) {
        case (.prompt, Action.record):
            model.recordPromptedMeeting()
        case (.prompt, Action.notNow), (.prompt, UNNotificationDismissActionIdentifier):
            model.dismissPrompt()
        case (.failedRetryable, Action.retry):
            model.retryTranscription()
        case (.saved, Action.open), (.saved, UNNotificationDefaultActionIdentifier):
            model.openLibrary(selecting: recordID)
        case (.failed, _), (.failedRetryable, _):
            if action != UNNotificationDismissActionIdentifier {
                model.openLibrary(selecting: nil)
            }
        default:
            // Clicking the prompt itself leaves the question open in the
            // menu bar item rather than starting a recording by accident.
            break
        }
    }
}
