import Foundation

// What one system notification says and offers. Kept free of
// UserNotifications types so the wording and routing can be tested without a
// notification center.
struct SystemNotice: Equatable, Sendable {
    enum Action: Hashable, Sendable {
        case record
        case dontRecord
        case stop
        case keepRecording
        case copyNotes
        case copyTranscript
        case tryAgain
        case transcribeAnyway
        case fix(MeetingFailure.Fix)

        static let all: [Action] = [
            .record, .dontRecord, .stop, .keepRecording, .copyNotes, .copyTranscript, .tryAgain, .transcribeAnyway,
        ] + MeetingFailure.Fix.allCases.map(Action.fix)

        var identifier: String {
            switch self {
            case .record: "record"
            case .dontRecord: "dont-record"
            case .stop: "stop"
            case .keepRecording: "keep-recording"
            case .copyNotes: "copy-notes"
            case .copyTranscript: "copy-transcript"
            case .tryAgain: "try-again"
            case .transcribeAnyway: "transcribe-anyway"
            case let .fix(fix): "fix-\(fix.rawValue)"
            }
        }

        var title: String {
            switch self {
            case .record: "Record"
            case .dontRecord: "Don’t Record"
            case .stop: "Stop"
            case .keepRecording: "Keep Recording"
            case .copyNotes: "Copy Notes"
            case .copyTranscript: "Copy Transcript"
            case .tryAgain: "Try Again"
            case .transcribeAnyway: "Transcribe Anyway"
            case let .fix(fix): fix.title
            }
        }

        // These open a window or System Settings, so the app comes forward.
        var opensSomething: Bool {
            if case .fix = self { return true }
            return false
        }
    }

    // What clicking the notification itself opens. Its buttons act on the
    // same thing.
    enum Target: Equatable, Sendable {
        // Unfinished or finished: a meeting keeps its ID.
        case meeting(UUID)
        case library

        // A notification outlives the app that posted it, so it carries its
        // target as text.
        var text: String {
            switch self {
            case let .meeting(id): "meeting/\(id.uuidString)"
            case .library: "library"
            }
        }

        init?(text: String) {
            let parts = text.split(separator: "/", maxSplits: 1).map(String.init)
            switch (parts.first, parts.dropFirst().first.flatMap(UUID.init)) {
            case let ("meeting", id?): self = .meeting(id)
            case ("library", nil): self = .library
            default: return nil
            }
        }
    }

    enum Topic: Equatable, Sendable {
        // Answered here, in the menu or beside the camera, then withdrawn.
        case question
        case callEnded
        case microphone
        case callAudio
        case capture
        // One per meeting, so a result never replaces another meeting's.
        case meeting(UUID)
        case importing
        case recovery

        var identifier: String {
            switch self {
            case .question: "question"
            case .callEnded: "call-ended"
            case .microphone: "microphone"
            case .callAudio: "call-audio"
            case .capture: "capture"
            case let .meeting(id): "meeting-\(id.uuidString)"
            case .importing: "import"
            case .recovery: "recovery"
            }
        }
    }

    let topic: Topic
    let title: String
    let body: String
    var actions: [Action] = []
    var target: Target?
    // A routine success stays silent.
    var playsSound = true

    var identifier: String { topic.identifier }

    // Notification Center stacks the results of several meetings.
    var threadIdentifier: String {
        if case .meeting = topic { return "meetings" }
        return identifier
    }

    // Only worth saying while it lasts, unlike a result.
    var isLiveMoment: Bool {
        switch topic {
        case .question, .callEnded, .microphone, .callAudio, .capture: true
        case .meeting, .importing, .recovery: false
        }
    }

    // Notifications with the same buttons share a category.
    static func category(for actions: [Action]) -> String {
        actions.isEmpty ? "plain" : actions.map(\.identifier).joined(separator: "+")
    }

    var category: String { Self.category(for: actions) }

    // Every set of buttons a notification can carry. macOS has to know them
    // all before the first one is posted.
    static var actionSets: [[Action]] {
        let fixes = MeetingFailure.Fix.allCases.map(Action.fix)
        return [
            [], [.record, .dontRecord], [.stop, .keepRecording], [.copyNotes], [.copyTranscript],
            [.tryAgain], [.transcribeAnyway],
        ] + fixes.map { [$0] } + fixes.map { [$0, .tryAgain] }
    }

}

// MARK: - The notices

extension SystemNotice {
    // What to say about a live moment that nothing on screen shows. Most of
    // them need no words: the menu bar icon shows that a recording runs.
    static func live(_ moment: LiveMoment?) -> SystemNotice? {
        switch moment {
        case let .question(candidate): question(candidate)
        case let .recording(_, sides): callAudio(sides) ?? microphone(sides.microphone)
        case let .callEnded(session): callEnded(session)
        case let .cannotRecord(problem): cannotRecord(problem)
        case nil, .starting, .saving, .saved: nil
        }
    }

    static func question(_ candidate: MeetingCandidate) -> SystemNotice {
        SystemNotice(
            topic: .question,
            title: candidate.name,
            body: candidate.event == nil ? "Record this call?" : "Record this call in \(candidate.appName)?",
            actions: [.record, .dontRecord]
        )
    }

