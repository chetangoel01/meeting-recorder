import AppKit
import Combine
import Foundation
#if canImport(ActivityKit)
@preconcurrency import ActivityKit
#endif

// On macOS 27.3 and later the prompt, the recording controls and the
// processing status are a system Live Activity: the Dynamic Island draws it
// on MacBook Pros that have one, and the menu bar draws the same activity on
// every other Mac. The custom panel at the camera stays for earlier macOS,
// for users who turn the Live Activity off, and for any moment the system
// refuses to start one (the app must normally be in front to start one).
//
// One activity covers one episode: it starts when the phase leaves idle,
// follows every phase after that, and ends when the phase returns to idle.
@MainActor
final class LiveActivityPresenter {
    private let model: AppModel
    private var cancellables: Set<AnyCancellable> = []
    private var lastContent: MeetingActivityContent?
    // The user closed the activity from the system UI: don't put it back,
    // or the camera overlay in its place, until the phase is idle again.
    private var closedByUser = false
    private var driver: AnyObject?

    init(model: AppModel) {
        self.model = model
        MeetingActivityActionRouter.handler = { [weak self, weak model] action in
            model?.performLiveActivityAction(action)
            // Request the activity now, inside the intent's perform: macOS
            // lets work a LiveActivityIntent started begin an activity even
            // when the app isn't in front, but only while that work runs.
            self?.sync()
        }
#if canImport(ActivityKit)
        if #available(macOS 27.3, *) {
            driver = ActivityDriver(onDismissedByUser: { [weak self] in self?.userClosedActivity() })
        }
#endif
    }

    func start() {
        refreshAvailability()
        Publishers.CombineLatest4(
            model.$phase.removeDuplicates(),
            model.$microphoneIncluded.removeDuplicates(),
            model.$recordingWarning.removeDuplicates(),
            model.settings.$usesSystemLiveActivity.removeDuplicates()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _, _ in
            // Published values change in willSet; read them after.
            DispatchQueue.main.async { self?.sync() }
        }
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
        let content = MeetingActivityContent.make(
            phase: model.phase,
            microphoneIncluded: model.microphoneIncluded,
            recordingWarning: model.recordingWarning,
            capturingSourceName: model.capturingSourceName,
            runningJobTitle: model.processingQueue.running?.title
        )

        guard let content, model.systemLiveActivityAvailable else {
            // Idle, or switched off: end whatever is showing.
            if content == nil { closedByUser = false }
            lastContent = nil
            endActivity()
            setOwnsControls(false)
            return
        }
        guard !closedByUser else { return }
        guard content != lastContent else { return }

        if showActivity(content) {
            lastContent = content
            setOwnsControls(true)
        } else {
            // The system said no (most often: the app was not in front when
            // the activity would have started). The camera overlay shows
            // this phase instead, and the next phase asks again.
            lastContent = nil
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

    private func showActivity(_ content: MeetingActivityContent) -> Bool {
#if canImport(ActivityKit)
        if #available(macOS 27.3, *), let driver = driver as? ActivityDriver {
            return driver.show(content)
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
}

#if canImport(ActivityKit)
@available(macOS 27.3, *)
@MainActor
private final class ActivityDriver {
    private var activity: Activity<MeetingActivityAttributes>?
    private var stateTask: Task<Void, Never>?
    private let onDismissedByUser: () -> Void

    init(onDismissedByUser: @escaping () -> Void) {
        self.onDismissedByUser = onDismissedByUser
        // A crash or a force quit can leave an activity from last time.
        for stale in Activity<MeetingActivityAttributes>.activities {
            Task { await stale.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func show(_ content: MeetingActivityContent) -> Bool {
        let update = ActivityContent(state: content, staleDate: nil, relevanceScore: Self.relevance(content))
        if let activity, activity.activityState != .ended, activity.activityState != .dismissed {
            Task { await activity.update(update) }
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
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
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
    // outranks background status.
    private static func relevance(_ content: MeetingActivityContent) -> Double {
        switch content.stage {
        case .prompt, .failed: 100
        case .preparing, .recording: 80
        case .completed: 60
        case .saving, .transcribing, .analyzing: 40
        }
    }
}
#endif

extension MeetingActivityContent {
    // The Live Activity's state for a phase; nil when nothing should show.
    // Mirrors what the camera overlay shows for the same phase.
    static func make(
        phase: RecorderPhase,
        microphoneIncluded: Bool,
        recordingWarning: String?,
        capturingSourceName: String?,
        runningJobTitle: String?
    ) -> MeetingActivityContent? {
        switch phase {
        case .idle:
            return nil
        case let .prompt(candidate):
            return MeetingActivityContent(
                stage: .prompt,
                title: NotchView.serviceName(candidate.appName),
                detail: "Record this meeting?",
                fromBrowser: candidate.trigger == .browser
            )
        case let .preparing(candidate):
            return MeetingActivityContent(stage: .preparing, title: "Starting", detail: candidate.appName)
        case let .recording(session):
            return MeetingActivityContent(
                stage: .recording,
                title: NotchView.serviceName(session.candidate.appName),
                detail: recordingWarning ?? "",
                startedAt: session.startedAt,
                microphoneOn: microphoneIncluded,
                hasWarning: recordingWarning != nil
            )
        case .saving:
            return MeetingActivityContent(stage: .saving, title: "Saving", detail: capturingSourceName ?? "audio")
        case let .transcribing(progress):
            let percent = (min(max(progress, 0), 1) * 100).rounded(.down) / 100
            return MeetingActivityContent(
                stage: .transcribing,
                title: "Transcribing",
                detail: "\(Int(percent * 100))%",
                progress: percent
            )
        case .analyzing:
            return MeetingActivityContent(stage: .analyzing, title: "Writing notes", detail: runningJobTitle ?? "")
        case let .completed(record):
            return MeetingActivityContent(stage: .completed, title: "Notes saved", detail: record.title)
        case let .failed(message, audioURL):
            let summary = NotchView.failureSummary(message)
            let needsSettings = NotchView.isAPIKeyProblem(message)
            return MeetingActivityContent(
                stage: .failed,
                title: summary.title,
                detail: summary.detail,
                canRetry: !needsSettings && audioURL != nil,
                needsSettings: needsSettings
            )
        }
    }
}
