import AppKit
import AVFoundation
import CoreGraphics
import EventKit
import Foundation
import ServiceManagement
import UniformTypeIdentifiers

enum ProcessingError: LocalizedError {
    case missingAPIKey

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Add your OpenRouter API key in Settings to transcribe. The audio has been kept."
        }
    }
}

enum NoteTab: String {
    case notes = "Notes"
    case transcript = "Transcript"
}

struct ProcessingStatus: Equatable {
    let title: String
    let detail: String
    let progress: Double?
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published private(set) var phase: RecorderPhase = .idle {
        didSet {
            guard oldValue != phase else { return }
            switch (oldValue, phase) {
            case (_, .idle):
                notchCollapsed = false
            case (.prompt, .prompt),
                 (.recording, .recording),
                 (.completed, .completed),
                 (.failed, .failed):
                break
            case (_, .prompt), (_, .recording), (_, .completed), (_, .failed):
                notchCollapsed = false
            default:
                break
            }
        }
    }
    @Published private(set) var transcripts: [TranscriptRecord] = []
    @Published private(set) var folders: [String] = []
    // Degraded-capture notice shown while recording (mic missing, reconnecting).
    @Published private(set) var recordingWarning: String?
    @Published private(set) var hasAPIKey = false
    @Published private(set) var microphoneAuthorized = false
    @Published private(set) var screenAuthorized = false
    @Published private(set) var calendarAuthorized = false
    @Published private(set) var microphoneAccessState: AccessState = .notAsked
    @Published private(set) var screenAccessState: AccessState = .notAsked
    @Published private(set) var calendarAccessState: AccessState = .notAsked
    @Published private(set) var microphoneIncluded = true
    @Published private(set) var systemAudioIncluded = true
    @Published private(set) var notchCollapsed = false
    // macOS 27.3+ with Live Activities allowed and the setting on: the
    // system Live Activity is how live controls appear.
    @Published var systemLiveActivityAvailable = false
    // The system Live Activity is handling the current phase, so the camera
    // overlay stays out of the way.
    @Published var liveActivityOwnsControls = false
    // Bumped when Settings should open on its own (first launch, missing
    // permissions). The menu bar label observes it and calls openSettings:
    // SwiftUI removed the showSettingsWindow: action route in macOS 14.
    @Published private(set) var settingsOpenRequest = 0
    // Bumped to open the Meeting Library from outside a view (a notification
    // action); requestedRecordID is the meeting to select there, if any.
    @Published private(set) var libraryOpenRequest = 0
    @Published private(set) var requestedRecordID: UUID?
    @Published private(set) var regeneratingNoteIDs: Set<UUID> = []
    @Published var libraryAlert: String?
    @Published var noteTab: NoteTab = .notes
    @Published private(set) var searchFocusToken = 0

    // Meetings waiting for or going through transcription and analysis.
    // Persisted, so a relaunch resumes them and failures keep their Retry.
    @Published private(set) var processingQueue = ProcessingQueue()
    // OpenRouter's model list and prices, for the Settings pickers.
    let modelCatalog = ModelCatalog()

    var processingJobs: [ProcessingJob] { processingQueue.jobs }

    // What the menu bar shows while something is in flight: the audio being
    // saved after Stop, otherwise the job currently running. Nil when idle.
    var processingStatus: ProcessingStatus? {
        if case .saving = phase {
            let title = currentSession?.candidate.appName ?? "Meeting"
            return ProcessingStatus(title: title, detail: "Saving audio…", progress: nil)
        }
        guard let job = processingQueue.running else { return nil }
        return Self.status(for: job)
    }

    static func status(for job: ProcessingJob) -> ProcessingStatus {
        switch job.state {
        case .queued:
            return ProcessingStatus(title: job.title, detail: "Waiting to transcribe", progress: nil)
        case let .transcribing(progress):
            return ProcessingStatus(
                title: job.title,
                detail: "Transcribing — \(Int(progress * 100))%",
                progress: progress
            )
        case .analyzing:
            return ProcessingStatus(title: job.title, detail: "Writing notes…", progress: nil)
        case let .failed(message):
            return ProcessingStatus(title: job.title, detail: message, progress: nil)
        }
    }

