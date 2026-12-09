import Foundation

enum AppLinks {
    static let help = URL(string: "https://chetangoel01.github.io/meeting-recorder/")!
    static let issues = URL(string: "https://github.com/chetangoel01/meeting-recorder/issues")!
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

    static let manual = MeetingCandidate(
        id: "manual",
        appName: "Manual recording",
        bundleIdentifier: nil,
        processIdentifier: nil,
        trigger: .manual
    )
}

struct RecordingSession: Equatable, Codable, Sendable {
    let candidate: MeetingCandidate
    let startedAt: Date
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
        "## Summary\n\n_Analysis skipped: no OpenRouter API key. Add one in Settings, then choose Regenerate Notes._"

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
}

extension TranscriptRecord {
    var analysisFailureMessage: String? {
        AnalysisPlaceholder.message(in: analysis)
    }
}

enum RecorderPhase: Equatable, Sendable {
    case idle
    case prompt(MeetingCandidate)
    case preparing(MeetingCandidate)
    case recording(RecordingSession)
    case saving
    case transcribing(progress: Double)
    case analyzing
    case completed(TranscriptRecord)
    case failed(message: String, audioURL: URL?)

    var isRecording: Bool {
        if case .recording = self { return true }
        return false
    }

    var isIdle: Bool {
        if case .idle = self { return true }
        return false
    }

    // Audio capture is starting or running, so macOS shows its recording
    // indicator.
    var isCapturing: Bool {
        switch self {
        case .preparing, .recording: return true
        default: return false
        }
    }

    // Nothing is being captured or saved, so a new recording or import can
    // start. Transcription and analysis run in the background and never
    // hold the capture side: their phases are only a display of that work.
    var isAvailable: Bool {
        switch self {
        case .idle, .completed, .failed, .transcribing, .analyzing:
            return true
        case .prompt, .preparing, .recording, .saving:
            return false
        }
    }

    var showsBackgroundProcessing: Bool {
        switch self {
        case .transcribing, .analyzing:
            return true
        default:
            return false
        }
    }
}

enum MeetingOfferAction: Equatable {
    case present
    case queue
    case ignore
}

extension RecorderPhase {
    func offerAction(
        for candidate: MeetingCandidate,
        currentSession: RecordingSession?
    ) -> MeetingOfferAction {
        switch self {
        // Background processing and finished statuses never hold the screen:
        // a failed job keeps its audio and its Retry in the library, so a new
        // meeting can be presented (and recorded) over any of them.
        case .idle, .completed, .failed, .transcribing, .analyzing:
            return .present
        case let .prompt(existing)
            where existing.trigger == .calendar || candidate.trigger == .calendar:
            return .ignore
        case let .preparing(existing)
            where existing.trigger == .calendar || candidate.trigger == .calendar:
            return .ignore
        case let .recording(session)
            where session.candidate.trigger == .calendar || candidate.trigger == .calendar:
            return .ignore
        case .saving
            where currentSession?.candidate.trigger == .calendar || candidate.trigger == .calendar:
            return .ignore
        case let .prompt(existing) where existing.id == candidate.id:
            return .ignore
        case let .preparing(existing) where existing.id == candidate.id:
            return .ignore
        case let .recording(session) where session.candidate.id == candidate.id:
            return .ignore
        case .saving where currentSession?.candidate.id == candidate.id:
            return .ignore
        default:
            return .queue
        }
    }
}

// MARK: - Background processing

// One meeting waiting for, or going through, transcription and analysis.
// Jobs run one at a time in the background, independent of capture, and are
// persisted so a relaunch resumes them and a failure keeps its Retry.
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
    // Set once the transcript is on disk. From then on the meeting is in the
    // library, so a job interrupted by a quit is dropped instead of re-run
    // (which would pay for and file the meeting twice).
    var transcriptSaved = false

    init(id: UUID = UUID(), session: RecordingSession, source: Source, state: State = .queued) {
        self.id = id
        self.session = session
        self.source = source
        self.state = state
    }

    var title: String { session.candidate.appName }

    var isImport: Bool { session.candidate.id.hasPrefix("import:") }

    var audioURL: URL? {
        if case let .recording(artifacts) = source { return artifacts.combinedURL }
        return nil
    }
}

struct ProcessingQueue: Equatable, Codable, Sendable {
    private(set) var jobs: [ProcessingJob] = []

    var running: ProcessingJob? { jobs.first { $0.state.isRunning } }

    var nextQueued: ProcessingJob? { jobs.first { $0.state == .queued } }

    var failed: [ProcessingJob] {
        jobs.filter { if case .failed = $0.state { return true } else { return false } }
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
    // when the app quit starts over, except jobs whose transcript was already
    // saved, and jobs whose audio is gone are dropped.
    func resumed(fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> ProcessingQueue {
        var resumed = ProcessingQueue()
        for var job in jobs where !job.transcriptSaved {
            if let audioURL = job.audioURL, !fileExists(audioURL) { continue }
            if job.state.isRunning { job.state = .queued }
            resumed.add(job)
        }
        return resumed
    }
}

// Where a privacy permission stands, as far as the app can tell.
enum AccessState: Equatable, Sendable {
    case allowed
    // macOS hasn't asked yet, so asking shows the system prompt.
    case notAsked
    // Asked and refused: only System Settings can change it now.
    case denied
}
