import Foundation

enum AppLinks {
    static let help = URL(string: "https://chetangoel01.github.io/meeting-recorder/")!
    static let issues = URL(string: "https://github.com/chetangoel01/meeting-recorder/issues")!
    static let credits = URL(string: "https://openrouter.ai/settings/credits")!
    static let keys = URL(string: "https://openrouter.ai/settings/keys")!
}

struct MatchedCalendarEvent: Equatable, Codable, Sendable {
    // The calendar's identifier, so an answer to one meeting's question
    // isn't asked for again when its call starts.
    var id: String? = nil
    let title: String
    let attendees: [String]
    let calendarName: String?
}

struct MeetingCandidate: Identifiable, Equatable, Codable, Sendable {
    enum Trigger: String, Codable, Sendable {
        case nativeApp
        case browser
        case calendar
        case manual
    }

    let id: String
    let appName: String
    let bundleIdentifier: String?
    let processIdentifier: pid_t?
    let trigger: Trigger
    // The calendar event this meeting belongs to, when there is one.
    var event: MatchedCalendarEvent? = nil
    // An imported file is called what it was called.
    var fileName: String? = nil

    static let manual = MeetingCandidate(
        id: "manual",
        appName: "Manual recording",
        bundleIdentifier: nil,
        processIdentifier: nil,
        trigger: .manual
    )

    static let recoveredPrefix = "recovered:"

    // What the meeting is called everywhere: its title in the calendar, the
    // name of an imported file, or the app the call is in.
    var name: String {
        if let event { return event.title }
        if let fileName { return fileName }
        switch trigger {
        case .nativeApp, .browser: return "\(appName) Call"
        // Queues saved by version 0.7 keep the event's title here.
        case .calendar: return appName
        case .manual:
            if id == Self.manual.id { return "Recording" }
            return id.hasPrefix(Self.recoveredPrefix) ? "Recovered Recording" : appName
        }
    }

    // The name alone says which meeting this is. "Zoom Call" doesn't, so
    // lists add when it was.
    var hasOwnName: Bool {
        event != nil || fileName != nil || trigger == .calendar
    }

    // More is known about it than that something is being recorded.
    var isIdentified: Bool { hasOwnName || isCall }

    // A call app's own audio, which starts and stops with the call. Calendar
    // events and recordings started by hand have none to follow.
    var isCall: Bool { trigger == .nativeApp || trigger == .browser }

    // This call turned out to be the meeting that was already known.
    func keepingEvent(of known: MeetingCandidate) -> MeetingCandidate {
        var candidate = self
        candidate.event = known.event ?? event
        return candidate
    }
}

struct RecordingSession: Equatable, Codable, Sendable {
    var candidate: MeetingCandidate
    let startedAt: Date

    var name: String { candidate.name }

    // "Weekly Product Sync", or "Zoom Call, 2:12 PM" when the name could be
    // any of today's calls.
    func label(now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard !candidate.hasOwnName else { return name }
        var format = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        if !calendar.isDate(startedAt, inSameDayAs: now) {
            format = format.month(.abbreviated).day()
        }
        return "\(name), \(startedAt.formatted(format))"
    }
}

enum ImportKind: Equatable {
    case transcript
    case audio

    static func classify(_ url: URL) -> ImportKind {
        let textExtensions: Set<String> = ["txt", "md", "markdown", "text"]
        return textExtensions.contains(url.pathExtension.lowercased()) ? .transcript : .audio
    }
}

struct TranscriptRecord: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
    let sourceApplication: String
    let startedAt: Date
    let duration: TimeInterval
    let text: String
    let analysis: String?
    let cost: Double?
    let attendees: [String]
    let markdownURL: URL
    let audioURL: URL?
    let folder: String?
    var ownNotes: String?
}

// The pipeline writes these placeholders into the analysis slot when notes
// could not be produced, so the state survives restarts inside the file
// itself. The library detects them and offers regeneration instead of
// rendering them as notes.
enum AnalysisPlaceholder {
    static func unavailable(_ message: String) -> String {
        "## Summary\n\n_Analysis unavailable: \(message)_"
    }

