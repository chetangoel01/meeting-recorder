import Foundation

// What the words call the device the app runs on.
enum Device {
#if os(macOS)
    static let name = "This Mac"
    static let settingsTitle = "Open System Settings…"
#else
    static let name = "This iPhone"
    static let settingsTitle = "Open Settings…"
#endif
}

// Why a meeting isn't finished, in words for the person who recorded it, and
// the one step that fixes it. The queue stores failures as text, so this
// reads that text back, including the raw messages version 0.7 saved.
struct MeetingFailure: Equatable, Sendable {
    // Something only the user can change. Each one opens the place where
    // that happens.
    enum Fix: String, CaseIterable, Sendable {
        case signIn
        case updateAPIKey
        case addCredits
        case changeKeyLimit
        case chooseModel
        case allowSystemAudio
        case allowMicrophone

        var title: String {
            switch self {
            case .signIn: "Sign In to OpenRouter…"
            case .updateAPIKey: "Update API Key…"
            case .addCredits: "Add Credits…"
            case .changeKeyLimit: "Change Key Limit…"
            case .chooseModel: "Choose a Model…"
            case .allowSystemAudio, .allowMicrophone: Device.settingsTitle
            }
        }
    }

    enum Kind: Equatable, Sendable {
        case keyRejected
        case keyMissing
        case keyLimit
        case outOfCredits
        case timedOut
        case busy
        case serviceDown
        case offline
        case unreachable
        case modelUnavailable
        case noSpeech
        case unreadableAudio
        // Capture broke off mid-meeting; what was recorded until then is safe.
        case partialRecording
        case other(String)

        static let known: [Kind] = [
            .keyRejected, .keyMissing, .keyLimit, .outOfCredits, .timedOut, .busy, .serviceDown,
            .offline, .unreachable, .modelUnavailable, .noSpeech, .unreadableAudio, .partialRecording,
        ]
    }

    let kind: Kind

    init(_ kind: Kind) {
        self.kind = kind
    }

    // A few words that also read well after "because".
    var reason: String {
        switch kind {
        case .keyRejected: "OpenRouter didn’t accept the API key"
        case .keyMissing: "You aren’t signed in to OpenRouter"
        case .keyLimit: "The API key has reached its spending limit"
        case .outOfCredits: "OpenRouter is out of credits"
        case .timedOut: "OpenRouter took too long to answer"
        case .busy: "OpenRouter has too many requests right now"
        case .serviceDown: "OpenRouter isn’t working right now"
        case .offline: "\(Device.name) is offline"
        case .unreachable: "OpenRouter couldn’t be reached"
        case .modelUnavailable: "OpenRouter doesn’t offer the chosen model"
        case .noSpeech: "No speech was found in the recording"
        case .unreadableAudio: "The audio is empty or can’t be read"
        case .partialRecording: "Only part of the call was recorded"
        case let .other(text): text
        }
    }

    var reasonAfterBecause: String {
        guard case .other = kind else {
            return reason.hasPrefix("OpenRouter") ? reason : reason.prefix(1).lowercased() + reason.dropFirst()
        }
        return reason
    }

    var fix: Fix? {
        switch kind {
        case .keyRejected: .updateAPIKey
        case .keyMissing: .signIn
        case .keyLimit: .changeKeyLimit
        case .outOfCredits: .addCredits
        case .modelUnavailable: .chooseModel
        case .timedOut, .busy, .serviceDown, .offline, .unreachable, .noSpeech, .unreadableAudio,
             .partialRecording, .other: nil
        }
    }

    // Another key may be all it takes.
    var isAboutTheKey: Bool {
        switch kind {
        case .keyRejected, .keyMissing, .keyLimit: true
        default: false
        }
    }

    // Nothing has been tried with half a recording, so there is nothing to
    // try again: the user decides whether it's worth transcribing.
    var retryTitle: String {
        kind == .partialRecording ? "Transcribe Anyway" : "Try Again"
    }
}

// MARK: - Reading and writing

extension MeetingFailure {
    // What the queue stores for this failure.
    var message: String { reason }

    init(message: String) {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if let known = Kind.known.first(where: { MeetingFailure($0).reason == text }) {
            self.init(known)
            return
        }
        // Notes that failed on the Mac can be read on the iPhone.
        if ["This Mac is offline", "This iPhone is offline"].contains(text) {
            self.init(.offline)
            return
        }
        if let status = Self.statusCode(in: text) {
            self.init(status: status, message: text)
            return
        }
        let lowered = text.lowercased()
        func says(_ phrases: String...) -> Bool { phrases.contains { lowered.contains($0) } }
        if says(
            "partial audio was kept", "audio capture stopped", "audio samples stopped",
            "audio writer stopped", "audio sample could not"
        ) {
            self.init(.partialRecording)
        } else if says("api key") {
            self.init(.keyMissing)
        } else if says("timed out") {
            self.init(.timedOut)
        } else if says("internet connection appears to be offline") {
            self.init(.offline)
        } else if says("could not be found", "could not connect", "connection was lost") {
            self.init(.unreachable)
        } else if says("empty transcript") {
            self.init(.noSpeech)
        } else if says("empty or unreadable") {
            self.init(.unreadableAudio)
        } else {
            self.init(.other(Self.firstSentence(of: text)))
        }
    }

