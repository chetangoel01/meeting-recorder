import AppKit
import AVFoundation
import Combine
import EventKit
import Foundation
import ServiceManagement
import UserNotifications

// The windows the app can open by itself. The menu bar has no window.
enum AppWindow: String, Sendable {
    case library = "transcripts"
    case welcome
    case settings
}

enum SettingsTab: Hashable, Sendable {
    case general
    case recording
    case transcription
    case notes
}

// Something that went wrong in the library window.
struct LibraryAlert: Equatable, Sendable {
    let title: String
    let message: String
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
    // What the running recording hears, and what keeps it from more.
    @Published private(set) var captureStatus = CaptureStatus()
    // The call being recorded is over, and the recording asks to stop.
    @Published private(set) var callHasEnded = false
    // A call that started while something else was going on. It is offered
    // beside a recording, and asked about once nothing is in the way.
    @Published private(set) var otherCall: MeetingCandidate?
    @Published private(set) var hasAPIKey = false
    @Published private(set) var microphoneAccess = AccessState.notAsked
    // macOS never says whether the app may record what others play. It takes
    // listening to find out, so what was found last is kept.
    @Published private(set) var systemAudioAccess = AccessState(
        rawValue: UserDefaults.standard.string(forKey: AppModel.systemAudioAccessKey) ?? ""
    ) ?? .notAsked {
        didSet { UserDefaults.standard.set(systemAudioAccess.rawValue, forKey: Self.systemAudioAccessKey) }
    }
    private static let systemAudioAccessKey = "systemAudioAccess"
    @Published private(set) var calendarAccess = AccessState.notAsked
    @Published private(set) var notificationAccess = AccessState.notAsked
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
    // A window to open from outside a view: from a notification, the menu,
    // the overlay, or at launch. Only views can open windows, so the menu bar
    // label does it, the one view that is always there.
    @Published var requestedWindow: AppWindow?
    // What to show in it. Each window takes its own request when it's there.
    @Published var requestedMeeting: UUID?
    @Published var requestedSettings: SettingsTab?
    @Published var openWindows: Set<AppWindow> = []
    // Finished since the user last looked at them.
    @Published private(set) var newMeetings: Set<UUID> = []
    @Published var libraryAlert: LibraryAlert?
    // What macOS says about the login item. It can be switched off in System
    // Settings, too.
    @Published private(set) var opensAtLogin = false
    // The meeting the user is reading at this moment. What happens to it
    // needs no notification.
    var meetingInFront: UUID? {
        didSet {
            guard let meetingInFront, meetingInFront != oldValue else { return }
            markSeen(meetingInFront)
        }
    }

    // Meetings waiting for or going through transcription and analysis.
    // Persisted, so a relaunch resumes them and failures keep their Retry.
    @Published private(set) var processingQueue = ProcessingQueue()
    // Finished meetings whose notes are being written once more.
    @Published private(set) var rewritingNotes: Set<UUID> = []
    // OpenRouter's model list and prices, for the Settings pickers.
    let modelCatalog = ModelCatalog()
    // What the user types while a meeting is recorded.
    let notebook = LiveNotebook()

    var processingJobs: [ProcessingJob] { processingQueue.jobs }

    var sides: CallSides {
        CallSides(
            microphone: MicrophoneState(included: microphoneIncluded, problem: captureStatus.microphone),
            callAudio: CallAudioState(included: systemAudioIncluded, problem: captureStatus.callAudio)
        )
    }

    // What the overlay or the Live Activity has to show right now.
    var liveMoment: LiveMoment? {
        LiveMoment(
            phase: phase,
            sides: sides,
            callEnded: callHasEnded,
            next: nextStep
        )
    }