    // A new recording or import can start: nothing is being captured or
    // saved. Background processing doesn't count.
    var canStartWork: Bool { phase.isAvailable }

    let settings: AppSettings

    private let store: TranscriptStore
    private let recorder: ScreenAudioRecorder
    private let transcriptionClient: TranscriptionClient
    private let analysisClient: AnalysisClient
    // The capture being saved after Stop; nil once its job is queued.
    private var currentSession: RecordingSession?

    // Live microphone level while it is part of the recording; 0 otherwise.
    func microphoneLevel() -> Float {
        guard phase.isRecording, microphoneIncluded else { return 0 }
        return recorder.microphoneLevel
    }

    // The meeting being captured or saved, for the notch's status line.
    var capturingSourceName: String? { currentSession?.candidate.appName }
    private var pendingCandidate: MeetingCandidate?
    private var started = false
    private var processingWorker: Task<Void, Never>?
    // The failed job whose Retry the notch is showing, if any.
    private var notchFailedJobID: UUID?

    private lazy var activityMonitor = MeetingActivityMonitor(
        handler: { [weak self] candidate in
            Task { @MainActor in self?.offer(candidate) }
        },
        endedHandler: { [weak self] candidateID in
            Task { @MainActor in self?.activityEnded(candidateID: candidateID) }
        }
    )

    private lazy var calendarMonitor = CalendarMeetingMonitor { [weak self] candidate in
        self?.offer(candidate)
    }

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
        refreshPermissionState()
        recorder.failureHandler = { [weak self] error in
            self?.activeRecordingDidFail(error)
        }
        recorder.warningHandler = { [weak self] warning in
            self?.recordingWarning = warning?.message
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

        let isDemo = ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("--demo-") }
        if !isDemo,
           !hasAPIKey
            || !microphoneAuthorized
            || !screenAuthorized
            || (settings.calendarBackup && !calendarAuthorized)
        {
            settingsOpenRequest += 1
        }

#if DEBUG
        let demoCandidate = MeetingCandidate(
            id: "demo:arc",
            appName: "Google Meet in Arc",
            bundleIdentifier: "company.thebrowser.Browser",
            processIdentifier: nil,
            trigger: .browser
        )
        if ProcessInfo.processInfo.arguments.contains("--demo-recording") {
            phase = .recording(
                RecordingSession(candidate: demoCandidate, startedAt: .now.addingTimeInterval(-67))
            )
        } else if ProcessInfo.processInfo.arguments.contains("--demo-prompt") {
            phase = .prompt(demoCandidate)
        } else if let demoPhase = Self.demoPhase(candidate: demoCandidate, store: store) {
            phase = demoPhase
        }
#endif
    }

#if DEBUG
    // `--demo-phase <name>` pins the notch in one state so every state can be
    // inspected without a real call: preparing, saving, transcribing,
    // analyzing, completed or failed.
    private static func demoPhase(candidate: MeetingCandidate, store: TranscriptStore) -> RecorderPhase? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--demo-phase"),
              arguments.indices.contains(index + 1)
        else { return nil }
        switch arguments[index + 1] {
        case "preparing":
            return .preparing(candidate)
        case "saving":
            return .saving
        case "transcribing":
            return .transcribing(progress: 0.42)
        case "analyzing":
            return .analyzing
        case "completed":
            return .completed(TranscriptRecord(
                id: UUID(),
                title: "Weekly product sync",
                sourceApplication: candidate.appName,
                startedAt: .now.addingTimeInterval(-1_860),
                duration: 1_800,
                text: "",
                analysis: nil,
                cost: 0.03,
                attendees: [],
                markdownURL: store.rootURL.appendingPathComponent("demo.md"),
                audioURL: nil,
                folder: nil
            ))
        case "failed":
            return .failed(
                message: "OpenRouter returned 401. Check your API key in Settings.",
                audioURL: nil
            )
        default:
            return nil
        }
    }
