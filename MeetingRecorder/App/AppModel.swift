import AppKit
import AVFoundation
import Combine
import CoreGraphics
import EventKit
import Foundation
import ServiceManagement
import UniformTypeIdentifiers
import UserNotifications

enum ProcessingError: LocalizedError {
    case missingAPIKey
    case unreadableTranscript

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Add your OpenRouter API key in Settings to transcribe. The audio has been kept."
        case .unreadableTranscript:
            return "The file is empty or isn’t plain text."
        }
    }
}

enum NoteTab: String {
    case notes = "Notes"
    case transcript = "Transcript"
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published private(set) var phase: RecorderPhase = .idle {
        didSet {
            guard oldValue != phase else { return }
            // Every moment starts out open. A recording that learns more
            // about its call is still the same recording.
            if !(oldValue.isRecording && phase.isRecording) { notchCollapsed = false }
        }
    }
    @Published private(set) var transcripts: [TranscriptRecord] = []
    @Published private(set) var folders: [String] = []
    // What is wrong with the running capture, if anything.
    @Published private(set) var captureWarning: CaptureWarning?
    // The microphone in use, as macOS calls it.
    @Published private(set) var microphoneName: String?
    // The call being recorded is over, and the recording asks to stop.
    @Published private(set) var callHasEnded = false
    // A call that started while something else was going on. It is offered
    // beside a recording, and asked about once nothing is in the way.
    @Published private(set) var otherCall: MeetingCandidate?
    @Published private(set) var hasAPIKey = false
    @Published private(set) var microphoneAuthorized = false
    @Published private(set) var screenAuthorized = false
    @Published private(set) var calendarAuthorized = false
    @Published private(set) var microphoneAccessState: AccessState = .notAsked
    @Published private(set) var screenAccessState: AccessState = .notAsked
    @Published private(set) var calendarAccessState: AccessState = .notAsked
    @Published private(set) var notificationAccessState: AccessState = .notAsked
    @Published private(set) var microphoneIncluded = true
    @Published private(set) var systemAudioIncluded = true
    @Published private(set) var notchCollapsed = false
    // macOS 27.3+ with Live Activities allowed and the setting on: the
    // system Live Activity is how live controls appear.
    @Published var systemLiveActivityAvailable = false
    // The system Live Activity is handling the current phase, so the camera
    // overlay stays out of the way.
    @Published var liveActivityOwnsControls = false
    // It was closed from the system's own controls. Nothing takes its place
    // on screen until the next meeting.
    @Published var liveActivityWasClosed = false
    // Finished and unfinished meetings are announced one by one here, so a
    // result never has to wait for the recorder, or for another meeting.
    let notices = PassthroughSubject<SystemNotice, Never>()
    // Notifications about something that has been dealt with since.
    let settledNotices = PassthroughSubject<SystemNotice.Topic, Never>()
    // Bumped when Settings should open on its own (first launch, missing
    // permissions). The menu bar label observes it and calls openSettings:
    // SwiftUI removed the showSettingsWindow: action route in macOS 14.
    @Published private(set) var settingsOpenRequest = 0
    // Bumped to open the Meeting Library from outside a view (a notification,
    // the menu); requestedItem is what to select there, if anything.
    @Published private(set) var libraryOpenRequest = 0
    @Published private(set) var requestedItem: LibraryItem?
    @Published private(set) var regeneratingNoteIDs: Set<UUID> = []
    // Finished since the user last looked at them.
    @Published private(set) var newMeetings: Set<UUID> = []
    @Published var libraryAlert: String?
    @Published var libraryIsOpen = false
    @Published var noteTab: NoteTab = .notes
    @Published private(set) var searchFocusToken = 0

    // Meetings waiting for or going through transcription and analysis.
    // Persisted, so a relaunch resumes them and failures keep their Retry.
    @Published private(set) var processingQueue = ProcessingQueue()
    // OpenRouter's model list and prices, for the Settings pickers.
    let modelCatalog = ModelCatalog()

    var processingJobs: [ProcessingJob] { processingQueue.jobs }

    var microphone: MicrophoneState {
        MicrophoneState(included: microphoneIncluded, warning: captureWarning)
    }

    // What the overlay or the Live Activity has to show right now.
    var liveMoment: LiveMoment? {
        LiveMoment(phase: phase, microphone: microphone, callEnded: callHasEnded, next: nextStep)
    }