    init(status: Int, message: String) {
        switch status {
        case 401:
            self.init(.keyRejected)
        case 402:
            self.init(.outOfCredits)
        // OpenRouter answers 403 when a key or budget has spent its limit,
        // and also for guardrails, which only its own text explains.
        case 403 where message.lowercased().contains("limit"):
            self.init(.keyLimit)
        case 404:
            self.init(.modelUnavailable)
        case 408, 504:
            self.init(.timedOut)
        case 429:
            self.init(.busy)
        case 500...:
            self.init(.serviceDown)
        default:
            let detail = message.replacingOccurrences(
                of: #"^OpenRouter returned \d{3}:?\.?\s*"#,
                with: "",
                options: .regularExpression
            )
            self.init(.other(detail.isEmpty ? "OpenRouter couldn’t process the request" : Self.firstSentence(of: detail)))
        }
    }

    private static func statusCode(in text: String) -> Int? {
        guard let match = text.range(of: #"^OpenRouter returned \d{3}"#, options: .regularExpression) else { return nil }
        return Int(text[match].suffix(3))
    }

    // Raw errors run to several sentences; one line has room for the first.
    private static func firstSentence(of text: String) -> String {
        guard let end = text.range(of: #"[.!?](\s|$)|\n"#, options: .regularExpression) else { return text }
        let sentence = text[..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return sentence.isEmpty ? text : sentence
    }
}

extension MeetingFailure {
    init(_ error: any Error) {
        switch error {
        case let TranscriptionError.server(statusCode, message):
            self.init(status: statusCode, message: message)
        case TranscriptionError.emptyTranscript:
            self.init(.noSpeech)
        case ProcessingError.missingAPIKey:
            self.init(.keyMissing)
        case RecordingError.captureInterrupted, RecordingError.durationMismatch:
            self.init(.partialRecording)
        case let error as URLError:
            switch error.code {
            case .timedOut:
                self.init(.timedOut)
            case .notConnectedToInternet, .dataNotAllowed:
                self.init(.offline)
            default:
                self.init(.unreachable)
            }
        default:
            self.init(message: error.localizedDescription)
        }
    }
}

// MARK: - What can stop a recording

// Why a recording couldn't start, or ended with nothing to show.
enum CaptureProblem: Equatable, Sendable {
    case systemAudioOff
    case noCallAudio
    case nothingRecorded
    // The pieces are on disk; the next launch puts them together.
    case notFinished
    // It didn't start, for a reason in macOS's own words.
    case other(String)

    var title: String {
        switch self {
        case .systemAudioOff: "Can’t Record Yet"
        case .noCallAudio, .other: "Recording Didn’t Start"
        case .nothingRecorded: "Nothing Was Recorded"
        case .notFinished: "Recording Not Finished"
        }
    }

    // Beside the camera there is room for a few words.
    var shortTitle: String {
        switch self {
        case .systemAudioOff: "Can’t record yet"
        case .noCallAudio, .other: "Didn’t start"
        case .nothingRecorded: "Nothing recorded"
        case .notFinished: "Not finished"
        }
    }

    var shortDetail: String {
        switch self {
        case .systemAudioOff: "System audio is off"
        case .noCallAudio, .nothingRecorded: "No call audio arrived"
        case .notFinished: "The audio is safe"
        case let .other(text): text
        }
    }

    var explanation: String {
        switch self {
        case .systemAudioOff:
            "Allow system audio recording in System Settings, then start again."
        case .noCallAudio, .nothingRecorded:
            "No call audio arrived from macOS. Try starting again."
        case .notFinished:
            "The audio is safe, but couldn’t be put together. That happens the next time you open Meeting Recorder."
        case let .other(text):
            text
        }
    }

    var fix: MeetingFailure.Fix? {
        self == .systemAudioOff ? .allowSystemAudio : nil
    }
}

extension CaptureProblem {
    init(startError error: any Error) {
        switch error {
        case RecordingError.systemAudioNotAllowed: self = .systemAudioOff
        case RecordingError.noAudioCaptured: self = .noCallAudio
        default: self = .other(error.localizedDescription)
        }
    }

    // For a recording that left nothing to transcribe: its pieces couldn't be
    // put together, or there are none.
    init(stopError error: any Error) {
        if case RecordingError.mergeFailed = error {
            self = .notFinished
        } else {
            self = .nothingRecorded
        }
    }
}
