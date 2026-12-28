import Foundation

// How long a recording is, without its pauses.
struct RecordingClock: Equatable, Sendable {
    private var recorded: TimeInterval = 0
    private var runningSince: Date?

    init(startedAt start: Date) {
        runningSince = start
    }

    var isRunning: Bool { runningSince != nil }

    // Where a timer that knows nothing of pauses has to start counting.
    var timerStart: Date? { runningSince?.addingTimeInterval(-recorded) }

    func elapsed(at now: Date = .now) -> TimeInterval {
        recorded + (runningSince.map { max(0, now.timeIntervalSince($0)) } ?? 0)
    }

    mutating func pause(at now: Date = .now) {
        recorded = elapsed(at: now)
        runningSince = nil
    }

    mutating func resume(at now: Date = .now) {
        guard runningSince == nil else { return }
        runningSince = now
    }
}

struct ActiveRecording: Equatable, Sendable {
    enum Pause: Equatable, Sendable {
        case byUser
        // A phone call or another app has the microphone.
        case interrupted
    }

    let session: RecordingSession
    let url: URL
    var clock: RecordingClock
    var pause: Pause?

    // Only a meeting from the calendar has a name before it is over.
    var name: String? { session.candidate.hasOwnName ? session.name : nil }

    var activityState: RecordingActivityAttributes.ContentState {
        let phase: RecordingActivityAttributes.Phase = switch pause {
        case .byUser: .paused(after: clock.elapsed())
        case .interrupted: .interrupted(after: clock.elapsed())
        case nil: .recording(since: clock.timerStart ?? .now)
        }
        return .init(name: name, phase: phase)
    }
}

enum RecorderState: Equatable, Sendable {
    case idle
    case starting
    case recording(ActiveRecording)
    // What it was when it ended.
    case saving(ActiveRecording)
}

// Why a recording couldn't start, or left nothing behind.
enum RecordingProblem: LocalizedError, Equatable {
    case microphoneOff
    // iOS can only ask about the microphone while the app is open.
    case microphoneNotAsked
    case microphoneInUse
    case liveActivitiesOff
    case storageFull
    case nothingRecorded

    var title: String {
        switch self {
        case .microphoneOff, .microphoneNotAsked: "The Microphone Is Off"
        case .microphoneInUse, .liveActivitiesOff: "The Recording Didn’t Start"
        case .storageFull: "The iPhone Is Full"
        case .nothingRecorded: "Nothing Was Recorded"
        }
    }

    var errorDescription: String? {
        switch self {
        case .microphoneOff: "Allow Meeting Recorder to use the microphone in Settings, then start again."
        case .microphoneNotAsked: "Open Meeting Recorder once and start a recording there, so it can ask for the microphone."
        case .microphoneInUse: "Something else is using the microphone, such as a phone call. Start again when it’s done."
        case .liveActivitiesOff: "iOS only lets a recording start from here with a Live Activity. Turn on Live Activities for Meeting Recorder in Settings, or start in the app."
        case .storageFull: "There isn’t enough space for a recording. Free some up, then start again."
        case .nothingRecorded: "The recording was too short, or the microphone wasn’t available."
        }
    }

    // The app's page in Settings has the switch.
    var opensSettings: Bool { self == .microphoneOff }
}
