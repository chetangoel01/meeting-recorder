import Foundation
import Observation
import UIKit

struct PhoneAlert: Equatable, Sendable {
    let title: String
    let message: String
    var opensSettings = false
}

// Everything the iPhone app knows and does. The extensions beside this file
// have one subject each.
@MainActor
@Observable
final class PhoneModel {
    static let shared = PhoneModel()

    // MARK: - What the views show

    var recorderState = RecorderState.idle
    var transcripts: [TranscriptRecord] = []
    var folders: [String] = []
    var queue = ProcessingQueue()
    var rewritingNotes: Set<UUID> = []
    var newMeetings: Set<UUID> = [] {
        didSet { settings.newMeetings = newMeetings }
    }
    var hasAPIKey = false
    var calendarAccess = AccessState.notAsked
    var notificationAccess = AccessState.notAsked
    var alert: PhoneAlert?
    // OpenRouter's page while someone signs in.
    var signInPage: URL?
    // The meeting a notification asks for.
    var requestedMeeting: UUID?
    // One at a time, over whatever is on screen.
    enum Sheet: String, Identifiable {
        case settings, recording

        var id: Self { self }
    }

    var sheet: Sheet?
    // What the person types while a recording runs.
    var ownNotes = "" {
        didSet { if ownNotes != oldValue { saveOwnNotes() } }
    }
    // For a moment after something of a meeting was copied.
    var copied: UUID?
    // The notes are on their way to iCloud or back, and nothing writes any.
    var isMovingNotes = false
    var cloudProblem: String?

    // MARK: - What it works with

    let settings: AppSettings
    let account: OpenRouterAccount
    let catalog: ModelCatalog
    let cloud = CloudLibrary()
    @ObservationIgnored var store: TranscriptStore
    @ObservationIgnored let transcriptionClient: TranscriptionClient
    @ObservationIgnored let analysisClient: AnalysisClient
    @ObservationIgnored let keys: KeyStorage
    @ObservationIgnored let recorder = PhoneRecorder()
    @ObservationIgnored let activity = RecordingActivityPresenter()
    @ObservationIgnored let background = BackgroundTime()
    @ObservationIgnored let notifier = PhoneNotifier()
    @ObservationIgnored lazy var calendar = CalendarMeetingMonitor(handler: { _ in })
    // Closes the file of the part that just ended.
    @ObservationIgnored var pausing: Task<Void, Never>?
    @ObservationIgnored var savingOwnNotes: Task<Void, Never>?
    @ObservationIgnored var savingQueue: Task<Void, Never>?
    @ObservationIgnored var reloading: Task<Void, Never>?
    // How often the meetings were read on the main thread.
    @ObservationIgnored var reloads = 0
    @ObservationIgnored var showingCopied: Task<Void, Never>?
    @ObservationIgnored var worker: Task<Void, Never>?
    // The meeting on screen. It doesn't need a notification.
    @ObservationIgnored var meetingInFront: UUID?
    @ObservationIgnored let usesCloud: Bool

    private init() {
        var session = URLSession.shared
        var root: URL?
        var settings = AppSettings()
        var keys = KeyStorage.keychain
#if DEBUG
        if let demo = Demo.current {
            session = demo.session
            root = demo.root
            settings = demo.settings
            keys = demo.keys
        }
#endif
        usesCloud = root == nil
        store = TranscriptStore(rootURL: root)
        self.settings = settings
        self.keys = keys
        account = OpenRouterAccount(client: OpenRouterClient(session: session), storage: keys)
        catalog = ModelCatalog(session: session)
        transcriptionClient = TranscriptionClient(session: session)
        analysisClient = AnalysisClient(session: session)
    }

    // Before the app has finished launching.
    func start() {
        newMeetings = settings.newMeetings
        hasAPIKey = keys.hasKey()
        account.showPage = { [weak self] page in self?.signInPage = page }
        account.keyChanged = { [weak self] isAccepted in self?.keyDidChange(isAccepted: isAccepted) }
        recorder.handler = { [weak self] event in self?.recorderReported(event) }
        notifier.open = { [weak self] id in self?.requestedMeeting = id }
        notifier.start()
        background.began = { [weak self] in self?.runQueue() }
        background.expired = { [weak self] in self?.outOfTime() }
        background.register()
        RecordingButton.press = { [weak self] button in await self?.press(button) }
        RecordingControl.setRecording = { [weak self] isOn in await self?.setRecording(isOn) }
        RecordingStatus.set(false)

        try? store.prepareDirectories()
        reload()
        queue = store.loadProcessingQueue().resumed { id in
            // One that is still on its way from iCloud isn't gone.
            settings.syncsNotes || transcripts.contains { $0.id == id }
        }
        recoverRecordings()
        if usesCloud, settings.syncsNotes {
            connectToCloud()
        } else {
            runQueue()
        }
        Task { await activity.endLeftovers() }
    }

    func becameActive() {
        recorderBecameReachable()
        refreshAccess()
        runQueue()
    }

    func refreshAccess() {
        hasAPIKey = keys.hasKey()
        calendarAccess = switch calendar.authorizationStatus {
        case .fullAccess: .allowed
        case .notDetermined: .notAsked
        default: .denied
        }
        Task { notificationAccess = await notifier.access }
    }

    func setUsesCalendar(_ isOn: Bool) {
        settings.usesCalendar = isOn
        guard isOn, calendarAccess == .notAsked else { return }
        Task {
            if await !calendar.requestAccess() { settings.usesCalendar = false }
            refreshAccess()
        }
    }

    func askForNotifications() {
        Task {
            await notifier.ask()
            refreshAccess()
        }
    }

    func fix(_ fix: MeetingFailure.Fix) {
        switch fix {
        case .addCredits: UIApplication.shared.open(AppLinks.credits)
        case .changeKeyLimit: UIApplication.shared.open(AppLinks.keys)
        case .signIn: account.signIn()
        case .updateAPIKey, .chooseModel: sheet = .settings
        case .allowSystemAudio, .allowMicrophone: openSystemSettings()
        }
    }

    // The Live Activity opens the recording, everything else hands over files.
    func open(_ url: URL) {
        if url.isFileURL {
            importMeeting(from: url)
        } else if url == RecordingActivityAttributes.link, activeRecording != nil {
            sheet = .recording
        }
    }

    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    // A key that works is all that some meetings were waiting for.
    private func keyDidChange(isAccepted: Bool) {
        hasAPIKey = keys.hasKey()
        guard isAccepted else { return }
        for job in queue.failed where job.failure?.isAboutTheKey == true { queue.retry(job.id) }
        saveQueue()
        runQueue()
    }
}
