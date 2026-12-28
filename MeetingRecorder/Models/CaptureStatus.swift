import Foundation

// What a running recording hears, and what keeps it from hearing more.
struct CaptureStatus: Equatable, Sendable {
    enum MicrophoneProblem: Equatable, Sendable {
        case unavailable
        case permissionDenied
        case lost
        // The chosen one isn't connected, so the system default records.
        case fallback
    }

    enum CallAudioProblem: Equatable, Sendable {
        case reconnecting
        // Only silence arrives, whatever plays. That's how macOS keeps the
        // call from an app that isn't allowed to record it.
        case silent
        case lost
    }

    // The microphone in use, as macOS calls it.
    var microphoneName: String?
    var microphone: MicrophoneProblem?
    var callAudio: CallAudioProblem?
    // Whether macOS lets the call through at all. Unknown until something has
    // been heard, or a test has shown that nothing can be.
    var hearsCall: Bool?
}

// What the recording hears of the user's own side.
enum MicrophoneState: Equatable, Sendable {
    case on
    // On, but it isn't the one the user chose.
    case fallback
    case off
    case disconnected
    case missing
    case notAllowed

    // Someone who switched their microphone off doesn't need to hear that it
    // is also unplugged.
    init(included: Bool, problem: CaptureStatus.MicrophoneProblem?) {
        guard included else {
            self = .off
            return
        }
        switch problem {
        case .lost: self = .disconnected
        case .unavailable: self = .missing
        case .permissionDenied: self = .notAllowed
        case .fallback: self = .fallback
        case nil: self = .on
        }
    }

    var isRecorded: Bool { self == .on || self == .fallback }

    // It should be recording and isn't, which the user has to know about.
    var hasProblem: Bool { !isRecorded && self != .off }

    // The line under the microphone in the menu; nil when it's simply on.
    var note: String? {
        switch self {
        case .on: nil
        case .fallback: "Yours isn’t connected, using the default"
        case .off: "Your voice isn’t being recorded"
        case .disconnected: "Disconnected, only call audio is recorded"
        case .missing: "None connected, only call audio is recorded"
        case .notAllowed: "Not allowed, only call audio is recorded"
        }
    }
}

// What the recording hears of everyone else.
enum CallAudioState: Equatable, Sendable {
    case on
    // For a moment, after headphones came or went.
    case reconnecting
    case off
    case silent
    case lost

    init(included: Bool, problem: CaptureStatus.CallAudioProblem?) {
        guard included else {
            self = .off
            return
        }
        switch problem {
        case .reconnecting: self = .reconnecting
        case .silent: self = .silent
        case .lost: self = .lost
        case nil: self = .on
        }
    }

    var isRecorded: Bool { self == .on }

    var hasProblem: Bool { self == .silent || self == .lost }

    var note: String? {
        switch self {
        case .on: nil
        case .reconnecting: "Reconnecting…"
        case .off: "The others aren’t being recorded"
        case .silent: "Not allowed, only your voice is recorded"
        case .lost: "Disconnected, only your voice is recorded"
        }
    }

    // What can be done about it.
    var fix: MeetingFailure.Fix? { self == .silent ? .allowSystemAudio : nil }
}

// Both sides of a call.
struct CallSides: Equatable, Sendable {
    var microphone = MicrophoneState.on
    var callAudio = CallAudioState.on

    // One of them should be recorded and isn't.
    var hasProblem: Bool { microphone.hasProblem || callAudio.hasProblem }

    // Something has gone missing since.
    func hasNewProblem(since before: CallSides) -> Bool {
        (microphone.hasProblem && microphone != before.microphone)
            || (callAudio.hasProblem && callAudio != before.callAudio)
    }

    // Which side isn't recorded, for a place with a single line. Nil while
    // both are.
    var missing: String? {
        switch (microphone.isRecorded, callAudio) {
        case (true, .on): nil
        case (false, .on): microphone.note
        case (_, .reconnecting): "Reconnecting call audio…"
        case (true, .off): "Call audio isn’t being recorded"
        case (true, .silent), (true, .lost): "No call audio, only your voice is recorded"
        case (false, .off), (false, .silent), (false, .lost): "Nothing is being recorded"
        }
    }

    // The same as a symbol, for a place with room for one. What should be
    // recorded comes before what the user switched off.
    var missingSymbol: String? {
        if microphone.hasProblem { return "microphone.slash.fill" }
        if callAudio.hasProblem { return "speaker.slash.fill" }
        if microphone == .off { return "microphone.slash.fill" }
        return callAudio == .off ? "speaker.slash.fill" : nil
    }
}
