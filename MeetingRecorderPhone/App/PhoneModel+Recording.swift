import AVFoundation
import UIKit
import WidgetKit

// Starting, pausing and finishing a recording, from the app or from outside.
extension PhoneModel {
    var activeRecording: ActiveRecording? {
        if case let .recording(recording) = recorderState { return recording }
        return nil
    }

    // MARK: - Starting

    func recordTapped() {
        Task {
            do {
                try await startRecording()
            } catch {
                show(error)
            }
        }
    }

    // Returns once the microphone runs. Without the app in front, iOS only
    // allows this with a Live Activity.
    func startRecording() async throws {
        guard recorderState == .idle else { return }
        // The panel opens now, and everything slow from here on happens beside
        // the main thread, so that it opens smoothly.
        let candidate = self.candidate(at: .now)
        recorderState = .starting
        do {
            try await allowMicrophone()
            let isInFront = UIApplication.shared.applicationState != .background
            guard isInFront || RecordingActivityPresenter.isAllowed else { throw RecordingProblem.liveActivitiesOff }
            guard await Self.hasSpace(at: store.rootURL) else { throw RecordingProblem.storageFull }

            let now = Date.now
            let session = RecordingSession(candidate: candidate, startedAt: now)
            let url = try store.newRecordingURL(extension: PhoneRecorder.fileExtension, suffix: Self.recordingSuffix)
            let recording = ActiveRecording(session: session, url: url, clock: RecordingClock(startedAt: now))
            do {
                try await activity.start(recording.activityState)
            } catch where isInFront {
                // The app itself shows the recording too.
            }
            do {
                try await recorder.start(to: url)
            } catch {
                try? FileManager.default.removeItem(at: url)
                throw error
            }
            recorderState = .recording(recording)
            // Only there when the last recording came to nothing.
            if !ownNotes.isEmpty { saveOwnNotes() }
            announceStatus(isRecording: true)
        } catch {
            await activity.end()
            recorderState = .idle
            throw error
        }
    }