#endif

    func offer(_ candidate: MeetingCandidate) {
        switch phase.offerAction(for: candidate, currentSession: currentSession) {
        case .present:
            phase = .prompt(candidate)
        case .ignore:
            return
        case .queue:
            if pendingCandidate?.id != candidate.id {
                pendingCandidate = candidate
            }
        }
    }

    // A meeting that was queued behind a busy pipeline and has since ended is
    // no longer worth a prompt: offering it after transcription finishes would
    // ask about a call that is already over.
    private func activityEnded(candidateID: String) {
        if pendingCandidate?.id == candidateID {
            pendingCandidate = nil
        }
    }

    func recordPromptedMeeting() {
        guard case let .prompt(candidate) = phase else { return }
        startRecording(candidate)
    }

    func startManualRecording() {
        guard phase.isAvailable else { return }
        startRecording(.manual)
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

    func dismissPrompt() {
        guard case let .prompt(candidate) = phase else { return }
        if candidate.trigger == .browser || candidate.trigger == .nativeApp {
            activityMonitor.suppress(candidateID: candidate.id)
        }
        presentPendingCandidateOr(.idle)
    }

    func stopRecording() {
        guard case let .recording(session) = phase else { return }
        finishCapture(session: session, failure: nil)
    }

    // Stops the capture and hands its audio to the background queue. The
    // notch is free again as soon as the audio is saved, so the next meeting
    // can be recorded while this one transcribes.
    private func finishCapture(session: RecordingSession, failure: (any Error)?) {
        currentSession = session
        phase = .saving

        Task {
            let expectedDuration = Date().timeIntervalSince(session.startedAt)
            do {
                let artifacts = try await recorder.stop(expectedDuration: expectedDuration)
                currentSession = nil
                if let failure {
                    // The stream died mid-meeting: keep what was captured as
                    // a failed job, so the user decides whether a partial
                    // recording is worth transcribing.
                    addFailedJob(session: session, artifacts: artifacts, message: failure.localizedDescription)
                } else {
                    enqueue(ProcessingJob(session: session, source: .recording(artifacts)))
                    presentPendingCandidateOr(.idle)
                }
            } catch {
                currentSession = nil
                let message = (failure ?? error).localizedDescription
                // Audio that was finalized but failed a check (a short file,
                // an interrupted capture) is kept with a Retry; when nothing
                // usable was produced there is nothing to retry.
                if let artifacts = recorder.lastArtifacts {
                    addFailedJob(session: session, artifacts: artifacts, message: message)
                } else {
                    phase = .failed(message: message, audioURL: nil)
                }
            }
        }
    }

    private func addFailedJob(session: RecordingSession, artifacts: RecordingArtifacts, message: String) {
        let job = ProcessingJob(session: session, source: .recording(artifacts), state: .failed(message: message))
        processingQueue.add(job)
        persistProcessingQueue()
        notchFailedJobID = job.id
        phase = .failed(message: message, audioURL: artifacts.combinedURL)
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

    func collapseOrDismissNotch() {
        switch phase {
        case .prompt:
            dismissPrompt()
        case .completed, .failed:
            dismissStatus()
        case .idle:
            break
        default:
            notchCollapsed = true
        }
    }

    // Settings opens from the menu bar label, the one view that can always
    // reach openSettings; the notch asks for it through the same counter.
    func openSettings() {
        settingsOpenRequest += 1
    }

    func openLibrary(selecting recordID: UUID?) {
        requestedRecordID = recordID
        libraryOpenRequest += 1
    }

    // A button on the system Live Activity. Each acts on the phase as it is
    // now, so a press on an activity that is a moment out of date is a no-op.
    func performLiveActivityAction(_ action: MeetingActivityAction) {
        switch action {
        case .record:
            recordPromptedMeeting()
        case .recordManually:
            startManualRecording()
        case .notAMeeting:
            dismissPrompt()
        case .stop:
            stopRecording()
        case .toggleMicrophone:
            toggleMicrophoneIncluded()
        case .copyTranscript:
            if case let .completed(record) = phase { copyTranscript(record) }
        case .retry:
            if case .failed = phase { retryTranscription() }
        case .revealAudio:
            if case let .failed(_, audioURL?) = phase { revealAudio(audioURL) }
        case .openSettings:
            openSettings()
        case .dismiss:
            if case .completed = phase { dismissStatus() }
            if case .failed = phase { dismissStatus() }
        }
    }

    // Live controls of either kind are on screen: the camera overlay or the
    // system Live Activity.
    var showsLiveControls: Bool {
        settings.showsNotchOverlay || systemLiveActivityAvailable
    }

    func expandNotch() {
        guard !phase.isIdle else { return }
        notchCollapsed = false
    }

    // The notch's Retry: re-queues the job whose failure it is showing.
    func retryTranscription() {
        guard let id = notchFailedJobID else {
            presentPendingCandidateOr(.idle)
            return
        }
        notchFailedJobID = nil
        retryJob(id)
        presentPendingCandidateOr(.idle)
    }

    func retryJob(_ id: UUID) {
        processingQueue.retry(id)
        persistProcessingQueue()
        runProcessingQueue()
        refreshProcessingPhase()
    }

    // Drops a failed job from the queue. Its audio stays in the Recordings
    // folder; nothing the user recorded is deleted here.
    func removeJob(_ id: UUID) {
        guard let job = processingQueue.job(id), !job.state.isRunning else { return }
        processingQueue.remove(id)
        persistProcessingQueue()
        if notchFailedJobID == id {
            notchFailedJobID = nil
            if case .failed = phase { presentPendingCandidateOr(.idle) }
        }
    }

    // Dismissing a failure only clears the notch: the job stays in the
    // library with its Retry.
    func dismissStatus() {
        notchFailedJobID = nil
        presentPendingCandidateOr(.idle)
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
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(record.text, forType: .string)
    }

    // MARK: - Import

    func presentImportPanel() {
        guard phase.isAvailable else { return }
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

    func importMeeting(from url: URL) {
        guard phase.isAvailable else { return }
        switch ImportKind.classify(url) {
        case .transcript:
            importTranscript(url)
        case .audio:
            importAudio(url)
        }
    }

    private func importTranscript(_ url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            phase = .failed(message: "The transcript file could not be read.", audioURL: nil)
            return
        }

        let session = RecordingSession(
            candidate: MeetingCandidate(
                id: "import:text",
                appName: "Imported transcript",
                bundleIdentifier: nil,
                processIdentifier: nil,
                trigger: .manual
            ),
            startedAt: Self.fileDate(of: url)
        )
        enqueue(ProcessingJob(
            session: session,
            source: .transcript(
                title: url.deletingPathExtension().lastPathComponent,
                text: text.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        ))
    }

    private func importAudio(_ url: URL) {
        let session = RecordingSession(
            candidate: MeetingCandidate(
                id: "import:audio",
                appName: "Imported recording",
                bundleIdentifier: nil,
                processIdentifier: nil,
                trigger: .manual
            ),
            startedAt: Self.fileDate(of: url)
        )
        do {
            let fileExtension = url.pathExtension.isEmpty ? "m4a" : url.pathExtension
            let copyURL = try store.newRecordingURL(extension: fileExtension, suffix: "import")
            try FileManager.default.copyItem(at: url, to: copyURL)
            let artifacts = RecordingArtifacts(combinedURL: copyURL, microphoneURL: nil, systemURL: nil)
            enqueue(ProcessingJob(session: session, source: .recording(artifacts)))
        } catch {
            phase = .failed(message: "The recording couldn't be imported: \(error.localizedDescription)", audioURL: nil)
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
        // never takes the notch from a prompt or a new recording.
        Task {
            for directory in orphans {
                do {
                    guard let recovered = try await RecordingRecovery.recover(
                        workDirectory: directory,
                        into: store
                    ) else { continue }
                    let session = RecordingSession(
                        candidate: MeetingCandidate(
                            id: "recovered:\(directory.lastPathComponent)",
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

    private func startRecording(_ candidate: MeetingCandidate) {
        microphoneIncluded = true
        systemAudioIncluded = true
        phase = .preparing(candidate)
        Task {
            do {
                try await recorder.start(candidate: candidate, microphoneID: settings.microphoneID)
                let session = RecordingSession(candidate: candidate, startedAt: .now)
                currentSession = session
                phase = .recording(session)
            } catch {
                currentSession = nil
                phase = .failed(message: error.localizedDescription, audioURL: nil)
            }
        }
    }

    // MARK: - Background processing

    private func enqueue(_ job: ProcessingJob) {
        processingQueue.add(job)
        persistProcessingQueue()
        runProcessingQueue()
        refreshProcessingPhase()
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
        refreshProcessingPhase()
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
            // The analysis may have filed the note into a folder; announce
            // the record as it now sits on disk.
            announceCompletion(of: transcripts.first { $0.id == record.id } ?? record)
        } catch {
            setJobState(job.id, .failed(message: error.localizedDescription))
            announceFailure(of: job.id, message: error.localizedDescription)
        }
    }

    // Shows a finished meeting on the notch only when the notch isn't busy
    // with capture: a prompt or a live recording always wins, and the note is
    // in the library either way.
    private func announceCompletion(of record: TranscriptRecord) {
        switch phase {
        case .idle, .transcribing, .analyzing, .completed:
            phase = .completed(record)
        default:
            break
        }
    }

    private func announceFailure(of id: UUID, message: String) {
        switch phase {
        case .idle, .transcribing, .analyzing, .completed, .failed:
            notchFailedJobID = id
            phase = .failed(message: message, audioURL: processingQueue.job(id)?.audioURL)
        default:
            break
        }
    }

    // When the notch has nothing of its own to show, it shows the job that
    // is running; when that finishes it goes back to idle. Prompts, capture,
    // and completion or failure banners are never replaced.
    private func refreshProcessingPhase() {
        guard phase.isIdle || phase.showsBackgroundProcessing else { return }
        switch processingQueue.running?.state {
        case let .transcribing(progress)?:
            phase = .transcribing(progress: progress)
        case .analyzing?:
            phase = .analyzing
        default:
            phase = .idle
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

            // Imported files carry transfer dates, not meeting times, so
            // calendar matching would confidently mistitle them.
            let calendarEvent = job.isImport ? nil : calendarMonitor.eventMatching(
                start: job.session.startedAt,
                end: job.session.startedAt.addingTimeInterval(duration)
            )
            let keepsAudio = settings.keepRecordings
            let note = MeetingNote(
                id: UUID(),
                title: calendarEvent?.title ?? "\(job.session.candidate.appName) meeting",
                sourceApplication: job.session.candidate.appName,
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
                note.analysisMarkdown = AnalysisPlaceholder.unavailable(error.localizedDescription)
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

    private func activeRecordingDidFail(_ error: any Error) {
        guard case let .recording(session) = phase else { return }
        finishCapture(session: session, failure: error)
    }

    private func presentPendingCandidateOr(_ fallback: RecorderPhase) {
        if let pendingCandidate {
            self.pendingCandidate = nil
            phase = .prompt(pendingCandidate)
        } else {
            phase = fallback
            refreshProcessingPhase()
        }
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
    }

    private func openPrivacySettings(pane: String) {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?\(pane)"
        ) else { return }
        NSWorkspace.shared.open(url)
    }
}