    // The moment after each change to it. It arrives once the change is
    // complete, so whatever reads the model then agrees with it.
    var liveMoments: AnyPublisher<LiveMoment?, Never> {
        Publishers.CombineLatest4($phase, $captureStatus, $microphoneIncluded, $callHasEnded)
            .combineLatest($systemAudioIncluded)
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

    // Where a recording goes once it's saved, or why it goes nowhere.
    var nextStep: String {
        guard hasAPIKey else { return "Not signed in" }
        return settings.analysisEnabled ? "Writing notes…" : "Transcribing…"
    }

    // Everything a meeting needs, from the first word to its notes. Someone
    // who refused the microphone has decided, so that alone isn't missing.
    var isSetUp: Bool { canRecord && hasAPIKey }

    // Everyone else can be recorded, and the user was asked about themselves.
    var canRecord: Bool { systemAudioAccess == .allowed && microphoneAccess != .notAsked }

    // Something only the user can fix.
    var needsAttention: Bool { !processingQueue.failed.isEmpty || !isSetUp }

    // A new recording can start: nothing is being asked, captured or saved.
    var canStartRecording: Bool { phase.isAvailable }

    var libraryIsOpen: Bool { openWindows.contains(.library) }

    let settings: AppSettings
    let account: OpenRouterAccount

    // Its notes can move to iCloud Drive and back.
    var store: TranscriptStore
    let cloud = CloudLibrary()
    // Nothing writes notes while they move.
    @Published var isMovingNotes = false
    @Published var cloudProblem: String?
    private let recorder: MeetingAudioRecorder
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
    private var systemAudioCheck: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []
    private var appInFront: String?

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
        settings: AppSettings = AppSettings(),
        account: OpenRouterAccount = OpenRouterAccount()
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
        self.account = account
        recorder = MeetingAudioRecorder(store: self.store)
    }

    func start() {
        guard !started else { return }
        started = true

        openCloudLibrary()
        try? store.prepareDirectories()
        reloadTranscripts()
        // Meetings deleted in Finder since then aren't news either. One that
        // is still on its way from iCloud isn't gone.
        newMeetings = settings.syncsNotes
            ? settings.newMeetings
            : settings.newMeetings.intersection(transcripts.map(\.id))
        refreshAccess()
        // The sound is lost for good. Stopping keeps what there is until then
        // and says that it's only a part.
        recorder.failureHandler = { [weak self] _ in self?.stopRecording() }
        recorder.statusHandler = { [weak self] status in
            guard let self else { return }
            let before = sides
            captureStatus = status
            // What went missing has to be seen once.
            if sides.hasNewProblem(since: before) { notchCollapsed = false }
            if let hearsCall = status.hearsCall { systemAudioAccess = hearsCall ? .allowed : .denied }
        }
        settings.$microphoneID
            .dropFirst()
            .sink { [weak self] id in self?.recorder.selectMicrophone(id) }
            .store(in: &cancellables)
        processingQueue = store.loadProcessingQueue().resumed { id in
            settings.syncsNotes || transcripts.contains { $0.id == id }
        }
        persistProcessingQueue()
        recoverOrphanedRecordings()
        runProcessingQueue()
        activityMonitor.start()
        account.keyChanged = { [weak self] isAccepted in self?.keyDidChange(isAccepted: isAccepted) }
        // Set up in an earlier version, so there is nothing to welcome to.
        if isSetUp { settings.hasSeenWelcome = true }
        // Access is given and taken away in System Settings, which doesn't
        // tell. The user is about to come back from there.
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didActivateApplicationNotification)
            .map { ($0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier }
            .sink { [weak self] app in
                guard let self else { return }
                let leftSettings = appInFront == "com.apple.systempreferences"
                appInFront = app
                if !isSetUp { refreshAccess() }
                if leftSettings, systemAudioAccess == .denied { checkSystemAudio() }
            }
            .store(in: &cancellables)
        runCaptureHarnessIfRequested()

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
        guard candidate.event == nil, settings.usesCalendar,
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
        finishCapture(session: session)
    }

    // The call is over, but the meeting isn't.
    func keepRecording() {
        callEnd.keepRecording()
        callHasEnded = false
    }

    func stopAndRecordOtherCall() {
        guard case let .recording(session) = phase, let call = otherCall else { return }
        otherCall = nil
        finishCapture(session: session, thenRecord: call)
    }