    // The moment after each change to it. It arrives once the change is
    // complete, so whatever reads the model then agrees with it.
    var liveMoments: AnyPublisher<LiveMoment?, Never> {
        Publishers.CombineLatest4($phase, $captureWarning, $microphoneIncluded, $callHasEnded)
            .receive(on: DispatchQueue.main)
            .map { [weak self] _ in self?.liveMoment }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    // The overlay or the Live Activity shows the running recording, so the
    // menu bar doesn't have to count along.
    var showsControlsOnScreen: Bool {
        liveActivityOwnsControls ? !liveActivityWasClosed : settings.showsNotchOverlay
    }

    // Where a recording goes once it's saved.
    private var nextStep: String? {
        guard hasAPIKey else { return nil }
        return settings.analysisEnabled ? "Writing notes…" : "Transcribing…"
    }

    // Something only the user can fix. Someone who refused the microphone
    // has decided, so that alone doesn't ask for attention.
    var needsAttention: Bool {
        !processingQueue.failed.isEmpty
            || !hasAPIKey
            || !screenAuthorized
            || microphoneAccessState == .notAsked
    }

    // A new recording can start: nothing is being asked, captured or saved.
    var canStartRecording: Bool { phase.isAvailable }

    let settings: AppSettings

    private let store: TranscriptStore
    private let recorder: ScreenAudioRecorder
    private let transcriptionClient: TranscriptionClient
    private let analysisClient: AnalysisClient
    // Calls going on right now, the newest last, and what the call apps are
    // doing with audio at this moment.
    private var activeCalls: [MeetingCandidate] = []
    private var callsUsingAudio: Set<String> = []
    private var callsUsingMicrophone: Set<String> = []
    // Meetings the user chose not to record.
    private var declinedEvents: Set<String> = []
    private var callEnd = CallEndPolicy()
    private var callWatch: Task<Void, Never>?
    private var started = false
    private var processingWorker: Task<Void, Never>?
    // Takes a passing state (saved, couldn't start) off the screen again.
    private var expiry: Task<Void, Never>?

    private lazy var activityMonitor = MeetingActivityMonitor(
        handler: { [weak self] candidate in
            Task { @MainActor in self?.offer(candidate) }
        },
        endedHandler: { [weak self] candidateID in
            Task { @MainActor in self?.callEnded(candidateID) }
        },
        audioHandler: { [weak self] usingAudio, usingMicrophone in
            Task { @MainActor in
                self?.callsUsingAudio = usingAudio
                self?.callsUsingMicrophone = usingMicrophone
            }
        }
    )

    private lazy var calendarMonitor = CalendarMeetingMonitor(
        handler: { [weak self] candidate in self?.offer(candidate) },
        endedHandler: { [weak self] candidateID in self?.callEnded(candidateID) }
    )

    private init(
        store: TranscriptStore = TranscriptStore(),
        transcriptionClient: TranscriptionClient = TranscriptionClient(),
        analysisClient: AnalysisClient = AnalysisClient(),
        settings: AppSettings = AppSettings()
    ) {
#if DEBUG
        // Screenshot/demo isolation: point the whole store at a scratch root.
        let arguments = ProcessInfo.processInfo.arguments
        if let flagIndex = arguments.firstIndex(of: "--store-root"),
           arguments.indices.contains(flagIndex + 1) {
            self.store = TranscriptStore(rootURL: URL(filePath: arguments[flagIndex + 1]))
        } else {
            self.store = store
        }
#else
        self.store = store
#endif
        self.transcriptionClient = transcriptionClient
        self.analysisClient = analysisClient
        self.settings = settings
        recorder = ScreenAudioRecorder(store: self.store)
    }

    func start() {
        guard !started else { return }
        started = true

        try? store.prepareDirectories()
        reloadTranscripts()
        // Meetings deleted in Finder since then aren't news either.
        newMeetings = settings.newMeetings.intersection(transcripts.map(\.id))
        refreshPermissionState()
        recorder.failureHandler = { [weak self] error in
            self?.activeRecordingDidFail(error)
        }
        recorder.warningHandler = { [weak self] warning in
            guard let self else { return }
            captureWarning = warning
            // A microphone that went missing has to be seen once.
            if microphone.hasProblem { notchCollapsed = false }
        }
        processingQueue = store.loadProcessingQueue().resumed()
        persistProcessingQueue()
        recoverOrphanedRecordings()
        runProcessingQueue()
        activityMonitor.start()
        runCaptureHarnessIfRequested()

        if settings.launchAtLogin {
            setLaunchAtLogin(true)
        }
        if settings.calendarBackup {
            Task { await enableCalendarBackup() }
        }

        // The calendar only helps with names and reminders. Someone who
        // refused it isn't asked again, by Settings or otherwise.
        let isDemo = ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("--demo-") }
        if !isDemo, !hasAPIKey || !microphoneAuthorized || !screenAuthorized {
            settingsOpenRequest += 1
        }

#if DEBUG
        if let demo = Self.demoPhase() { phase = demo }
#endif
    }

#if DEBUG
    // `--demo-phase <name>` holds the recorder in one state, so each can be
    // looked at without a real call: question, starting, recording, saving,
    // saved or cannot-record. `--demo-prompt` and `--demo-recording` are
    // short for the two seen most.
    private static func demoPhase() -> RecorderPhase? {
        let arguments = ProcessInfo.processInfo.arguments
        let call = MeetingCandidate(
            id: "demo:arc",
            appName: "Arc",
            bundleIdentifier: "company.thebrowser.Browser",
            processIdentifier: nil,
            trigger: .browser,
            event: MatchedCalendarEvent(title: "Weekly Product Sync", attendees: [], calendarName: nil)
        )
        let session = RecordingSession(candidate: call, startedAt: .now.addingTimeInterval(-67))
        var name: String?
        if let index = arguments.firstIndex(of: "--demo-phase"), arguments.indices.contains(index + 1) {
            name = arguments[index + 1]
        } else if arguments.contains("--demo-prompt") {
            name = "question"
        } else if arguments.contains("--demo-recording") {
            name = "recording"
        }
        switch name {
        case "question": return .prompt(call)
        case "starting": return .preparing(call)
        case "recording": return .recording(session)
        case "saving": return .saving(session)
        case "saved": return .saved(session)
        case "cannot-record": return .cannotRecord(.systemAudioOff)
        default: return nil
        }
    }
#endif

    // MARK: - Questions

