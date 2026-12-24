import Foundation

// What the recording hears of the user's own side.
enum MicrophoneState: Equatable, Sendable {
    case on
    case off
    case disconnected
    case missing
    case notAllowed
    case reconnecting

    // Someone who switched their microphone off doesn't need to hear that it
    // is also unplugged.
    init(included: Bool, warning: CaptureWarning?) {
        guard included else {
            self = .off
            return
        }
        switch warning {
        case .microphoneLost: self = .disconnected
        case .microphoneUnavailable: self = .missing
        case .microphonePermissionDenied: self = .notAllowed
        case .reconnecting: self = .reconnecting
        case nil: self = .on
        }
    }

    // It should be recording and isn't, which the user has to know about.
    var hasProblem: Bool {
        switch self {
        case .disconnected, .missing, .notAllowed: true
        case .on, .off, .reconnecting: false
        }
    }

    // The line under the microphone in the menu; nil when it's simply on.
    var note: String? {
        switch self {
        case .on: nil
        case .off: "Your voice isn’t being recorded"
        case .disconnected: "Disconnected, only call audio is recorded"
        case .missing: "None connected, only call audio is recorded"
        case .notAllowed: "Not allowed, only call audio is recorded"
        case .reconnecting: "Reconnecting…"
        }
    }
}

// The moments that belong on screen while a meeting is asked about or
// recorded. The overlay beside the camera and the system's Live Activity both
// draw these; everything else (progress, results, failures) lives in the menu
// bar, notifications and the library.
enum LiveMoment: Equatable, Sendable {
    case question(MeetingCandidate)
    case starting(MeetingCandidate)
    case recording(RecordingSession, microphone: MicrophoneState, callAudio: Bool = true)
    case callEnded(RecordingSession)
    case saving(RecordingSession)
    // With what happens to the recording next, or why nothing does.
    case saved(next: String)
    case cannotRecord(CaptureProblem)

    init?(
        phase: RecorderPhase,
        microphone: MicrophoneState,
        callAudio: Bool = true,
        callEnded: Bool,
        next: String
    ) {
        switch phase {
        case .idle:
            return nil
        case let .prompt(candidate):
            self = .question(candidate)
        case let .preparing(candidate):
            self = .starting(candidate)
        case let .recording(session):
            self = callEnded
                ? .callEnded(session)
                : .recording(session, microphone: microphone, callAudio: callAudio)
        case let .saving(session):
            self = .saving(session)
        case .saved:
            self = .saved(next: next)
        case let .cannotRecord(problem):
            self = .cannotRecord(problem)
        }
    }

    // Audio capture is starting or running, so macOS shows its own recording
    // indicator around the camera.
    var isCapturing: Bool {
        switch self {
        case .starting, .recording, .callEnded: true
        case .question, .saving, .saved, .cannotRecord: false
        }
    }

    // Only a running recording gives its space back; every other moment is
    // short or waits for an answer.
    var canTuck: Bool {
        if case .recording = self { return true }
        return false
    }

    var startedAt: Date? {
        switch self {
        case let .recording(session, _, _), let .callEnded(session): session.startedAt
        default: nil
        }
    }

    // VoiceOver says this when the moment appears beside the camera, which
    // never takes the focus away from the call.
    var announcement: String? {
        switch self {
        case let .question(candidate):
            "Record this meeting? \(candidate.name). Answer in the Meeting Recorder menu."
        case let .callEnded(session):
            "\(session.name) has ended. Stop recording? Answer in the Meeting Recorder menu."
        case let .recording(_, microphone, _) where microphone.hasProblem:
            "Microphone. \(microphone.note ?? "")"
        case let .cannotRecord(problem):
            "\(problem.title). \(problem.explanation)"
        case .starting, .recording, .saving, .saved:
            nil
        }
    }

    // From here on the time has hours in it and takes more room.
    func isPastFirstHour(now: Date = .now) -> Bool {
        startedAt.map { now.timeIntervalSince($0) >= 3_600 } ?? false
    }
}

// What the system Live Activity says for a moment. The same words as beside
// the camera; nil when nothing should show.
extension MeetingActivityContent {
    // ActivityKit refuses more than 4 KB, and one line shows far less.
    private static let longestText = 200