    private func startRecording(_ candidate: MeetingCandidate) {
        expiry?.cancel()
        microphoneIncluded = true
        systemAudioIncluded = true
        captureStatus = CaptureStatus()
        if otherCall?.id == candidate.id { otherCall = nil }
        phase = .preparing(candidate)
        activityMonitor.setRecording(true)
        Task {
            // Pressing Record is the best moment to be asked, for someone who
            // hasn't been yet.
            if microphoneAccess == .notAsked { await requestMicrophoneAccess() }
            do {
                let start = try await recorder.start(candidate: candidate, microphoneID: settings.microphoneID)
                notebook.directory = recorder.activeWorkDirectory
                phase = .recording(RecordingSession(candidate: candidate, startedAt: start))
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
    private func finishCapture(session: RecordingSession, thenRecord next: MeetingCandidate? = nil) {
        callWatch?.cancel()
        callHasEnded = false
        phase = .saving(session)

        Task {
            let expectedDuration = Date().timeIntervalSince(session.startedAt)
            // With a line that wasn't finished when it stopped.
            let ownNotes = notebook.finish()
            do {
                let artifacts = try await recorder.stop(expectedDuration: expectedDuration)
                var job = ProcessingJob(session: session, source: .recording(artifacts))
                job.ownNotes = ownNotes
                enqueue(job)
                notebook.clear()
                phase = .saved(session)
                expire(after: .seconds(3))
            } catch {
                // Audio that was finalized but failed a check (a short file,
                // an interrupted capture) is kept as an unfinished meeting,
                // so the user decides whether part of a recording is worth
                // transcribing. When nothing usable was produced there is
                // nothing to keep.
                if let artifacts = recorder.lastArtifacts {
                    addUnfinished(session, artifacts, ownNotes: ownNotes, failure: MeetingFailure(error))
                    notebook.clear()
                    phase = .idle
                } else {
                    notebook.keepUnlessRecoverable()
                    let problem = CaptureProblem(stopError: error)
                    // A call that waited takes the screen at once, so then a
                    // notification says it.
                    if next == nil, otherCall == nil { show(problem) } else { notices.send(.cannotRecord(problem)) }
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

    private func addUnfinished(
        _ session: RecordingSession,
        _ artifacts: RecordingArtifacts,
        ownNotes: String?,
        failure: MeetingFailure
    ) {
        var job = ProcessingJob(
            session: session,
            source: .recording(artifacts),
            state: .failed(message: failure.message)
        )
        job.ownNotes = ownNotes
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
            // Nothing has been recorded yet, and macOS may be asking whether
            // it may be.
            if case .preparing = phase { return }
            stopRecording()
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    // Headless capture harness for debug builds:
    //   --start-recording                 start a manual recording after launch
    //   --stop-after <seconds>            stop it (runs the normal pipeline)
    //   --simulate-interruption-at <sec>  make both sides reconnect mid-recording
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
                    recorder.simulateInterruption()
                }
            }
            if let after = seconds(after: "--stop-after") {
                try? await Task.sleep(for: .seconds(after))
                stopRecording()
            }
        }
#endif
    }

    // How loud it was since the last look, from 0 to 1.
    func takeSoundLevel() -> Float {
#if DEBUG
        // A state that is only shown has no sound of its own.
        if !recorder.isRecording { return abs(sin(Float(Date.now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1_000)) * 2.3)) * 0.8 }
#endif
        return SoundLevel.fraction(ofDecibels: 20 * log10(max(recorder.takeShownLevel(), 1e-5)))
    }

    func typeNote(_ text: String) {
        guard case let .recording(session) = phase else { return }
        notebook.notes.type(text, at: Date.now.timeIntervalSince(session.startedAt))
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

    // MARK: - Windows

    func openSettings(_ tab: SettingsTab? = nil) {
        requestedSettings = tab
        requestedWindow = .settings
    }

    func openLibrary(selecting meeting: UUID? = nil) {
        requestedMeeting = meeting
        requestedWindow = .library
    }

    // What opening the app shows: its library, or how to get started.
    func openFirstWindow() {
        if settings.hasSeenWelcome { openLibrary() } else { requestedWindow = .welcome }
    }

    func finishWelcome(opensAtLogin: Bool) {
        settings.hasSeenWelcome = true
        setOpensAtLogin(opensAtLogin)
        openLibrary()
    }

    // MARK: - Notifications

    func requestNotificationAccess() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        await refreshNotificationAccess()
    }

    func refreshNotificationAccess() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationAccess = switch settings.authorizationStatus {
        case .authorized, .provisional: .allowed
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    // A click on a notification.
    func open(_ target: SystemNotice.Target) {
        switch target {
        case let .meeting(id): openLibrary(selecting: id)
        case .library: openLibrary()
        }
    }

    // A button on a notification. It may be pressed long after the
    // notification arrived, so it acts on the meeting as it is by then.
    func perform(_ action: SystemNotice.Action, on target: SystemNotice.Target?) {
        let meeting: UUID? = if case let .meeting(id) = target { id } else { nil }
        let record = transcripts.first { $0.id == meeting }
        switch action {
        case .record: recordPromptedMeeting()
        case .dontRecord: dismissPrompt()
        case .stop: stopRecording()
        case .keepRecording: keepRecording()
        case .copyNotes: record.map(copyNotes)
        case .copyTranscript: record.map(copyTranscript)
        case .tryAgain, .transcribeAnyway:
            if let meeting, processingQueue.job(meeting) != nil {
                retryJob(meeting)
            } else if let record {
                rewriteNotes(for: record)
            }
        case let .fix(fix): self.fix(fix, forNotes: record != nil)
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
        case .toggleCallAudio: toggleSystemAudioIncluded()
        case .allowSystemAudio: fix(.allowSystemAudio)
        case .dismiss: dismissStatus()
        }
    }

    func expandNotch() {
        notchCollapsed = false
    }

    // MARK: - Fixes

    // Opens the place where the user puts something right. The transcript and
    // the notes each have a model of their own.
    func fix(_ fix: MeetingFailure.Fix, forNotes: Bool = false) {
        switch fix {
        case .signIn, .updateAPIKey:
            openSettings(.transcription)
        case .chooseModel:
            openSettings(forNotes ? .notes : .transcription)
        case .addCredits:
            NSWorkspace.shared.open(AppLinks.credits)
        case .changeKeyLimit:
            NSWorkspace.shared.open(AppLinks.keys)
        case .allowSystemAudio:
            if case .cannotRecord = phase { dismissStatus() }
            requestSystemAudioAccess()
        case .allowMicrophone:
            if microphoneAccess == .notAsked {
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

    // An unfinished meeting is its recording, so that is what goes to the
    // Trash.
    func trashUnfinished(_ job: ProcessingJob) {
        guard processingQueue.canRemove(job.id) else { return }
        do {
            for url in job.audioURLs where FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }
        } catch {
            libraryAlert = LibraryAlert(
                title: "“\(job.title)” couldn’t be moved to the Trash",
                message: error.localizedDescription
            )
            return
        }
        remove(job)
    }

    // For a recording that needs no transcript. Nothing in the app leads to it
    // any more, so Finder shows where it is. Importing it brings it back.
    func removeKeepingAudio(_ job: ProcessingJob) {
        guard processingQueue.canRemove(job.id) else { return }
        remove(job)
        let audio = job.audioURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
        if !audio.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(audio) }
    }

    private func remove(_ job: ProcessingJob) {
        processingQueue.remove(job.id)
        settledNotices.send(.meeting(job.id))
        persistProcessingQueue()
    }

    // A key that works is all that some meetings were waiting for.
    private func keyDidChange(isAccepted: Bool) {
        refreshAccess()
        guard isAccepted else { return }
        retryJobs(processingQueue.failed.filter { $0.failure?.isAboutTheKey == true }.map(\.id))
    }

    // MARK: - Access

    // Reads what macOS allows at the moment. None of this asks the user.
    func refreshAccess() {
        hasAPIKey = account.hasKey
        opensAtLogin = SMAppService.mainApp.status == .enabled
        microphoneAccess = switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .allowed
        case .notDetermined: .notAsked
        default: .denied
        }
        calendarAccess = switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .allowed
        // Adding events was allowed, but not reading them.
        case .notDetermined, .writeOnly: .notAsked
        default: .denied
        }
        if settings.usesCalendar, calendarAccess == .allowed {
            calendarMonitor.start()
        } else {
            calendarMonitor.stop()
        }
        Task { await refreshNotificationAccess() }
    }

    func requestMicrophoneAccess() async {
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        refreshAccess()
    }

    // macOS asks the first time the app listens. After a refusal, only System
    // Settings can allow it.
    func requestSystemAudioAccess() {
        if systemAudioAccess == .denied {
            openPrivacySettings(for: .systemAudio)
        } else {
            checkSystemAudio()
        }
    }

    // A recording finds out by itself, and only has to do it now.
    private func checkSystemAudio() {
        guard !isCapturing else {
            recorder.testCall()
            return
        }
        guard systemAudioCheck == nil else { return }
        systemAudioCheck = Task {
            if let isAllowed = await SystemAudioCheck.isAllowed() {
                systemAudioAccess = isAllowed ? .allowed : .denied
            }
            systemAudioCheck = nil
        }
    }

    // On, but macOS doesn't let the app see any events. Someone who was never
    // asked hasn't switched it on yet.
    var calendarIsRefused: Bool { settings.usesCalendar && calendarAccess == .denied }
    var usesCalendar: Bool { settings.usesCalendar && calendarAccess != .notAsked }

    // Off means off: the calendar isn't read at all.
    func setUsesCalendar(_ isOn: Bool) {
        settings.usesCalendar = isOn
        Task {
            if isOn, calendarAccess == .notAsked, await !calendarMonitor.requestAccess() {
                // Refusing here is an answer, not something to put right.
                settings.usesCalendar = false
            }
            refreshAccess()
        }
    }

    enum PrivacyPane: String {
        case microphone = "Privacy_Microphone"
        // Its lower list, System Audio Recording Only.
        case systemAudio = "Privacy_ScreenCapture"
        case calendars = "Privacy_Calendars"
    }

    func openPrivacySettings(for pane: PrivacyPane) {
        open(settingsPane: "com.apple.preference.security?\(pane.rawValue)")
    }

    func openNotificationSettings() {
        open(settingsPane: "com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")")
    }

    private func open(settingsPane: String) {
        guard let url = URL(string: "x-apple.systempreferences:\(settingsPane)") else { return }
        NSWorkspace.shared.open(url)
    }

    func setOpensAtLogin(_ isOn: Bool) {
        let loginItem = SMAppService.mainApp
        // When it fails, the switch goes back to what macOS says.
        if isOn {
            try? loginItem.register()
        } else {
            try? loginItem.unregister()
        }
        // Switched off in System Settings before, it's only switched on there.
        if isOn, loginItem.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        opensAtLogin = loginItem.status == .enabled
    }

    // MARK: - Library

    func reloadTranscripts() {
        transcripts = store.loadTranscripts()
        folders = store.folders()
    }

    // One meeting changed. Reading them all again would take longer than a
    // click on a check box should.
    func replace(_ record: TranscriptRecord) {
        guard let index = transcripts.firstIndex(where: { $0.id == record.id }) else { return }
        transcripts[index] = record
    }

    func isWritingNotes(for id: UUID) -> Bool {
        rewritingNotes.contains(id) || processingQueue.job(id)?.state == .analyzing
    }

    // The user has this meeting in front of them, so it's no longer news.
    func markSeen(_ id: UUID) {
        settledNotices.send(.meeting(id))
        guard newMeetings.remove(id) != nil else { return }
        settings.newMeetings = newMeetings
    }

    // Says that there is something new to read in a meeting.
    private func announce(_ id: UUID) {
        guard meetingInFront != id, let record = transcripts.first(where: { $0.id == id }) else { return }
        newMeetings.insert(id)
        settings.newMeetings = newMeetings
        notices.send(.finished(record))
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
                // Recovering takes the directory away.
                let ownNotes = LiveNotebook.text(in: directory)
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
                    var job = ProcessingJob(session: session, source: .recording(recovered.artifacts))
                    job.ownNotes = ownNotes
                    enqueue(job)
                } catch {
                    notices.send(.notRecovered)
                }
            }
        }
    }