    func offer(_ candidate: MeetingCandidate) {
        let candidate = named(candidate)
        if candidate.isCall {
            activeCalls.removeAll { $0.id == candidate.id }
            activeCalls.append(candidate)
        }
        switch phase.offerAction(for: candidate) {
        case .present:
            // The same meeting asks once: from the calendar, or when its
            // call starts, but not both.
            if let event = candidate.event?.id, declinedEvents.contains(event) { return }
            phase = .prompt(candidate)
        case .join:
            guard case let .prompt(existing) = phase else { return }
            phase = .prompt(candidate.keepingEvent(of: existing))
        case .queue:
            otherCall = candidate
        case .follow, .ignore:
            // A recording finds its own call once that uses the microphone.
            return
        }
    }

    // The call is over, so there is nothing left to ask about.
    private func callEnded(_ id: String) {
        activeCalls.removeAll { $0.id == id }
        if otherCall?.id == id { otherCall = nil }
        if case let .prompt(candidate) = phase, candidate.id == id {
            presentOtherCall(or: .idle)
        }
    }

    // What the calendar says about a meeting that starts now.
    private func named(_ candidate: MeetingCandidate) -> MeetingCandidate {
        guard candidate.event == nil, settings.calendarBackup,
              let event = calendarMonitor.eventStarting(near: .now)
        else { return candidate }
        var named = candidate
        named.event = event
        return named
    }

    func recordPromptedMeeting() {
        guard case let .prompt(candidate) = phase else { return }
        startRecording(candidate)
    }

    func dismissPrompt() {
        guard case let .prompt(candidate) = phase else { return }
        if candidate.isCall { activityMonitor.suppress(candidateID: candidate.id) }
        if let event = candidate.event?.id { declinedEvents.insert(event) }
        presentOtherCall(or: .idle)
    }

    // MARK: - Recording

    // Started by hand. In the middle of a call it records that call, under
    // its name.
    func startManualRecording() {
        if case .prompt = phase {
            recordPromptedMeeting()
        } else if phase.isAvailable {
            startRecording(activeCalls.last ?? named(.manual))
        }
    }

    func stopRecording() {
        guard case let .recording(session) = phase else { return }
        finishCapture(session: session, failure: nil)
    }

    // The call is over, but the meeting isn't.
    func keepRecording() {
        callEnd.keepRecording()
        callHasEnded = false
    }

    func stopAndRecordOtherCall() {
        guard case let .recording(session) = phase, let call = otherCall else { return }
        otherCall = nil
        finishCapture(session: session, failure: nil, thenRecord: call)
    }

    private func startRecording(_ candidate: MeetingCandidate) {
        expiry?.cancel()
        microphoneIncluded = true
        systemAudioIncluded = true
        captureWarning = nil
        microphoneName = ScreenAudioRecorder.microphoneName(preferredID: settings.microphoneID)
        if otherCall?.id == candidate.id { otherCall = nil }
        phase = .preparing(candidate)
        activityMonitor.setRecording(true)
        Task {
            do {
                try await recorder.start(candidate: candidate, microphoneID: settings.microphoneID)
                phase = .recording(RecordingSession(candidate: candidate, startedAt: .now))
                watchCall()
            } catch {
                activityMonitor.setRecording(false)
                show(CaptureProblem(startError: error))
            }
        }
    }