    init?(_ moment: LiveMoment?) {
        func line(_ text: String) -> String { String(text.prefix(Self.longestText)) }

        switch moment {
        case nil:
            return nil
        case let .question(candidate):
            self.init(
                stage: .question,
                title: line(candidate.name),
                detail: "Record this meeting?",
                fromBrowser: candidate.trigger == .browser
            )
        case let .starting(candidate):
            self.init(stage: .starting, title: "Starting", detail: line(candidate.name))
        case let .recording(session, microphone, callAudio):
            self.init(
                stage: .recording,
                title: line(session.name),
                detail: Self.whatIsMissing(microphone, callAudio: callAudio),
                startedAt: session.startedAt,
                microphone: microphone.hasProblem ? .problem : microphone == .off ? .off : .on,
                callAudio: callAudio
            )
        case let .callEnded(session):
            self.init(stage: .callEnded, title: "Call ended", detail: "Stop recording?", startedAt: session.startedAt)
        case let .saving(session):
            self.init(stage: .saving, title: "Saving", detail: line(session.name))
        case let .saved(next):
            self.init(stage: .saved, title: "Saved", detail: next)
        case let .cannotRecord(problem):
            self.init(
                stage: .cannotRecord,
                title: problem.shortTitle,
                detail: line(problem.shortDetail),
                offersSystemAudio: problem.fix == .allowSystemAudio
            )
        }
    }

    // The line under the name says which side of the call isn't recorded.
    private static func whatIsMissing(_ microphone: MicrophoneState, callAudio: Bool) -> String {
        if callAudio { return microphone.note ?? "" }
        return switch microphone {
        case .on: "Call audio isn’t being recorded"
        case .off, .disconnected, .missing, .notAllowed: "Nothing is being recorded"
        case .reconnecting: microphone.note ?? ""
        }
    }
}

// Decides when a recording should ask to stop because its call is over, and
// when it stops by itself: after twenty seconds without the call app it asks,
// and after two more quiet minutes without an answer it stops.
struct CallEndPolicy: Equatable, Sendable {
    enum Step: Equatable, Sendable {
        case none
        case ask
        // The call came back, so there is nothing left to ask.
        case withdraw
        case stop
    }

    static let quietBeforeAsking: TimeInterval = 20
    static let quietBeforeStopping: TimeInterval = 2 * 60
    // Shorter sounds are a chat app's notification or a closing door, not
    // the call coming back or people talking.
    static let shortestSound: TimeInterval = 3
    // People may go on talking when the call is over, and that keeps the
    // recording going. A radio must not keep it going all night.
    static let longestWait: TimeInterval = 30 * 60
    // About −40 dB. Speech near the Mac is louder, a quiet room is not.
    static let audibleLevel: Float = 0.01

    private(set) var isAsking = false
    private var keepsRecording = false
    private var callGoneSince: Date?
    private var callBackSince: Date?
    private var soundSince: Date?
    private var askedAt: Date?
    private var quietSince: Date?

    // Called about once a second while a call is recorded, with the loudest
    // sound either side of the recording heard since the last time.
    mutating func update(isCallRunning: Bool, level: Float = 0, now: Date) -> Step {
        guard !keepsRecording else { return .none }

        callBackSince = isCallRunning ? (callBackSince ?? now) : nil
        if let callBackSince,
           callGoneSince == nil || now.timeIntervalSince(callBackSince) >= Self.shortestSound {
            callGoneSince = nil
            guard isAsking else { return .none }
            isAsking = false
            return .withdraw
        }

        guard isAsking, let askedAt, let quietSince else {
            let since = callGoneSince ?? now
            callGoneSince = since
            guard now.timeIntervalSince(since) >= Self.quietBeforeAsking else { return .none }
            isAsking = true
            askedAt = now
            quietSince = now
            soundSince = nil
            return .ask
        }

        soundSince = level >= Self.audibleLevel ? (soundSince ?? now) : nil
        if let soundSince, now.timeIntervalSince(soundSince) >= Self.shortestSound {
            self.quietSince = now
        }
        let isQuiet = now.timeIntervalSince(self.quietSince ?? quietSince) >= Self.quietBeforeStopping
        return isQuiet || now.timeIntervalSince(askedAt) >= Self.longestWait ? .stop : .none
    }

    // The answer holds for the rest of the recording.
    mutating func keepRecording() {
        isAsking = false
        keepsRecording = true
    }
}