    static func callEnded(_ session: RecordingSession) -> SystemNotice {
        SystemNotice(
            topic: .callEnded,
            title: "\(session.name) Has Ended",
            body: "Meeting Recorder is still recording. It stops after two quiet minutes.",
            actions: [.stop, .keepRecording]
        )
    }

    // Nil while the microphone works or was switched off on purpose.
    static func microphone(_ state: MicrophoneState) -> SystemNotice? {
        switch state {
        case .on, .fallback, .off:
            return nil
        case .disconnected:
            return SystemNotice(topic: .microphone, title: "Microphone Disconnected", body: "Only call audio is being recorded.")
        case .missing:
            return SystemNotice(topic: .microphone, title: "No Microphone Found", body: "Only call audio is being recorded.")
        case .notAllowed:
            // Someone decided this, so it's a reminder rather than an alarm.
            return SystemNotice(
                topic: .microphone,
                title: "Microphone Not Allowed",
                body: "Only call audio is being recorded.",
                actions: [.fix(.allowMicrophone)],
                playsSound: false
            )
        }
    }

    // Nil while the others are recorded, or were switched off on purpose.
    static func callAudio(_ sides: CallSides) -> SystemNotice? {
        let rest = sides.microphone.isRecorded ? "Only your voice is being recorded." : "Nothing is being recorded."
        switch sides.callAudio {
        case .on, .reconnecting, .off:
            return nil
        case .silent:
            return SystemNotice(
                topic: .callAudio,
                title: "The Others Can’t Be Heard",
                body: "macOS isn’t letting Meeting Recorder record system audio. \(rest)",
                actions: [.fix(.allowSystemAudio)]
            )
        case .lost:
            return SystemNotice(topic: .callAudio, title: "Call Audio Disconnected", body: rest)
        }
    }

    static func cannotRecord(_ problem: CaptureProblem) -> SystemNotice {
        SystemNotice(
            topic: .capture,
            title: problem.title,
            body: problem.explanation,
            actions: problem.fix.map { [.fix($0)] } ?? []
        )
    }

    // A meeting that finished. It says what there is: notes, or a transcript
    // whose notes failed or were never asked for.
    static func finished(_ record: TranscriptRecord) -> SystemNotice {
        switch record.notesState {
        case .written:
            return SystemNotice(
                topic: .meeting(record.id),
                title: record.title,
                body: "Your notes are ready.",
                actions: [.copyNotes],
                target: .meeting(record.id),
                playsSound: false
            )
        case .none:
            return SystemNotice(
                topic: .meeting(record.id),
                title: record.title,
                body: "Your transcript is ready.",
                actions: [.copyTranscript],
                target: .meeting(record.id),
                playsSound: false
            )
        case let .failed(failure):
            let because: String = {
                if case .other = failure.kind { return "." }
                return " because \(failure.reasonAfterBecause)."
            }()
            return SystemNotice(
                topic: .meeting(record.id),
                title: record.title,
                body: "The transcript is ready, but the notes couldn’t be written\(because)",
                actions: (failure.fix.map { [.fix($0)] } ?? []) + [.tryAgain],
                target: .meeting(record.id)
            )
        }
    }

    // A meeting still in the queue that needs the user.
    static func unfinished(_ job: ProcessingJob, failure: MeetingFailure, now: Date = .now) -> SystemNotice {
        let title = job.session.label(now: now)
        if failure.kind == .partialRecording {
            return SystemNotice(
                topic: .meeting(job.id),
                title: title,
                body: "The recording stopped early. The part until then is safe.",
                actions: [.transcribeAnyway],
                target: .meeting(job.id)
            )
        }
        let isRecording = job.audioURL != nil
        let body: String = {
            let what = isRecording ? "It wasn’t transcribed" : "It wasn’t imported"
            if case let .other(text) = failure.kind { return "\(what). \(text)." }
            return "\(what) because \(failure.reasonAfterBecause)." + (isRecording ? " The recording is safe." : "")
        }()
        return SystemNotice(
            topic: .meeting(job.id),
            title: title,
            body: body,
            // Signing in tries it again by itself.
            actions: (failure.fix.map { [.fix($0)] } ?? []) + (failure.kind == .keyMissing ? [] : [.tryAgain]),
            target: .meeting(job.id)
        )
    }

    static func notImported(_ name: String, reason: String) -> SystemNotice {
        SystemNotice(topic: .importing, title: "“\(name)” Wasn’t Imported", body: reason, target: .library)
    }

    // The pieces of the recording stay on disk, and every launch tries again.
    static let notRecovered = SystemNotice(
        topic: .recovery,
        title: "A Recording Couldn’t Be Recovered",
        body: "It was cut off when Meeting Recorder quit. The app tries again the next time it opens."
    )
}

// What there is to read in a finished meeting.
enum NotesState: Equatable, Sendable {
    case written
    // Notes are switched off, or this meeting never had any.
    case none
    case failed(MeetingFailure)
}

extension TranscriptRecord {
    var notesState: NotesState {
        if let message = analysisFailureMessage { return .failed(AnalysisPlaceholder.failure(from: message)) }
        guard let analysis, !analysis.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .none }
        return .written
    }
}