    // Follows the call that is being recorded: once a second it checks
    // whether the call app still uses audio.
    private func watchCall() {
        callEnd = CallEndPolicy()
        callWatch?.cancel()
        callWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.checkCall()
            }
        }
    }

    private func checkCall() {
        guard case var .recording(session) = phase else { return }
        guard session.candidate.isCall else {
            // Started by hand or from the calendar. The first call that uses
            // the microphone is this meeting; a chat app's ringtone isn't.
            guard let call = activeCalls.last(where: { callsUsingMicrophone.contains($0.id) }),
                  phase.offerAction(for: call) == .follow
            else { return }
            session.candidate = call.keepingEvent(of: session.candidate)
            phase = .recording(session)
            return
        }
        switch callEnd.update(
            isCallRunning: callsUsingAudio.contains(session.candidate.id),
            level: recorder.takePeakLevel(),
            now: .now
        ) {
        case .none:
            break
        case .ask:
            notchCollapsed = false
            callHasEnded = true
        case .withdraw:
            callHasEnded = false
        case .stop:
            stopRecording()
        }
    }

    // Stops the capture and hands its audio to the background queue. The
    // screen is free again as soon as the audio is saved, so the next meeting
    // can be recorded while this one transcribes.
    private func finishCapture(
        session: RecordingSession,
        failure: (any Error)?,
        thenRecord next: MeetingCandidate? = nil
    ) {
        callWatch?.cancel()
        callHasEnded = false
        phase = .saving(session)

        Task {
            let expectedDuration = Date().timeIntervalSince(session.startedAt)
            do {
                let artifacts = try await recorder.stop(expectedDuration: expectedDuration)
                if let failure {
                    // The stream died mid-meeting: keep what was captured as
                    // an unfinished meeting, so the user decides whether a
                    // partial recording is worth transcribing.
                    addUnfinished(session, artifacts, failure: MeetingFailure(failure))
                    phase = .idle
                } else {
                    enqueue(ProcessingJob(session: session, source: .recording(artifacts)))
                    phase = .saved(session)
                    expire(after: .seconds(3))
                }
            } catch {
                // Audio that was finalized but failed a check (a short file,
                // an interrupted capture) is kept; when nothing usable was
                // produced there is nothing to keep.
                if let artifacts = recorder.lastArtifacts {
                    addUnfinished(session, artifacts, failure: MeetingFailure(failure ?? error))
                    phase = .idle
                } else {
                    show(CaptureProblem(stopError: failure ?? error))
                }
            }
            activityMonitor.setRecording(false)
            if let next {
                startRecording(next)
            } else if otherCall != nil {
                presentOtherCall(or: phase)
            }
        }
    }

    private func addUnfinished(_ session: RecordingSession, _ artifacts: RecordingArtifacts, failure: MeetingFailure) {
        let job = ProcessingJob(
            session: session,
            source: .recording(artifacts),
            state: .failed(message: failure.message)
        )
        processingQueue.add(job)
        persistProcessingQueue()
        notices.send(.unfinished(job, failure: failure))
    }

    // Something the user can fix stays on screen until it's fixed or
    // dismissed. The rest only has to be read.
    private func show(_ problem: CaptureProblem) {
        phase = .cannotRecord(problem)
        if problem.fix == nil { expire(after: .seconds(8)) }
    }

    private func expire(after delay: Duration) {
        expiry?.cancel()
        let passing = phase
        expiry = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.phase == passing else { return }
            self.phase = .idle
        }
    }

    private func activeRecordingDidFail(_ error: any Error) {
        guard case let .recording(session) = phase else { return }
        finishCapture(session: session, failure: error)
    }

    // The call that waited is asked about as soon as the screen is free.
    private func presentOtherCall(or fallback: RecorderPhase) {
        guard let call = otherCall else {
            phase = fallback
            return
        }
        otherCall = nil
        phase = .prompt(call)
    }

    // MARK: - Quitting

    // A meeting is being recorded or saved, so quitting now would lose it.
    var isCapturing: Bool {
        switch phase {
        case .preparing, .recording, .saving: true
        case .idle, .prompt, .saved, .cannotRecord: false
        }
    }

    // Saves the running recording. Its notes are written at the next launch.
    func finishBeforeQuitting() async {
        otherCall = nil
        while isCapturing {
            if case let .recording(session) = phase { finishCapture(session: session, failure: nil) }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    // Headless capture harness for debug builds:
    //   --start-recording                 start a manual recording after launch
    //   --stop-after <seconds>            stop it (runs the normal pipeline)
    //   --simulate-interruption-at <sec>  force the stream-restart path mid-recording
    private func runCaptureHarnessIfRequested() {
#if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--start-recording") else { return }
        func seconds(after flag: String) -> Double? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return Double(arguments[index + 1])
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            startManualRecording()
            if let at = seconds(after: "--simulate-interruption-at") {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(at))
                    await recorder.simulateInterruption()
                }
            }
            if let after = seconds(after: "--stop-after") {
                try? await Task.sleep(for: .seconds(after))
                stopRecording()
            }
        }