    static let skipped =
        "## Summary\n\n_Analysis skipped: not signed in to OpenRouter. Sign in in Settings, then choose Write Notes._"

    static func message(in analysis: String?) -> String? {
        guard let analysis else { return nil }
        var content = analysis.trimmingCharacters(in: .whitespacesAndNewlines)
        if content.hasPrefix("## Summary") {
            content = String(content.dropFirst("## Summary".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard content.hasPrefix("_Analysis "), content.hasSuffix("_"), !content.contains("\n") else {
            return nil
        }
        return String(content.dropFirst().dropLast())
    }

    // The reason inside a placeholder's message.
    static func failure(from message: String) -> MeetingFailure {
        if message.hasPrefix("Analysis skipped") { return MeetingFailure(.keyMissing) }
        let prefix = "Analysis unavailable: "
        return MeetingFailure(message: message.hasPrefix(prefix) ? String(message.dropFirst(prefix.count)) : message)
    }
}

extension TranscriptRecord {
    var analysisFailureMessage: String? {
        AnalysisPlaceholder.message(in: analysis)
    }
}

// What the recorder itself is doing. Transcription and notes run on their own
// in the processing queue and never show up here, so nothing that happens to
// an earlier meeting can take the screen from a question or a live recording.
enum RecorderPhase: Equatable, Sendable {
    case idle
    case prompt(MeetingCandidate)
    case preparing(MeetingCandidate)
    case recording(RecordingSession)
    case saving(RecordingSession)
    // A few seconds' confirmation that the recording is safe.
    case saved(RecordingSession)
    // A recording couldn't start, or ended with nothing to keep.
    case cannotRecord(CaptureProblem)

    var isRecording: Bool {
        if case .recording = self { return true }
        return false
    }

    var isIdle: Bool {
        if case .idle = self { return true }
        return false
    }

    // Starting and saving take a moment, and then turn into something else.
    var isBusy: Bool {
        switch self {
        case .preparing, .saving:
            return true
        case .idle, .prompt, .recording, .saved, .cannotRecord:
            return false
        }
    }

    // Nothing is being asked, captured or saved, so a new recording or
    // import can start.
    var isAvailable: Bool {
        switch self {
        case .idle, .saved, .cannotRecord:
            return true
        case .prompt, .preparing, .recording, .saving:
            return false
        }
    }
}

enum MeetingOfferAction: Equatable {
    // Ask about it.
    case present
    // The call belongs to the meeting being asked about: keep the question,
    // which now goes away when the call ends.
    case join
    // The call belongs to the recording that is running.
    case follow
    // Something else is going on: offer it beside that, and ask when free.
    case queue
    case ignore
}

extension RecorderPhase {
    // A recording started by hand belongs to a call that begins this soon
    // after it.
    static let manualFollowWindow: TimeInterval = 2 * 60

    func offerAction(for candidate: MeetingCandidate, now: Date = .now) -> MeetingOfferAction {
        switch self {
        case .idle, .saved, .cannotRecord:
            return .present
        case let .prompt(existing):
            if candidate.trigger == .calendar { return .ignore }
            if existing.trigger == .calendar { return .join }
            return existing.id == candidate.id ? .ignore : .queue
        case let .preparing(existing):
            // A recording without a call looks for one as soon as it runs.
            guard candidate.isCall, existing.isCall else { return .ignore }
            return existing.id == candidate.id ? .ignore : .queue
        case let .recording(session):
            guard candidate.isCall else { return .ignore }
            if session.candidate.isCall {
                return session.candidate.id == candidate.id ? .ignore : .queue
            }
            // The calendar knew about the meeting before its call began.
            if session.candidate.trigger == .calendar { return .follow }
            return now.timeIntervalSince(session.startedAt) <= Self.manualFollowWindow ? .follow : .queue
        case let .saving(session):
            guard candidate.isCall, session.candidate.trigger != .calendar else { return .ignore }
            return session.candidate.id == candidate.id ? .ignore : .queue
        }
    }
}

// MARK: - Background processing

// One meeting waiting for, or going through, transcription and analysis.
// Jobs run one at a time in the background, independent of capture, and are
// persisted so a relaunch resumes them and a failure keeps its Retry.
//
// The finished meeting takes over the job's ID, so a link to one still works
// when it has become the other.
struct ProcessingJob: Identifiable, Equatable, Codable, Sendable {
    enum Source: Equatable, Codable, Sendable {
        case recording(RecordingArtifacts)
        case transcript(title: String, text: String)
    }

    enum State: Equatable, Codable, Sendable {
        case queued
        case transcribing(progress: Double)
        case analyzing
        case failed(message: String)

        var isRunning: Bool {
            switch self {
            case .transcribing, .analyzing: return true
            case .queued, .failed: return false
            }
        }
    }

    let id: UUID
    let session: RecordingSession
    let source: Source
    var state: State
    // Set once the transcript is on disk. A job that is interrupted after
    // that only has its notes left to write.
    var transcriptSaved = false
    // Typed while it was recorded.
    var ownNotes: String?

    init(id: UUID = UUID(), session: RecordingSession, source: Source, state: State = .queued) {
        self.id = id
        self.session = session
        self.source = source
        self.state = state
    }

    var title: String { session.label() }

    var isImport: Bool { session.candidate.id.hasPrefix("import:") }

    var audioURL: URL? {
        if case let .recording(artifacts) = source { return artifacts.combinedURL }
        return nil
    }

    // The recording and its separate tracks.
    var audioURLs: [URL] {
        guard case let .recording(artifacts) = source else { return [] }
        return [artifacts.combinedURL] + artifacts.trackURLs
    }
}

struct ProcessingQueue: Equatable, Codable, Sendable {
    private(set) var jobs: [ProcessingJob] = []

    var running: ProcessingJob? { jobs.first { $0.state.isRunning } }

    var nextQueued: ProcessingJob? { jobs.first { $0.state == .queued } }

    // The latest meeting first. That holds when a retry fails again, although
    // it went to the back of the line.
    var failed: [ProcessingJob] {
        jobs.reversed()
            .filter { if case .failed = $0.state { true } else { false } }
            .sorted { $0.session.startedAt > $1.session.startedAt }
    }

    var queuedCount: Int { jobs.filter { $0.state == .queued }.count }

    func job(_ id: UUID) -> ProcessingJob? { jobs.first { $0.id == id } }

    mutating func add(_ job: ProcessingJob) {
        jobs.append(job)
    }

    mutating func update(_ id: UUID, _ change: (inout ProcessingJob) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[index])
    }

    mutating func setState(_ id: UUID, _ state: ProcessingJob.State) {
        update(id) { $0.state = state }
    }

    // The user can't take away the meeting that is being worked on.
    func canRemove(_ id: UUID) -> Bool { job(id).map { !$0.state.isRunning } ?? false }

    mutating func remove(_ id: UUID) {
        jobs.removeAll { $0.id == id }
    }

    // A failed job goes to the back of the line so meetings already waiting
    // aren't held up by a retry.
    mutating func retry(_ id: UUID) {
        guard let job = job(id), case .failed = job.state else { return }
        remove(id)
        var retried = job
        retried.state = .queued
        jobs.append(retried)
    }

    // The queue as it should resume after a relaunch: work that was running
    // when the app quit goes on. Without its audio a meeting can't be
    // transcribed, and one that has been transcribed may have been deleted.
    func resumed(
        isInLibrary: (UUID) -> Bool,
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> ProcessingQueue {
        var resumed = ProcessingQueue()
        for var job in jobs {
            if job.transcriptSaved {
                guard isInLibrary(job.id) else { continue }
            } else if let audioURL = job.audioURL, !fileExists(audioURL) {
                continue
            }
            if job.state.isRunning { job.state = .queued }
            resumed.add(job)
        }
        return resumed
    }
}

// Where a privacy permission stands, as far as the app can tell.
enum AccessState: String, Equatable, Sendable {
    case allowed
    // macOS hasn't asked yet, so asking shows the system prompt.
    case notAsked
    // Asked and refused: only System Settings can change it now.
    case denied
}
