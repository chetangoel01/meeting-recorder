import AppKit
import Combine
import UserNotifications

// Speaks for the app through macOS itself. Every finished or failed meeting
// gets a notification of its own. A live moment (the question, a call that
// ended, a missing microphone) only gets one when neither the overlay nor the
// Live Activity shows it where the user is looking.
@MainActor
final class SystemNotifier: NSObject, UNUserNotificationCenterDelegate {
    private nonisolated static let targetKey = "target"

    private let model: AppModel
    private let center = UNUserNotificationCenter.current()
    private var cancellables = Set<AnyCancellable>()
    // The live moment that is out as a notification, if there is one.
    private var liveNotice: SystemNotice?

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    func start() {
        center.delegate = self
        center.setNotificationCategories(Self.categories)

        // The overlay and the Live Activity hear about a change at the same
        // time. A moment later it's clear whether one of them shows it.
        Publishers.CombineLatest3(
            model.liveMoments,
            model.$liveActivityOwnsControls.removeDuplicates(),
            model.settings.$showsNotchOverlay.removeDuplicates()
        )
        .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
        .sink { [weak self] _ in self?.updateLiveNotice() }
        .store(in: &cancellables)

        model.notices
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notice in self?.post(notice) }
            .store(in: &cancellables)

        model.settledNotices
            .receive(on: DispatchQueue.main)
            .sink { [weak self] topic in self?.withdraw(topic.identifier) }
            .store(in: &cancellables)
    }

    // MARK: - Posting

    // An answered question, or one whose call ended, must not linger.
    private func updateLiveNotice() {
        let notice = model.showsLiveMomentInSight ? nil : SystemNotice.live(model.liveMoment)
        guard notice != liveNotice else { return }
        if let liveNotice, liveNotice.identifier != notice?.identifier {
            withdraw(liveNotice.identifier)
        }
        liveNotice = notice
        if let notice { post(notice) }
    }

    private func post(_ notice: SystemNotice) {
        Task {
            // Asked for in the welcome window. Someone who skipped it there
            // is asked once more here, when there is something to say.
            if model.notificationAccess == .notAsked {
                await model.requestNotificationAccess()
                // The question may be answered by the time macOS has its own.
                if notice.isLiveMoment, notice != liveNotice { return }
            }
            let content = UNMutableNotificationContent()
            content.title = notice.title
            content.body = notice.body
            content.categoryIdentifier = notice.category
            content.threadIdentifier = notice.threadIdentifier
            content.sound = notice.playsSound ? .default : nil
            if let target = notice.target { content.userInfo = [Self.targetKey: target.text] }
            try? await center.add(UNNotificationRequest(identifier: notice.identifier, content: content, trigger: nil))
        }
    }

    private func withdraw(_ identifier: String) {
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    private static var categories: Set<UNNotificationCategory> {
        Set(SystemNotice.actionSets.map { actions in
            UNNotificationCategory(
                identifier: SystemNotice.category(for: actions),
                actions: actions.map { action in
                    UNNotificationAction(
                        identifier: action.identifier,
                        title: action.title,
                        options: action.opensSomething ? [.foreground] : [],
                        icon: action.symbol.map(UNNotificationActionIcon.init(systemImageName:))
                    )
                },
                intentIdentifiers: [],
                // Closing the question answers it.
                options: actions.contains(.dontRecord) ? [.customDismissAction] : []
            )
        })
    }

    // MARK: - Answers

    // A menu bar app counts as frontmost more often than others, and its
    // banners still have to show.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let content = response.notification.request.content
        let isQuestion = response.notification.request.identifier == SystemNotice.Topic.question.identifier
        let target = (content.userInfo[Self.targetKey] as? String).flatMap(SystemNotice.Target.init(text:))
        let answer = response.actionIdentifier
        await MainActor.run {
            switch answer {
            case UNNotificationDefaultActionIdentifier:
                // A click on a live moment leaves it open in the menu rather
                // than recording or stopping by accident.
                if let target { model.open(target) }
            case UNNotificationDismissActionIdentifier:
                if isQuestion { model.dismissPrompt() }
            default:
                guard let action = SystemNotice.Action.all.first(where: { $0.identifier == answer }) else { return }
                model.perform(action, on: target)
            }
        }
    }
}

extension AppModel {
    // The overlay or the Live Activity shows the live moment where the user
    // is looking. The overlay sits beside the camera, which nobody looks at
    // while they work on another display.
    var showsLiveMomentInSight: Bool {
        if liveActivityOwnsControls { return !liveActivityWasClosed }
        guard settings.showsNotchOverlay, let active = NSScreen.main else { return false }
        return active == NotchPanelController.preferredScreen
    }
}

private extension SystemNotice.Action {
    var symbol: String? {
        switch self {
        case .record: "record.circle"
        case .stop: "stop.circle"
        case .copyNotes, .copyTranscript: "doc.on.doc"
        case .tryAgain: "arrow.clockwise"
        case .dontRecord, .keepRecording, .transcribeAnyway, .fix: nil
        }
    }
}