#endif
    }

    func toggleMicrophoneIncluded() {
        guard phase.isRecording else { return }
        microphoneIncluded.toggle()
        recorder.setMicrophoneIncluded(microphoneIncluded)
    }

    func toggleSystemAudioIncluded() {
        guard phase.isRecording else { return }
        systemAudioIncluded.toggle()
        recorder.setSystemAudioIncluded(systemAudioIncluded)
    }

    // A push upward: a running recording tucks beside the camera, anything
    // else goes away.
    func collapseOrDismissNotch() {
        switch phase {
        case .prompt:
            dismissPrompt()
        case .recording where callHasEnded:
            keepRecording()
        case .recording:
            notchCollapsed = true
        case .cannotRecord, .saved:
            dismissStatus()
        case .idle, .preparing, .saving:
            break
        }
    }

    func dismissStatus() {
        guard phase.isAvailable else { return }
        phase = .idle
    }

    // Settings opens from the menu bar label, the one view that can always
    // reach openSettings; the notch asks for it through the same counter.
    func openSettings() {
        settingsOpenRequest += 1
    }

    func openLibrary(selecting item: LibraryItem? = nil) {
        requestedItem = item
        libraryOpenRequest += 1
    }

    // MARK: - Notifications

    func requestNotificationAccess() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        await refreshNotificationAccess()
    }

    func refreshNotificationAccess() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationAccessState = switch settings.authorizationStatus {
        case .authorized, .provisional: .allowed
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    // A click on a notification.
    func open(_ target: SystemNotice.Target) {
        switch target {
        case let .meeting(id): openLibrary(selecting: .meeting(id))
        case let .unfinished(id): openLibrary(selecting: .unfinished(id))
        case .library: openLibrary()
        }
    }

    // A button on a notification. It may be pressed long after the
    // notification arrived, so a meeting that is gone by then is left alone.
    func perform(_ action: SystemNotice.Action, on target: SystemNotice.Target?) {
        let record: TranscriptRecord? = {
            guard case let .meeting(id) = target else { return nil }
            return transcripts.first { $0.id == id }
        }()
        switch action {
        case .record: recordPromptedMeeting()
        case .dontRecord: dismissPrompt()
        case .stop: stopRecording()
        case .keepRecording: keepRecording()
        case .copyNotes: record.map(copyNotes)
        case .copyTranscript: record.map(copyTranscript)
        case .tryAgain, .transcribeAnyway:
            if case let .unfinished(id) = target {
                retryJob(id)
            } else if let record {
                regenerateNotes(for: record)
            }
        case let .fix(fix): self.fix(fix)
        }
    }

    // A button on the system Live Activity. Each acts on the phase as it is
    // now, so a press on an activity that is a moment out of date is a no-op.
    func performLiveActivityAction(_ action: MeetingActivityAction) {
        switch action {
        case .record: recordPromptedMeeting()
        case .start: startManualRecording()
        case .dontRecord: dismissPrompt()
        case .stop: stopRecording()
        case .keepRecording: keepRecording()
        case .toggleMicrophone: toggleMicrophoneIncluded()
        case .allowSystemAudio: fix(.allowSystemAudio)
        case .dismiss: dismissStatus()
        }
    }

    func expandNotch() {
        notchCollapsed = false
    }

    // MARK: - Fixes

    // Opens the place where the user puts something right.
    func fix(_ fix: MeetingFailure.Fix) {
        switch fix {
        case .updateAPIKey, .addAPIKey, .chooseModel:
            openSettings()
        case .addCredits:
            NSWorkspace.shared.open(AppLinks.credits)
        case .changeKeyLimit:
            NSWorkspace.shared.open(AppLinks.keys)
        case .allowSystemAudio:
            if case .cannotRecord = phase { dismissStatus() }
            requestScreenAccess()
        case .allowMicrophone:
            if microphoneAccessState == .notAsked {
                Task { await requestMicrophoneAccess() }
            } else {
                openPrivacySettings(for: .microphone)
            }
        }
    }

    func retryJob(_ id: UUID) {
        retryJobs([id])
    }

    func retryAllJobs() {
        retryJobs(processingQueue.failed.map(\.id))
    }

    private func retryJobs(_ ids: [UUID]) {
        for id in ids {
            processingQueue.retry(id)
            settledNotices.send(.meeting(id))
        }
        persistProcessingQueue()
        runProcessingQueue()
    }

    // Drops a failed job from the queue. Its audio stays in the Recordings
    // folder; nothing the user recorded is deleted here.
    func removeJob(_ id: UUID) {
        guard let job = processingQueue.job(id), !job.state.isRunning else { return }
        processingQueue.remove(id)
        settledNotices.send(.meeting(id))
        persistProcessingQueue()
    }

    func saveAPIKey(_ value: String) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try KeychainStore.deleteAPIKey()
        } else {
            try KeychainStore.saveAPIKey(trimmed)
        }
        refreshPermissionState()
    }

    func requestCapturePermissions() async {
        _ = await recorder.requestPermissions()
        refreshPermissionState()
    }

    private static let askedForScreenKey = "askedForScreenCapture"

    var needsRecordingAccess: Bool { !microphoneAuthorized || !screenAuthorized }

    func requestMicrophoneAccess() async {
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        refreshPermissionState()
    }

    func requestScreenAccess() {
        let askedBefore = UserDefaults.standard.bool(forKey: Self.askedForScreenKey)
        UserDefaults.standard.set(true, forKey: Self.askedForScreenKey)
        // The system prompt only appears the first time; after that, only
        // System Settings can grant it.
        if !CGRequestScreenCaptureAccess(), askedBefore {
            openPrivacySettings(for: .screen)
        }
        refreshPermissionState()
    }

    enum PrivacyPane {
        case microphone, screen
    }

    func openPrivacySettings(for pane: PrivacyPane) {
        openPrivacySettings(pane: pane == .microphone ? "Privacy_Microphone" : "Privacy_ScreenCapture")
    }

    func openRecordingPrivacySettings() {
        if !microphoneAuthorized {
            openPrivacySettings(pane: "Privacy_Microphone")
        } else {
            openPrivacySettings(pane: "Privacy_ScreenCapture")
        }
    }

    func enableCalendarBackup() async {
        guard settings.calendarBackup else {
            calendarMonitor.stop()
            refreshPermissionState()
            return
        }
        calendarAuthorized = await calendarMonitor.requestAccessAndStart()
        if !calendarAuthorized {
            calendarMonitor.stop()
        }
    }

    func openCalendarPrivacySettings() {
        openPrivacySettings(pane: "Privacy_Calendars")
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        settings.launchAtLogin = enabled
        do {
            if enabled, SMAppService.mainApp.status != .enabled {
                try SMAppService.mainApp.register()
            } else if !enabled, SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            settings.launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    func revealTranscripts() {
        try? store.prepareDirectories()
        NSWorkspace.shared.activateFileViewerSelecting([store.transcriptsURL])
    }

    func revealAudio(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func copyTranscript(_ record: TranscriptRecord) {
        copy(record.text)
    }

    func copyNotes(_ record: TranscriptRecord) {
        copy(record.analysis ?? record.text)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: - Import

    func presentImportPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a recording or transcript to import."
        panel.prompt = "Import"
        panel.allowedContentTypes = [.audio, .plainText]
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in self?.importMeeting(from: url) }
        }
    }

    // Files only join the queue, so this works in the middle of a recording.
    func importMeeting(from url: URL) {
        let name = url.deletingPathExtension().lastPathComponent
        let kind = ImportKind.classify(url)
        let session = RecordingSession(
            candidate: MeetingCandidate(
                id: kind == .transcript ? "import:text" : "import:audio",
                appName: kind == .transcript ? "Imported transcript" : "Imported recording",
                bundleIdentifier: nil,
                processIdentifier: nil,
                trigger: .manual,
                fileName: name
            ),
            startedAt: Self.fileDate(of: url)
        )
        do {
            enqueue(ProcessingJob(session: session, source: try importedSource(url, kind: kind, title: name)))
        } catch {
            let notice = SystemNotice.notImported(name, reason: error.localizedDescription)
            if libraryIsOpen {
                libraryAlert = "\(notice.title). \(notice.body)"
            } else {
                notices.send(notice)
            }
        }
    }

    private func importedSource(_ url: URL, kind: ImportKind, title: String) throws -> ProcessingJob.Source {
        switch kind {
        case .transcript:
            let text = (try? String(contentsOf: url, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { throw ProcessingError.unreadableTranscript }
            return .transcript(title: title, text: text)
        case .audio:
            let fileExtension = url.pathExtension.isEmpty ? "m4a" : url.pathExtension
            let copyURL = try store.newRecordingURL(extension: fileExtension, suffix: "import")
            try FileManager.default.copyItem(at: url, to: copyURL)
            return .recording(RecordingArtifacts(combinedURL: copyURL, microphoneURL: nil, systemURL: nil))
        }
    }

    private static func fileDate(of url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .now
    }

    // MARK: - Library

    func reloadTranscripts() {
        transcripts = store.loadTranscripts()
        folders = store.folders()
    }

    // The user has this meeting in front of them, so it's no longer news.
    func markSeen(_ id: UUID) {
        guard newMeetings.remove(id) != nil else { return }
        settings.newMeetings = newMeetings
        settledNotices.send(.meeting(id))
    }

    private func markNew(_ id: UUID) {
        newMeetings.insert(id)
        settings.newMeetings = newMeetings
    }

    func moveTranscript(_ record: TranscriptRecord, toFolder folder: String?) {
        do {
            _ = try store.move(record, toFolder: folder)
        } catch {
            libraryAlert = "The meeting couldn't be moved: \(error.localizedDescription)"
        }
        reloadTranscripts()
    }

    @discardableResult
    func createFolder(_ name: String) -> String? {
        do {
            let created = try store.createFolder(name)
            reloadTranscripts()
            return created
        } catch {
            libraryAlert = "The folder couldn't be created: \(error.localizedDescription)"
            return nil
        }
    }

    func deleteTranscript(_ record: TranscriptRecord) {
        do {
            try store.trash(record)
        } catch {
            libraryAlert = "The meeting couldn't be moved to the Trash: \(error.localizedDescription)"
        }
        reloadTranscripts()
    }

    func renameTranscript(_ record: TranscriptRecord, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != record.title else { return }
        do {
            _ = try store.rename(record, to: trimmed)
            reloadTranscripts()
        } catch {
            libraryAlert = "The meeting couldn't be renamed: \(error.localizedDescription)"
        }
    }

    @discardableResult
    func renameFolder(_ name: String, to newName: String) -> String? {
        do {
            let renamed = try store.renameFolder(name, to: newName)
            reloadTranscripts()
            return renamed
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            libraryAlert = "A folder named “\(newName)” already exists."
            return nil
        } catch {
            libraryAlert = "The folder couldn't be renamed: \(error.localizedDescription)"
            return nil
        }
    }

    func deleteFolder(_ name: String) {
        do {
            try store.deleteFolder(name)
            reloadTranscripts()
        } catch {
            libraryAlert = "The folder couldn't be removed: \(error.localizedDescription)"
            reloadTranscripts()
        }
    }

    // Re-runs the LLM over an existing meeting with the current prompt and
    // model. The title and folder are deliberately left alone — the user may
    // have renamed or refiled the meeting, and regeneration must not undo that.
    func regenerateNotes(for record: TranscriptRecord) {
        guard !regeneratingNoteIDs.contains(record.id) else { return }
        guard let apiKey = KeychainStore.loadAPIKey(), !apiKey.isEmpty else {
            libraryAlert = "Add your OpenRouter API key in Settings to write meeting notes."
            return
        }
        guard var note = store.note(for: record),
              !note.transcriptMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            libraryAlert = "This meeting has no transcript to analyze."
            return
        }
        regeneratingNoteIDs.insert(record.id)

        Task {
            do {
                let context = AnalysisContext(
                    fallbackTitle: record.title,
                    sourceApplication: record.sourceApplication,
                    startedAt: record.startedAt,
                    duration: record.duration,
                    calendarEvent: nil,
                    existingFolders: store.folders()
                )
                let (outcome, analysisCost) = try await analysisClient.analyze(
                    transcript: note.transcriptMarkdown,
                    context: context,
                    apiKey: apiKey,
                    model: settings.analysisModel,
                    instructions: settings.analysisPrompt
                )
                note.analysisMarkdown = outcome.analysisMarkdown
                if note.cost != nil || analysisCost != nil {
                    note.cost = (note.cost ?? 0) + (analysisCost ?? 0)
                }
                _ = try store.update(record, with: note)
                reloadTranscripts()
            } catch {
                libraryAlert = "Notes couldn't be regenerated: \(error.localizedDescription)"
            }
            regeneratingNoteIDs.remove(record.id)
        }
    }

    func requestSearchFocus() {
        searchFocusToken += 1
    }

    // MARK: - Obsidian vault link

    var obsidianVaultURL: URL? {
        settings.obsidianVaultPath.isEmpty ? nil : URL(filePath: settings.obsidianVaultPath)
    }

    var obsidianVaultLinked: Bool {
        guard let vault = obsidianVaultURL else { return false }
        return ObsidianVaultLink.isLinked(vaultRoot: vault, transcriptsURL: store.transcriptsURL)
    }

    func linkObsidianVault(at vaultRoot: URL) throws {
        try store.prepareDirectories()
        _ = try ObsidianVaultLink.link(vaultRoot: vaultRoot, transcriptsURL: store.transcriptsURL)
        settings.obsidianVaultPath = vaultRoot.path
    }

    func unlinkObsidianVault() {
        if let vault = obsidianVaultURL {
            try? ObsidianVaultLink.unlink(vaultRoot: vault, transcriptsURL: store.transcriptsURL)
        }
        settings.obsidianVaultPath = ""
    }

    func openInObsidian(_ record: TranscriptRecord) {
        guard let vault = obsidianVaultURL,
              let url = ObsidianVaultLink.openURL(for: record, vaultRoot: vault)
        else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Crash recovery

    // A crash mid-recording strands the captured segments in a hidden work
    // directory. Finalize them on the next launch and feed the result through
    // the normal pipeline so the meeting lands in the library. The candidate
    // list is captured synchronously — before any monitor callback can start a
    // new recording — and the sweep is skipped while a second instance of the
    // app is running, so no listed directory can still have a live writer.
    private func recoverOrphanedRecordings() {
        if let bundleID = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).count > 1 {
            return
        }
        let orphans = RecordingRecovery.orphanedWorkDirectories(
            in: store.recordingsURL,
            excluding: recorder.activeWorkDirectory
        )
        guard !orphans.isEmpty else { return }

        // Recovery mixes audio off the main actor and only adds jobs, so it
        // never gets in the way of a question or a new recording.
        Task {
            for directory in orphans {
                do {
                    guard let recovered = try await RecordingRecovery.recover(
                        workDirectory: directory,
                        into: store
                    ) else { continue }
                    let session = RecordingSession(
                        candidate: MeetingCandidate(
                            id: MeetingCandidate.recoveredPrefix + directory.lastPathComponent,
                            appName: "Recovered",
                            bundleIdentifier: nil,
                            processIdentifier: nil,
                            trigger: .manual
                        ),
                        startedAt: recovered.startedAt
                    )
                    enqueue(ProcessingJob(session: session, source: .recording(recovered.artifacts)))
                } catch {
                    libraryAlert = "A recording interrupted by a crash couldn't be recovered: \(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - Background processing

    private func enqueue(_ job: ProcessingJob) {
        processingQueue.add(job)
        persistProcessingQueue()
        runProcessingQueue()
    }

    private func persistProcessingQueue() {
        do {
            try store.saveProcessingQueue(processingQueue)
        } catch {
            // The queue still runs from memory; only resuming after a quit
            // is affected, and the audio itself is already on disk.
        }
    }

    // Progress ticks change the published queue but aren't worth a disk
    // write; state changes are.
    private func setJobState(_ id: UUID, _ state: ProcessingJob.State) {
        let wasSameKind: Bool = {
            switch (processingQueue.job(id)?.state, state) {
            case (.transcribing?, .transcribing): return true
            default: return false
            }
        }()
        processingQueue.setState(id, state)
        if !wasSameKind { persistProcessingQueue() }
    }

    // One job at a time: each one already sends several chunk requests in
    // parallel, and running meetings concurrently would only compete for
    // the same rate limit.
    private func runProcessingQueue() {
        guard processingWorker == nil else { return }
        processingWorker = Task { [weak self] in
            while let self, let job = self.processingQueue.nextQueued {
                await self.process(job)
            }
            self?.processingWorker = nil
        }
    }

    private func process(_ job: ProcessingJob) async {
        setJobState(job.id, job.audioURL == nil ? .analyzing : .transcribing(progress: 0))
        do {
            let record = try await runPipeline(for: job)
            processingQueue.remove(job.id)
            persistProcessingQueue()
            reloadTranscripts()
            markNew(record.id)
            // The analysis may have filed the note into a folder; announce
            // the record as it now sits on disk.
            notices.send(.finished(transcripts.first { $0.id == record.id } ?? record))
        } catch {
            let failure = MeetingFailure(error)
            setJobState(job.id, .failed(message: failure.message))
            notices.send(.unfinished(job, failure: failure))
        }
    }

    // The full pipeline for one job: transcribe (Me/Them tracks when both
    // exist), save the raw note immediately, then analyze, retitle, file into
    // a folder. Analysis failures degrade the note, never lose it.
    private func runPipeline(for job: ProcessingJob) async throws -> TranscriptRecord {
        switch job.source {
        case let .transcript(title, text):
            let note = MeetingNote(
                id: UUID(),
                title: title,
                sourceApplication: job.session.candidate.appName,
                startedAt: job.session.startedAt,
                duration: 0,
                cost: nil,
                audioFilename: nil,
                analysisMarkdown: nil,
                transcriptMarkdown: text,
                transcriptFilename: nil
            )
            return try await finalize(note: note, calendarEvent: nil, apiKey: await KeychainStore.loadAPIKeyInBackground(), jobID: job.id)

        case let .recording(artifacts):
            guard let apiKey = await KeychainStore.loadAPIKeyInBackground(), !apiKey.isEmpty else {
                throw ProcessingError.missingAPIKey
            }
            let (transcriptMarkdown, transcriptionCost) = try await transcribe(artifacts, apiKey: apiKey, jobID: job.id)

            let duration = try await AVURLAsset(url: artifacts.combinedURL).load(.duration).seconds
            guard duration.isFinite, duration > 0 else {
                throw RecordingError.exportFailed("The audio file is empty or unreadable.")
            }

            // The event the user saw while recording stays; without one, the
            // calendar is asked again now that the length is known. Imported
            // files carry transfer dates, not meeting times, so calendar
            // matching would confidently mistitle them.
            let candidate = job.session.candidate
            let calendarEvent = job.isImport || !settings.calendarBackup
                ? nil
                : candidate.event ?? calendarMonitor.eventMatching(
                    start: job.session.startedAt,
                    end: job.session.startedAt.addingTimeInterval(duration)
                )
            let keepsAudio = settings.keepRecordings
            let note = MeetingNote(
                id: UUID(),
                title: calendarEvent?.title ?? candidate.name,
                sourceApplication: candidate.appName,
                startedAt: job.session.startedAt,
                duration: duration,
                cost: transcriptionCost,
                audioFilename: keepsAudio ? artifacts.combinedURL.lastPathComponent : nil,
                analysisMarkdown: nil,
                transcriptMarkdown: transcriptMarkdown,
                transcriptFilename: nil
            )
            let record = try await finalize(note: note, calendarEvent: calendarEvent, apiKey: apiKey, jobID: job.id)

            if !keepsAudio {
                try? FileManager.default.removeItem(at: artifacts.combinedURL)
            }
            for trackURL in artifacts.trackURLs {
                try? FileManager.default.removeItem(at: trackURL)
            }
            return record
        }
    }

    // Shared tail for recordings and imports: save the raw note first, then
    // analyze, retitle, and file. Analysis failures degrade the note, never
    // lose it.
    private func finalize(
        note: MeetingNote,
        calendarEvent: MatchedCalendarEvent?,
        apiKey: String?,
        jobID: UUID
    ) async throws -> TranscriptRecord {
        var note = note
        note.attendees = calendarEvent?.attendees ?? []
        var record = try store.save(note, folder: nil)
        note.transcriptFilename = record.markdownURL
            .deletingPathExtension().lastPathComponent + TranscriptStore.transcriptSuffix
        processingQueue.update(jobID) { $0.transcriptSaved = true }
        persistProcessingQueue()
        reloadTranscripts()

        if settings.analysisEnabled, let apiKey, !apiKey.isEmpty {
            setJobState(jobID, .analyzing)
            do {
                let context = AnalysisContext(
                    fallbackTitle: note.title,
                    sourceApplication: note.sourceApplication,
                    startedAt: note.startedAt,
                    duration: note.duration,
                    calendarEvent: calendarEvent,
                    existingFolders: store.folders()
                )
                let (outcome, analysisCost) = try await analysisClient.analyze(
                    transcript: note.transcriptMarkdown,
                    context: context,
                    apiKey: apiKey,
                    model: settings.analysisModel,
                    instructions: settings.analysisPrompt
                )
                if calendarEvent == nil, let title = outcome.title {
                    note.title = title
                }
                note.analysisMarkdown = outcome.analysisMarkdown
                if note.cost != nil || analysisCost != nil {
                    note.cost = (note.cost ?? 0) + (analysisCost ?? 0)
                }
                record = try store.update(record, with: note)
                if let folder = outcome.suggestedFolder {
                    _ = try? store.move(record, toFolder: folder)
                }
            } catch {
                note.analysisMarkdown = AnalysisPlaceholder.unavailable(MeetingFailure(error).message)
                record = (try? store.update(record, with: note)) ?? record
            }
        } else if settings.analysisEnabled {
            note.analysisMarkdown = AnalysisPlaceholder.skipped
            record = (try? store.update(record, with: note)) ?? record
        }
        return record
    }

    private func transcribe(
        _ artifacts: RecordingArtifacts,
        apiKey: String,
        jobID: UUID
    ) async throws -> (markdown: String, cost: Double?) {
        let progressHandler: @MainActor @Sendable (Double) -> Void = { [weak self] progress in
            self?.setJobState(jobID, .transcribing(progress: progress))
        }

        if let microphoneURL = artifacts.microphoneURL,
           let systemURL = artifacts.systemURL,
           FileManager.default.fileExists(atPath: microphoneURL.path),
           FileManager.default.fileExists(atPath: systemURL.path) {
            let dual = try await transcriptionClient.transcribeDualTrack(
                microphoneURL: microphoneURL,
                systemURL: systemURL,
                apiKey: apiKey,
                model: settings.transcriptionModel,
                language: settings.transcriptionLanguage,
                progress: progressHandler
            )
            if !dual.isEmpty {
                return (TrackTranscriptBuilder.markdown(me: dual.me, them: dual.them), dual.cost)
            }
        }

        let single = try await transcriptionClient.transcribe(
            fileURL: artifacts.combinedURL,
            apiKey: apiKey,
            model: settings.transcriptionModel,
            language: settings.transcriptionLanguage,
            progress: progressHandler
        )
        return (single.text, single.cost)
    }

    func refreshPermissionState() {
        hasAPIKey = KeychainStore.hasAPIKey()
        let microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        microphoneAuthorized = microphoneStatus == .authorized
        microphoneAccessState = switch microphoneStatus {
        case .authorized: .allowed
        case .notDetermined: .notAsked
        default: .denied
        }
        screenAuthorized = CGPreflightScreenCaptureAccess()
        // macOS reports screen capture only as allowed or not; once the app
        // has asked, the system prompt won't show again.
        screenAccessState = screenAuthorized
            ? .allowed
            : (UserDefaults.standard.bool(forKey: Self.askedForScreenKey) ? .denied : .notAsked)
        let calendarStatus = EKEventStore.authorizationStatus(for: .event)
        calendarAuthorized = calendarStatus == .fullAccess
        calendarAccessState = switch calendarStatus {
        case .fullAccess: .allowed
        case .notDetermined: .notAsked
        default: .denied
        }
        if settings.calendarBackup, calendarAuthorized {
            calendarMonitor.start()
        } else {
            calendarMonitor.stop()
        }
        Task { await refreshNotificationAccess() }
    }

    private func openPrivacySettings(pane: String) {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?\(pane)"
        ) else { return }
        NSWorkspace.shared.open(url)
    }
}
