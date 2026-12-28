import Foundation

// What the library says about a meeting that isn't finished: why, what to do
// about it, or how far it is.
struct UnfinishedMeeting: Equatable, Sendable {
    let headline: String
    let explanation: String
    // Only while there is something to measure.
    var progress: Double?
    var fix: MeetingFailure.Fix?
    // Nil while the app is still working on it, and before there is a key,
    // because then signing in comes first.
    var retryTitle: String?

    init(_ job: ProcessingJob, hasAPIKey: Bool = true) {
#if os(macOS)
        let later = "You can go on working. It appears here when it’s done."
#else
        let later = "You can use other apps. It appears here when it’s done."
#endif
        switch job.state {
        case .queued:
            headline = "Waiting"
            explanation = "It’s next once the meetings before it are done."
        case let .transcribing(progress):
            headline = "Transcribing"
            explanation = later
            self.progress = progress
        case .analyzing:
            headline = "Writing notes"
            explanation = later
        case let .failed(message):
            let failure = MeetingFailure(message: message)
            let hasRecording = job.audioURL != nil
            if failure.kind == .partialRecording {
                headline = "Only part was recorded"
                explanation = "The recording stopped early. The part until then is safe."
            } else {
                headline = hasRecording ? "Not transcribed yet" : "Not imported yet"
                explanation = "\(failure.reason)." + (hasRecording ? " The recording is safe." : "")
            }
            fix = hasAPIKey ? failure.fix : .signIn
            retryTitle = hasAPIKey ? failure.retryTitle : nil
        }
    }

    // The same in a word or two, for its row in the list.
    static func shortStatus(_ job: ProcessingJob) -> String {
        switch job.state {
        case .queued: "Waiting"
        case let .transcribing(progress): Percentage.text(progress)
        case .analyzing: "Writing notes"
        case let .failed(message): MeetingFailure(message: message).reason
        }
    }
}
