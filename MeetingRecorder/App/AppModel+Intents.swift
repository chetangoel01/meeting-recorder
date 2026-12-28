import Foundation

// Recording from Spotlight, Shortcuts, Siri and Control Center. They wait for
// the outcome and tell it, unlike a click, which the overlay answers.
extension AppModel {
    func startRecordingAndWait() async throws -> RecordingAnswer {
        // The intent may be what opened the app.
        start()
        if case let .recording(session) = phase { return .alreadyRecording(session) }
        // The meeting before may still be on its way to disk.
        await captureSettles()
        startManualRecording()
        await captureSettles()
        switch phase {
        case let .recording(session):
            return .started(session)
        case .preparing:
            return .starting
        case let .cannotRecord(problem):
            throw problem
        case .saving:
            throw CaptureProblem.other("The last recording is still being saved. Try again in a moment.")
        case .idle, .prompt, .saved:
            throw CaptureProblem.other("The recording ended right after it started.")
        }
    }

    func stopRecordingAndWait() async throws -> RecordingAnswer {
        start()
        if case .preparing = phase { await captureSettles() }
        guard case let .recording(session) = phase else { return phase.isBusy ? .saving : .notRecording }
        stopRecording()
        await captureSettles()
        if case .saving = phase { return .saving }
        if case let .cannotRecord(problem) = phase { throw problem }
        guard let job = processingQueue.jobs.last(where: { $0.session == session }) else {
            throw CaptureProblem.other("The recording couldn’t be finished.")
        }
        if let failure = job.failure { return .unfinished(failure) }
        return hasAPIKey ? .saved(next: nextStep) : .unfinished(MeetingFailure(.keyMissing))
    }

    // The control in Control Center shows the outcome by itself. Why it can't
    // record, the overlay says.
    func setRecording(_ isOn: Bool) async {
        _ = try? await (isOn ? startRecordingAndWait() : stopRecordingAndWait())
    }

    private func captureSettles() async {
        let deadline = ContinuousClock.now + .seconds(10)
        while phase.isBusy, !Task.isCancelled, .now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}
