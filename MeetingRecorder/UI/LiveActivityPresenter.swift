import AppKit
import Combine
import Foundation
#if canImport(ActivityKit)
@preconcurrency import ActivityKit
#endif

// On macOS 27.3 and later the live moments (the question, the recording and
// its controls, and what follows right after it) are a system Live Activity:
// the Dynamic Island draws it on MacBook Pros that have one, and the menu bar
// draws the same activity on every other Mac. The custom panel at the camera
// stays for earlier macOS, for users who turn the Live Activity off, and for
// any moment the system refuses to start one (the app must normally be in
// front to start one).
//
// One activity covers one episode: it starts with the first live moment,
// follows every one after that, and ends when there is none.
@MainActor
final class LiveActivityPresenter {
    private let model: AppModel
    private var cancellables: Set<AnyCancellable> = []
    private var lastContent: MeetingActivityContent?
    // What the activity last alerted about, so it does that only once.
    private var lastNotice: SystemNotice?
    // The user closed the activity from the system UI: don't put it back,
    // or the camera overlay in its place, until the phase is idle again.
    private var closedByUser = false {
        didSet {
            if model.liveActivityWasClosed != closedByUser { model.liveActivityWasClosed = closedByUser }
        }
    }
    private var driver: AnyObject?

    init(model: AppModel) {
        self.model = model
        MeetingActivityActionRouter.handler = { [weak self, weak model] action in
            model?.performLiveActivityAction(action)
            // Request the activity now, inside the intent's perform: macOS
            // lets work a LiveActivityIntent started begin an activity even
            // when the app isn't in front, but only while that work runs.
            self?.sync()
            // A switch flips as soon as it's pressed. The action ends when the
            // activity agrees with it.
            await self?.waitForActivity()
        }
#if canImport(ActivityKit)
        if #available(macOS 27.3, *) {
            driver = ActivityDriver(onDismissedByUser: { [weak self] in self?.userClosedActivity() })
        }
#endif
    }

    func start() {
        refreshAvailability()
        Publishers.CombineLatest(
            model.liveMoments,
            model.settings.$usesSystemLiveActivity.removeDuplicates()
        )
        // Published values change in willSet; read them after.
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.sync() }
        .store(in: &cancellables)

#if canImport(ActivityKit)
        if #available(macOS 27.3, *) {
            Task { [weak self] in
                for await _ in ActivityAuthorizationInfo().activityEnablementUpdates {
                    self?.refreshAvailability()
                    self?.sync()
                }
            }
        }
#endif
        sync()
    }

    private func refreshAvailability() {
        var available = false
#if canImport(ActivityKit)
        if #available(macOS 27.3, *) {
            available = model.settings.usesSystemLiveActivity
                && ActivityAuthorizationInfo().areActivitiesEnabled
        }
#endif
        if model.systemLiveActivityAvailable != available {
            model.systemLiveActivityAvailable = available
        }
    }

    private func sync() {
        refreshAvailability()
        let content = MeetingActivityContent(model.liveMoment)

        guard let content, model.systemLiveActivityAvailable else {
            // Idle, or switched off: end whatever is showing.
            if content == nil { closedByUser = false }
            lastContent = nil
            lastNotice = nil
            endActivity()
            setOwnsControls(false)
            return
        }
        guard !closedByUser else { return }
        guard content != lastContent else { return }

        // What needs an answer must not change quietly beside the camera. It's
        // the same that would come as a notification.
        let notice = SystemNotice.live(model.liveMoment)
        let isNews = notice != lastNotice && notice?.playsSound == true
        if showActivity(content, alert: isNews ? notice : nil) {
            lastContent = content
            lastNotice = notice
            setOwnsControls(true)
        } else {
            // The system said no (most often: the app was not in front when
            // the activity would have started). The camera overlay shows
            // this phase instead, and the next phase asks again.
            lastContent = nil
            lastNotice = nil
            setOwnsControls(false)
        }
    }

    private func userClosedActivity() {
        // The user closed it from the system UI. Respect that for the rest
        // of the episode, and don't put the camera overlay up in its place.
        guard !model.phase.isIdle else { return }
        closedByUser = true
        lastContent = nil
        setOwnsControls(true)
    }

    private func setOwnsControls(_ owns: Bool) {
        if model.liveActivityOwnsControls != owns {
            model.liveActivityOwnsControls = owns
        }
    }

    private func showActivity(_ content: MeetingActivityContent, alert: SystemNotice?) -> Bool {
#if canImport(ActivityKit)
        if #available(macOS 27.3, *), let driver = driver as? ActivityDriver {
            return driver.show(content, alert: alert)
        }