    // MARK: - Background processing

    func enqueue(_ job: ProcessingJob) {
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
    func runProcessingQueue() {
        guard processingWorker == nil, !isMovingNotes else { return }
        processingWorker = Task { [weak self] in
            while let self, let job = self.processingQueue.nextQueued {
                await self.process(job)
            }
            self?.processingWorker = nil
        }
    }

    private func process(_ job: ProcessingJob) async {
        setJobState(job.id, job.transcriptSaved || job.audioURL == nil ? .analyzing : .transcribing(progress: 0))
        do {
            try await runPipeline(for: job)
            processingQueue.remove(job.id)
            persistProcessingQueue()
            reloadTranscripts()
            announce(job.id)
        } catch {
            let failure = MeetingFailure(error)
            setJobState(job.id, .failed(message: failure.message))
            if meetingInFront != job.id { notices.send(.unfinished(job, failure: failure)) }
        }
    }

    // The full pipeline for one meeting: transcribe it, save the transcript
    // right away, then write the notes, name the meeting and file it. A
    // meeting whose notes fail still has its transcript.
    private func runPipeline(for job: ProcessingJob) async throws {
        let apiKey = await KeychainStore.loadAPIKeyInBackground()
        var event = job.session.candidate.event
        if !job.transcriptSaved {
            let (note, matched) = try await transcribedNote(for: job, apiKey: apiKey)
            event = matched
            _ = try store.save(note, folder: nil)
            processingQueue.update(job.id) { $0.transcriptSaved = true }
            persistProcessingQueue()
            reloadTranscripts()
        }
        if settings.analysisEnabled { await writeFirstNotes(for: job, event: event, apiKey: apiKey) }

        guard case let .recording(artifacts) = job.source else { return }
        let keepsAudio = transcripts.first { $0.id == job.id }?.audioURL != nil
        for url in keepsAudio ? artifacts.trackURLs : job.audioURLs {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // A meeting with its transcript, and the calendar event it belongs to.
    private func transcribedNote(
        for job: ProcessingJob,
        apiKey: String?
    ) async throws -> (MeetingNote, MatchedCalendarEvent?) {
        let candidate = job.session.candidate
        switch job.source {
        case let .transcript(title, text):
            let note = MeetingNote(
                id: job.id,
                title: title,
                sourceApplication: candidate.appName,
                startedAt: job.session.startedAt,
                duration: 0,
                cost: nil,
                audioFilename: nil,
                analysisMarkdown: nil,
                transcriptMarkdown: text,
                transcriptFilename: nil
            )
            return (note, nil)

        case let .recording(artifacts):
            guard let apiKey, !apiKey.isEmpty else { throw ProcessingError.missingAPIKey }
            let (transcriptMarkdown, cost) = try await transcribe(artifacts, apiKey: apiKey, jobID: job.id)

            let duration = try await AVURLAsset(url: artifacts.combinedURL).load(.duration).seconds
            guard duration.isFinite, duration > 0 else {
                throw RecordingError.exportFailed("The audio file is empty or unreadable.")
            }

            // The event the user saw while recording stays; without one, the
            // calendar is asked again now that the length is known. Imported
            // files carry transfer dates, not meeting times, so calendar
            // matching would confidently mistitle them.
            let event = job.isImport || !settings.usesCalendar
                ? nil
                : candidate.event ?? calendarMonitor.eventMatching(
                    start: job.session.startedAt,
                    end: job.session.startedAt.addingTimeInterval(duration)
                )
            let note = MeetingNote(
                id: job.id,
                title: event?.title ?? candidate.name,
                sourceApplication: candidate.appName,
                startedAt: job.session.startedAt,
                duration: duration,
                cost: cost,
                audioFilename: settings.keepRecordings ? artifacts.combinedURL.lastPathComponent : nil,
                analysisMarkdown: nil,
                transcriptMarkdown: transcriptMarkdown,
                transcriptFilename: nil,
                attendees: event?.attendees ?? [],
                ownNotes: job.ownNotes
            )
            return (note, event)
        }
    }

    // MARK: - Notes

    // The first notes also name the meeting, unless the calendar did, and
    // pick its folder.
    private func writeFirstNotes(for job: ProcessingJob, event: MatchedCalendarEvent?, apiKey: String?) async {
        guard let record = transcripts.first(where: { $0.id == job.id }), let note = store.note(for: record) else { return }
        guard let apiKey, !apiKey.isEmpty else {
            _ = try? addNotes(AnalysisPlaceholder.skipped, to: job.id)
            return
        }
        setJobState(job.id, .analyzing)
        do {
            let (outcome, cost) = try await writtenNotes(for: note, event: event, apiKey: apiKey)
            // One that was interrupted here may have its name already.
            let isNamed = event != nil || note.title != job.session.name
            let updated = try addNotes(
                outcome.analysisMarkdown,
                cost: cost,
                title: isNamed ? nil : outcome.title,
                to: job.id
            )
            if let folder = outcome.suggestedFolder { _ = try? store.move(updated, toFolder: folder) }
        } catch {
            _ = try? addNotes(AnalysisPlaceholder.unavailable(MeetingFailure(error).message), to: job.id)
        }
    }

    // Writes the notes of a finished meeting once more, with the prompt and
    // model as they are now. Its name and folder stay: the user may have
    // changed them.
    func rewriteNotes(for record: TranscriptRecord) {
        guard !isMovingNotes, !isWritingNotes(for: record.id) else { return }
        rewritingNotes.insert(record.id)
        settledNotices.send(.meeting(record.id))
        Task {
            defer { rewritingNotes.remove(record.id) }
            do {
                guard let apiKey = await KeychainStore.loadAPIKeyInBackground(), !apiKey.isEmpty else {
                    throw ProcessingError.missingAPIKey
                }
                guard let note = store.note(for: record), !note.transcriptMarkdown.isEmpty else {
                    throw ProcessingError.unreadableTranscript
                }
                let (outcome, cost) = try await writtenNotes(for: note, event: nil, apiKey: apiKey)
                _ = try addNotes(outcome.analysisMarkdown, cost: cost, to: record.id)
            } catch {
                let failure = MeetingFailure(error)
                // Notes that are there already are better than none.
                if record.notesState == .written {
                    libraryAlert = LibraryAlert(title: "The notes couldn’t be written again", message: failure.reason + ".")
                    return
                }
                _ = try? addNotes(AnalysisPlaceholder.unavailable(failure.message), to: record.id)
            }
            reloadTranscripts()
            announce(record.id)
        }
    }

    private func writtenNotes(
        for note: MeetingNote,
        event: MatchedCalendarEvent?,
        apiKey: String
    ) async throws -> (outcome: AnalysisOutcome, cost: Double?) {
        let known = note.attendees.isEmpty
            ? nil
            : MatchedCalendarEvent(title: note.title, attendees: note.attendees, calendarName: nil)
        let context = AnalysisContext(
            fallbackTitle: note.title,
            sourceApplication: note.sourceApplication,
            startedAt: note.startedAt,
            duration: note.duration,
            calendarEvent: event ?? known,
            existingFolders: store.folders(),
            ownNotes: note.ownNotes
        )
        return try await analysisClient.analyze(
            transcript: note.transcriptMarkdown,
            context: context,
            apiKey: apiKey,
            model: settings.analysisModel,
            instructions: settings.analysisPrompt
        )
    }

    // Reads the meeting's file again first: it may have been renamed or moved
    // while the notes were being written.
    private func addNotes(
        _ markdown: String,
        cost: Double? = nil,
        title: String? = nil,
        to id: UUID
    ) throws -> TranscriptRecord {
        guard let record = transcripts.first(where: { $0.id == id }), var note = store.note(for: record) else {
            throw CocoaError(.fileNoSuchFile)
        }
        note.analysisMarkdown = markdown
        if let title { note.title = title }
        if let cost { note.cost = (note.cost ?? 0) + cost }
        return try store.update(record, with: note)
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
}