    private func allowMicrophone() async throws {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return
        case .denied: throw RecordingProblem.microphoneOff
        default:
            guard UIApplication.shared.applicationState != .background else { throw RecordingProblem.microphoneNotAsked }
            guard await AVAudioApplication.requestRecordPermission() else { throw RecordingProblem.microphoneOff }
        }
    }

    // Two hours need about 230 MB.
    @concurrent
    private nonisolated static func hasSpace(at url: URL) async -> Bool {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage else { return true }
        return free > 250_000_000
    }

    private func candidate(at now: Date) -> MeetingCandidate {
        MeetingCandidate(
            id: MeetingCandidate.manual.id,
            appName: "iPhone",
            bundleIdentifier: nil,
            processIdentifier: nil,
            trigger: .manual,
            event: settings.usesCalendar ? calendar.eventStarting(near: now) : nil
        )
    }

    // MARK: - While it runs

    func pauseRecording() async {
        guard activeRecording?.pause == nil else { return }
        pausing = Task { await recorder.pause() }
        await change { recording in
            recording.clock.pause()
            recording.pause = .byUser
        }
        await pausing?.value
    }

    func resumeRecording() async {
        // Its file has to be closed before the next one begins.
        await pausing?.value
        guard activeRecording?.pause != nil else { return }
        do {
            try await recorder.resume()
        } catch {
            // Unless it was stopped meanwhile.
            if activeRecording != nil { show(error) }
            return
        }
        notifier.withdrawPaused()
        await change { recording in
            recording.clock.resume()
            recording.pause = nil
        }
    }

    private func change(_ change: (inout ActiveRecording) -> Void) async {
        guard var recording = activeRecording else { return }
        change(&recording)
        recorderState = .recording(recording)
        await activity.update(recording.activityState)
    }

    func recorderReported(_ event: PhoneRecorder.Event) {
        guard let recording = activeRecording else { return }
        switch event {
        case .interrupted:
            guard recording.pause == nil else { return }
            let pausing = Task { await recorder.pause() }
            self.pausing = pausing
            Task {
                await change { recording in
                    recording.clock.pause()
                    recording.pause = .interrupted
                }
                await pausing.value
                if UIApplication.shared.applicationState != .active { notifier.paused() }
            }
        case .interruptionEnded:
            recorderBecameReachable()
        case .failed:
            Task { await stopRecording() }
        }
    }

    // iOS doesn't always say when an interruption is over, so coming back to
    // the app counts too. A pause the user made is theirs to end.
    func recorderBecameReachable() {
        Task {
            await pausing?.value
            guard activeRecording?.pause == .interrupted else { return }
            guard (try? await recorder.resume()) != nil, activeRecording?.pause == .interrupted else { return }
            notifier.withdrawPaused()
            await change { recording in
                recording.clock.resume()
                recording.pause = nil
            }
        }
    }

    // MARK: - Finishing

    func stopRecording() async {
        guard var recording = activeRecording else { return }
        recording.clock.pause()
        recorderState = .saving(recording)
        let saving = RecordingActivityAttributes.ContentState(name: recording.name, phase: .saving)
        async let shown: Void = activity.update(saving)
        let expected = recording.clock.elapsed()
        // iOS gives an app that isn't in front only moments once the microphone
        // is off, and joining the parts takes one.
        let time = UIApplication.shared.beginBackgroundTask(withName: "Save")
        defer { UIApplication.shared.endBackgroundTask(time) }
        let parts = await recorder.stop()
        notifier.withdrawPaused()

        savingOwnNotes?.cancel()
        let saved = await RecordingParts.join(parts)
        let hasRecorded = !saved.isEmpty
        let typed = Self.trimmed(ownNotes)
        for (index, file) in saved.enumerated() {
            // More than one only if they couldn't be joined.
            let session = index == 0
                ? recording.session
                : RecordingSession(candidate: recording.session.candidate, startedAt: file.startedAt)
            var job = Self.job(for: file, in: session)
            let isComplete = saved.count > 1
                || RecordingDurationValidator.isComplete(expected: expected, actual: file.duration ?? 0)
            if !isComplete { job.state = .failed(message: MeetingFailure(.partialRecording).message) }
            if index == 0 { job.ownNotes = typed }
            enqueue(job)
        }
        // Together with the new row, so the list and the panel move as one.
        recorderState = .idle
        if hasRecorded { ownNotes = "" } else { show(RecordingProblem.nothingRecorded) }
        announceStatus(isRecording: false)
        // Not before the queue that has them is on the disk.
        await savingQueue?.value
        RecordingParts.removeLeftovers(of: parts, keeping: saved)
        try? FileManager.default.removeItem(at: Self.ownNotesURL(for: recording.url))
        await shown
        await activity.end()
        await recorder.release()
        // Now there is something to be told about.
        if UIApplication.shared.applicationState == .active, notificationAccess == .notAsked { askForNotifications() }
    }

    // One that can't be read stays where it is and says so, because nobody can
    // tell what is in it.
    private static func job(for file: RecordingParts.File, in session: RecordingSession) -> ProcessingJob {
        let artifacts = RecordingArtifacts(combinedURL: file.url, microphoneURL: nil, systemURL: nil)
        var job = ProcessingJob(session: session, source: .recording(artifacts))
        if file.duration == nil { job.state = .failed(message: MeetingFailure(.partialRecording).message) }
        return job
    }

    // MARK: - Notes typed meanwhile

    // Beside the recording, so they are safe with it if the app ends here.
    func saveOwnNotes() {
        guard let recording = activeRecording else { return }
        savingOwnNotes?.cancel()
        savingOwnNotes = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            try? ownNotes.write(to: Self.ownNotesURL(for: recording.url), atomically: true, encoding: .utf8)
        }
    }

    static func ownNotesURL(for recording: URL) -> URL {
        recording.deletingPathExtension().appendingPathExtension("notes.txt")
    }

    static func trimmed(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    // MARK: - From outside the app

    func press(_ button: RecordingButton) async {
        switch button {
        case .pause: await pauseRecording()
        case .resume: await resumeRecording()
        case .stop: await stopRecording()
        }
    }

    // The control shows its state again after this, so a recording that
    // didn't start leaves it off.
    func setRecording(_ isOn: Bool) async {
        if isOn {
            do {
                try await startRecording()
            } catch {
                show(error)
            }
        } else {
            await stopRecording()
        }
    }

    private func announceStatus(isRecording: Bool) {
        RecordingStatus.set(isRecording)
        ControlCenter.shared.reloadControls(ofKind: RecordingControl.kind)
    }

    func show(_ error: any Error) {
        let problem = error as? RecordingProblem
        alert = PhoneAlert(
            title: problem?.title ?? "The Recording Didn’t Start",
            message: error.localizedDescription,
            opensSettings: problem?.opensSettings ?? false
        )
    }

    // MARK: - After a crash

    static let recordingSuffix = RecordingParts.suffix

    // A recording nobody finished: iOS ended the app, or it crashed. All that
    // was recorded until then is in its files.
    func recoverRecordings() {
        let known = Set(queue.jobs.flatMap(\.audioURLs).map(\.lastPathComponent))
        let files = (try? FileManager.default.contentsOfDirectory(
            at: store.recordingsURL,
            includingPropertiesForKeys: [.creationDateKey]
        )) ?? []
        // Read now, because the next recording may begin before the last of
        // these is joined.
        let unfinished = RecordingParts.unfinished(in: files, known: known).map { parts in
            (parts, try? String(contentsOf: Self.ownNotesURL(for: RecordingParts.first(of: parts[0])), encoding: .utf8))
        }
        let done = Set(unfinished.map { Self.ownNotesURL(for: RecordingParts.first(of: $0.0[0])) }.map(\.lastPathComponent))
        for url in files where url.lastPathComponent.hasSuffix(".notes.txt") && !done.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
        saveQueue()
        guard !unfinished.isEmpty else { return }
        Task {
            for (parts, typed) in unfinished { await recover(parts, typed: typed) }
        }
    }

    private func recover(_ parts: [URL], typed: String?) async {
        let saved = await RecordingParts.join(parts)
        for (index, file) in saved.enumerated() {
            let candidate = MeetingCandidate(
                id: MeetingCandidate.recoveredPrefix + file.url.lastPathComponent,
                appName: "iPhone",
                bundleIdentifier: nil,
                processIdentifier: nil,
                trigger: .manual
            )
            var job = Self.job(for: file, in: RecordingSession(candidate: candidate, startedAt: file.startedAt))
            if index == 0 { job.ownNotes = typed.flatMap(Self.trimmed) }
            enqueue(job)
        }
        await savingQueue?.value
        RecordingParts.removeLeftovers(of: parts, keeping: saved)
        try? FileManager.default.removeItem(at: Self.ownNotesURL(for: RecordingParts.first(of: parts[0])))
    }
}