#endif
        return false
    }

    private func endActivity() {
#if canImport(ActivityKit)
        if #available(macOS 27.3, *), let driver = driver as? ActivityDriver {
            driver.end()
        }
#endif
    }

    private func waitForActivity() async {
#if canImport(ActivityKit)
        if #available(macOS 27.3, *), let driver = driver as? ActivityDriver {
            await driver.waitForDelivery()
        }
#endif
    }
}

#if canImport(ActivityKit)
@available(macOS 27.3, *)
@MainActor
private final class ActivityDriver {
    private var activity: Activity<MeetingActivityAttributes>?
    private var stateTask: Task<Void, Never>?
    // The latest change on its way to the activity. Each one waits for the
    // one before it: after two quick presses the first must not arrive last.
    private var delivery: Task<Void, Never>?
    private let onDismissedByUser: () -> Void

    init(onDismissedByUser: @escaping () -> Void) {
        self.onDismissedByUser = onDismissedByUser
        // A crash or a force quit can leave an activity from last time.
        for stale in Activity<MeetingActivityAttributes>.activities {
            Task { await stale.end(nil, dismissalPolicy: .immediate) }
        }
    }

    // With an alert, macOS opens the activity for a moment, so its buttons can
    // be seen, and plays a sound.
    func show(_ content: MeetingActivityContent, alert: SystemNotice?) -> Bool {
        let update = ActivityContent(state: content, staleDate: nil, relevanceScore: Self.relevance(content))
        let alert = alert.map { AlertConfiguration(title: "\($0.title)", body: "\($0.body)", sound: .default) }
        if let activity, activity.activityState != .ended, activity.activityState != .dismissed {
            deliver(update, alert: alert, to: activity)
            return true
        }
        do {
            let started = try Activity.request(
                attributes: MeetingActivityAttributes(),
                content: update,
                pushType: nil
            )
            activity = started
            watch(started)
            // Only an update can alert.
            if let alert { deliver(update, alert: alert, to: started) }
            return true
        } catch {
            NSLog("Meeting Recorder: Live Activity not started: \(error.localizedDescription)")
            return false
        }
    }

    func end() {
        guard let activity else { return }
        self.activity = nil
        stateTask?.cancel()
        stateTask = nil
        delivery = Task { [delivery] in
            await delivery?.value
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    func waitForDelivery() async {
        await delivery?.value
    }

    private func deliver(
        _ update: ActivityContent<MeetingActivityContent>,
        alert: AlertConfiguration?,
        to activity: Activity<MeetingActivityAttributes>
    ) {
        delivery = Task { [delivery] in
            await delivery?.value
            await activity.update(update, alertConfiguration: alert)
        }
    }

    private func watch(_ activity: Activity<MeetingActivityAttributes>) {
        stateTask?.cancel()
        stateTask = Task { [weak self] in
            for await state in activity.activityStateUpdates {
                guard !Task.isCancelled else { return }
                if state == .dismissed || state == .ended {
                    guard let self, self.activity?.id == activity.id else { return }
                    self.activity = nil
                    self.onDismissedByUser()
                    return
                }
            }
        }
    }

    // Asking the user something outranks a running recording, which
    // outranks what follows it.
    private static func relevance(_ content: MeetingActivityContent) -> Double {
        switch content.stage {
        case .question, .callEnded, .cannotRecord: 100
        case .starting, .recording: 80
        case .saving, .saved: 60
        }
    }
}
#endif
