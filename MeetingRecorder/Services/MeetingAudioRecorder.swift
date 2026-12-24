import Accelerate
import AudioToolbox
import AVFoundation
import CoreMedia
import Foundation
import OSLog

enum RecordingError: LocalizedError {
    case alreadyRecording
    case couldNotCreateRecording
    // Nobody answered when macOS asked.
    case systemAudioNotAllowed
    case noAudioCaptured
    case captureInterrupted(String)
    case durationMismatch(expected: TimeInterval, actual: TimeInterval)
    case exportFailed(String)
    case mergeFailed(String)

    var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            return "A recording is already in progress."
        case .couldNotCreateRecording:
            return "The recording output could not be created."
        case .systemAudioNotAllowed:
            return "System audio recording is required to record other participants."
        case .noAudioCaptured:
            return "Recording stopped because no call audio was arriving."
        case let .captureInterrupted(message):
            return "Recording stopped when audio capture failed: \(message) Partial audio was kept."
        case let .durationMismatch(expected, actual):
            return "The saved audio is only \(Self.duration(actual)) of a \(Self.duration(expected)) recording. Partial audio was kept."
        case let .exportFailed(reason):
            return "The captured meeting could not be converted to an audio file: \(reason)"
        case let .mergeFailed(reason):
            return "The captured audio could not be merged (\(reason)). Every segment was kept and will be recovered the next time Meeting Recorder opens."
        }
    }

    private static func duration(_ value: TimeInterval) -> String {
        let seconds = max(0, Int(value.rounded()))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

struct RecordingDurationValidator {
    static func isComplete(expected: TimeInterval, actual: TimeInterval) -> Bool {
        guard expected >= 15 else { return actual >= max(1, expected - 3) }
        let permittedShortfall = max(8, expected * 0.03)
        return actual + permittedShortfall >= expected
    }
}

// The combined file is the retained recording; the per-source tracks share its
// timeline origin and exist only to attribute transcript lines to Me or Them.
struct RecordingArtifacts: Equatable, Codable, Sendable {
    let combinedURL: URL
    let microphoneURL: URL?
    let systemURL: URL?

    var trackURLs: [URL] {
        [microphoneURL, systemURL].compactMap { $0 }
    }
}

// Records the call and the microphone side by side. Each side has an input of
// its own, so when one breaks off (headphones that come or go, sleep, a device
// that stalls) only that one starts over and the other goes on.
@MainActor
final class MeetingAudioRecorder {
    typealias FailureHandler = @MainActor @Sendable (any Error) -> Void
    typealias StatusHandler = @MainActor @Sendable (CaptureStatus) -> Void

    private static let logger = Logger(
        subsystem: "com.chetangoel.MeetingRecorder",
        category: "Capture"
    )

    private let store: TranscriptStore
    private let inputs: any AudioInputs
    private let reconnectPause: Duration
    private var captureOutput: SegmentedAudioCapture?
    private var workDirectory: URL?
    private var healthTask: Task<Void, Never>?
    private var captureFailure: (any Error)?
    private var isStopping = false
    private var hasStarted = false

    private var callRecovery: Task<Void, Never>?
    private var callTest: Task<Void, Never>?
    private var callSilence = CallSilencePolicy(start: .now)

    private var microphoneStart: Task<Void, Never>?
    private var microphonePolicy = MicrophoneHealthPolicy()
    private var openedMicrophone: MicrophoneInput.Opened?
    private var preferredMicrophoneID = ""
    private var microphoneAuthorized = false
    private var microphoneHasRecorded = false
    private var microphoneAvailable = false {
        didSet { if microphoneAvailable { microphoneHasRecorded = true } }
    }

    private var status = CaptureStatus() {
        didSet { if status != oldValue { statusHandler?(status) } }
    }
    private(set) var recoverableURL: URL?
    private(set) var lastArtifacts: RecordingArtifacts?
    var failureHandler: FailureHandler?
    var statusHandler: StatusHandler?

    init(store: TranscriptStore, inputs: any AudioInputs = MacAudioInputs(), reconnectPause: Duration = .seconds(2)) {
        self.store = store
        self.inputs = inputs
        self.reconnectPause = reconnectPause
        inputs.routeHandler = { [weak self] in self?.routeMayHaveChanged() }
    }

    var isRecording: Bool { captureOutput != nil }

    // The loudest sound recorded from either side since the last call.
    func takePeakLevel() -> Float { captureOutput?.takePeakLevel() ?? 0 }

    // Exposed so the launch-time orphan sweep can never mistake the live
    // recording's segment directory for a leftover from a crash.
    var activeWorkDirectory: URL? { workDirectory }

    func setMicrophoneIncluded(_ included: Bool) {
        captureOutput?.setIncluded(included, source: .microphone)
    }

    func setSystemAudioIncluded(_ included: Bool) {
        captureOutput?.setIncluded(included, source: .system)
    }

    struct MicrophoneDevice: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
    }

    // Attached input devices, deduplicated by uniqueID — Continuity
    // microphones can be listed twice by the discovery session.
    nonisolated static func availableMicrophones() -> [MicrophoneDevice] {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        var seen = Set<String>()
        return session.devices.compactMap { device in
            guard seen.insert(device.uniqueID).inserted else { return nil }
            return MicrophoneDevice(id: device.uniqueID, name: device.localizedName)
        }
    }

    // MARK: - Starting

    // Call audio is the spine of a recording: it has to arrive before the
    // recording counts as started. The microphone is optional: none connected,
    // a denied permission, or a device that doesn't open all leave a recording
    // of the call alone, and the status says so. Returns when it began.
    @discardableResult
    func start(candidate: MeetingCandidate, microphoneID: String = "") async throws -> Date {
        guard !isRecording else { throw RecordingError.alreadyRecording }

        try store.prepareDirectories()
        let workDirectory = store.recordingsURL.appending(
            path: "\(RecordingRecovery.workDirectoryPrefix)\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)

        let output = SegmentedAudioCapture(workDirectory: workDirectory) { [weak self] error in
            Task { @MainActor in
                guard let self, self.workDirectory == workDirectory else { return }
                self.captureDidFail(error)
            }
        }
        self.workDirectory = workDirectory
        captureOutput = output
        preferredMicrophoneID = microphoneID
        // A new session must never inherit the previous one's audio: a failed
        // stop falls back to these, and Retry would transcribe the wrong meeting.
        recoverableURL = nil
        lastArtifacts = nil

        do {
            Self.logger.info("Starting direct audio capture for \(candidate.appName, privacy: .public)")
            // The microphone goes first. A headset changes how it plays when
            // its microphone opens, and the call's side would start over.
            microphoneAuthorized = inputs.microphoneAuthorized
            if microphoneAuthorized {
                openMicrophone(output)
                _ = try await microphoneArrives(in: output, within: .milliseconds(1500))
            }
            // macOS may ask the user here.
            try await openCall(output)
            output.begin()
            let beginning = Date.now

            microphoneAvailable = try await microphoneArrives(in: output, within: .seconds(3))
            if let failure = output.failure { throw failure }
            hasStarted = true
            updateStatus(output)
            startHealthMonitor()
            Self.logger.info(
                "Call audio flowing; microphone \(self.microphoneAvailable ? "flowing" : "unavailable", privacy: .public) (authorized: \(self.microphoneAuthorized, privacy: .public))"
            )
            return beginning
        } catch {
            Self.logger.error("Capture startup failed: \(error.localizedDescription, privacy: .public)")
            await cancel()
            throw error
        }
    }

    // False when there is none, or nothing arrives in time.
    private func microphoneArrives(in output: SegmentedAudioCapture, within time: Duration) async throws -> Bool {
        let deadline = ContinuousClock.now + time
        while !output.hasReceived(.microphone) {
            guard microphoneStart != nil || openedMicrophone != nil, ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    // MARK: - Watching

    private func startHealthMonitor(after pause: Duration = .zero) {
        healthTask?.cancel()
        healthTask = Task { [weak self] in
            var pause = pause
            while true {
                do { try await Task.sleep(for: pause) } catch { return }
                await self?.checkInputs()
                pause = .seconds(2)
            }
        }
    }

    // Nothing arrives from headphones that are gone, so every second counts.
    // But macOS changes one thing after the other, and this waits for the last.
    private func routeMayHaveChanged() {
        guard let captureOutput, isLive(captureOutput) else { return }
        startHealthMonitor(after: .milliseconds(300))
    }

    // Call-audio writer errors are fatal (disk full, file system). Anything
    // else that breaks off only concerns its own side.
    func checkInputs() async {
        guard let output = captureOutput, isLive(output) else { return }
        let callMoved = callRecovery == nil ? await inputs.systemRouteChanged() : false
        let microphoneMoved = microphoneStart == nil ? await inputs.microphoneRouteChanged() : false
        guard isLive(output) else { return }
        if let failure = output.failure {
            captureDidFail(failure)
            return
        }
        // The microphone first, as at the start.
        checkMicrophone(output, routeChanged: microphoneMoved)
        checkCall(output, routeChanged: callMoved)
        updateStatus(output)
    }

    // This session still records.
    private func isLive(_ output: SegmentedAudioCapture) -> Bool {
        captureOutput === output && hasStarted && !isStopping && captureFailure == nil
    }

    private func updateStatus(_ output: SegmentedAudioCapture) {
        guard isLive(output) else { return }
        var status = status
        // While it's being reconnected, it's still the same one.
        if let openedMicrophone { status.microphoneName = openedMicrophone.name }
        status.microphone = if !microphoneAuthorized {
            .permissionDenied
        } else if !microphoneAvailable {
            microphoneHasRecorded ? .lost : .unavailable
        } else {
            openedMicrophone?.isFallback == true ? .fallback : nil
        }
        if callRecovery == nil { status.callAudio = callSilence.isDeaf ? .silent : nil }
        if callSilence.isDeaf {
            status.hearsCall = false
        } else if output.lastSound(from: .system) != nil {
            status.hearsCall = true
        }
        self.status = status
    }

    // MARK: - The call's side

    private func checkCall(_ output: SegmentedAudioCapture, routeChanged: Bool) {
        guard callRecovery == nil else { return }
        if routeChanged {
            reconnectCall(output, reason: "another output is in use")
        } else if output.isStalled(.system, maximumSilence: 8) {
            reconnectCall(output, reason: "nothing arrives")
        } else {
            callSilence.heardSound(at: output.lastSound(from: .system))
            if callSilence.isTestDue(at: .now) { testCall() }
        }
    }

    // The gap stays silent in the finished recording. When the call can't be
    // brought back, the user's own voice is still worth recording.
    private func reconnectCall(_ output: SegmentedAudioCapture, reason: String) {
        guard callRecovery == nil, isLive(output) else { return }
        Self.logger.error("Call audio interrupted (\(reason, privacy: .public)); reconnecting")
        callTest?.cancel()
        callTest = nil
        if status.callAudio == nil { status.callAudio = .reconnecting }
        callRecovery = Task { [weak self, reconnectPause] in
            for attempt in 1... {
                if attempt > 1 {
                    // After 2 and 4 seconds, then twice a minute.
                    let pause = reconnectPause * (attempt <= Self.quickAttempts ? attempt - 1 : 15)
                    do { try await Task.sleep(for: pause) } catch { return }
                }
                guard let self, !Task.isCancelled else { return }
                do {
                    _ = try await self.microphoneArrives(in: output, within: .milliseconds(1500))
                    try await self.openCall(output)
                    guard !Task.isCancelled, self.isLive(output) else { return }
                    self.callRecovery = nil
                    self.updateStatus(output)
                    Self.logger.info("Call audio restored")
                    return
                } catch {
                    guard !Task.isCancelled, self.isLive(output) else { return }
                    Self.logger.error("Call audio didn't come back: \(error.localizedDescription, privacy: .public)")
                    guard attempt >= Self.quickAttempts else { continue }
                    guard self.microphoneAvailable else {
                        self.captureDidFail(AudioCaptureError.callLost(error.localizedDescription))
                        return
                    }
                    self.status.callAudio = .lost
                }
            }
        }
    }

    private static let quickAttempts = 3

    private func openCall(_ output: SegmentedAudioCapture) async throws {
        output.reset(.system)
        do {
            try await inputs.startSystem(output: output)
            try await output.waitForSamples(from: .system, timeout: 10)
            callSilence.reopened(at: .now)
        } catch {
            // Whoever cancelled this has other plans for the input.
            if !Task.isCancelled { inputs.stopSystem() }
            throw error
        }
    }

    // Finds out whether anything of the call can get through. A tap can also
    // go deaf in the middle of a long call, and a new one hears again, so that
    // is tried before anyone hears about it.
    func testCall() {
        guard let output = captureOutput, isLive(output), callRecovery == nil, callTest == nil else { return }
        callTest = Task { [weak self, inputs] in
            let tone: @Sendable () async -> Bool = { await inputs.playTestTone() }
            var heard = await output.hears(tone: tone)
            guard let self, !Task.isCancelled, self.isLive(output) else { return }
            if heard == false {
                do {
                    try await self.openCall(output)
                } catch {
                    guard !Task.isCancelled, self.isLive(output) else { return }
                    self.callTest = nil
                    self.reconnectCall(output, reason: error.localizedDescription)
                    return
                }
                heard = await output.hears(tone: tone)
                guard !Task.isCancelled, self.isLive(output) else { return }
            }
            self.callTest = nil
            // A tone that can't be played changes nothing.
            self.callSilence.tested(heard: heard ?? !self.callSilence.isDeaf, at: .now)
            if self.callSilence.isDeaf {
                Self.logger.error("The call's audio is silent, whatever plays")
            }
            self.updateStatus(output)
        }
    }

    // MARK: - The microphone's side

    // Picked in Settings, maybe in the middle of a meeting.
    func selectMicrophone(_ id: String) {
        guard let output = captureOutput, !isStopping, preferredMicrophoneID != id else { return }
        preferredMicrophoneID = id
        microphonePolicy = MicrophoneHealthPolicy()
        if microphoneAuthorized { openMicrophone(output) }
    }

    private func openMicrophone(_ output: SegmentedAudioCapture) {
        microphoneStart?.cancel()
        output.reset(.microphone)
        microphoneStart = Task { [weak self, inputs, preferredMicrophoneID] in
            var opened: MicrophoneInput.Opened?
            do {
                opened = try await inputs.startMicrophone(output: output, preferredID: preferredMicrophoneID)
            } catch {
                Self.logger.error("Microphone unavailable: \(error.localizedDescription, privacy: .public)")
            }
            guard let self, !Task.isCancelled, self.captureOutput === output else { return }
            self.microphoneStart = nil
            self.openedMicrophone = opened
            if opened == nil { self.microphoneAvailable = false }
            self.updateStatus(output)
        }
    }

    // Decided by MicrophoneHealthPolicy: a stall or an unwritable segment gets
    // a restart, then the recording goes on with the call alone until the
    // microphone comes back.
    private func checkMicrophone(_ output: SegmentedAudioCapture, routeChanged: Bool) {
        guard microphoneStart == nil else { return }
        let authorized = inputs.microphoneAuthorized
        if authorized != microphoneAuthorized || (authorized && routeChanged) {
            microphoneAuthorized = authorized
            microphonePolicy = MicrophoneHealthPolicy()
            if authorized {
                openMicrophone(output)
            } else {
                inputs.stopMicrophone()
                output.reset(.microphone)
                microphoneAvailable = false
            }
            return
        }
        guard authorized else { return }
        let writerFailure = output.writerFailure(for: .microphone)
        let observation = MicrophoneHealthPolicy.Observation(
            available: microphoneAvailable,
            stalled: output.isStalled(.microphone, maximumSilence: 8),
            writerFailed: writerFailure != nil,
            hasReceivedSamples: output.hasReceived(.microphone),
            now: .now
        )
        let problem = writerFailure.map { "microphone segment could not be written: \($0.localizedDescription)" }
            ?? "microphone stopped arriving"
        switch microphonePolicy.evaluate(observation) {
        case .restart:
            Self.logger.error("\(problem, privacy: .public); opening it again")
            openMicrophone(output)
        case .degrade:
            Self.logger.error("\(problem, privacy: .public); continuing with call audio only")
            microphoneAvailable = false
        case .resume:
            Self.logger.info("Microphone samples resumed")
            microphoneAvailable = true
        case .none:
            break
        }
    }

#if DEBUG
    func simulateInterruption() {
        guard let captureOutput else { return }
        openMicrophone(captureOutput)
        reconnectCall(captureOutput, reason: "simulated interruption")
    }
#endif

    // MARK: - Stopping

    // The inputs may be busy: macOS may be asking the user, or a headset may
    // be connecting. So they are only told to stop, and nothing waits for it.
    private func stopInputs() {
        isStopping = true
        for task in [healthTask, callRecovery, callTest, microphoneStart] { task?.cancel() }
        inputs.stopSystem()
        inputs.stopMicrophone()
    }

    func stop(expectedDuration: TimeInterval) async throws -> RecordingArtifacts {
        guard let captureOutput, let workDirectory else {
            throw RecordingError.couldNotCreateRecording
        }

        stopInputs()
        let reportedCaptureFailure = captureFailure
        let result = await captureOutput.finish()
        clearState()

        guard !result.segments.isEmpty else {
            try? FileManager.default.removeItem(at: workDirectory)
            throw reportedCaptureFailure ?? result.failure ?? RecordingError.noAudioCaptured
        }

        // All three mixes share one timeline origin so transcript timestamps
        // from the per-source tracks line up with the combined recording.
        let origin = result.segments.map(\.sourceStartTime).min() ?? .zero
        // Measured before the merge pads the file out to the timer length:
        // the padded file always matches the timer, so it cannot reveal an
        // early cutoff. The span runs from the first captured sample to the
        // end of the last segment, so gaps from reconnecting still count.
        let capturedDuration = await Self.capturedSpan(of: result.segments, origin: origin)
        let audioURL: URL
        do {
            audioURL = try store.newRecordingURL(extension: "m4a")
        } catch {
            throw RecordingError.mergeFailed(error.localizedDescription)
        }
        do {
            try await Self.mixAudioSegments(
                result.segments,
                origin: origin,
                minimumDuration: expectedDuration,
                to: audioURL
            )
            recoverableURL = audioURL
        } catch {
            // Leave the work directory (and every segment in it) in place.
            // Pointing Retry at a single segment would quietly produce a
            // transcript of the first two minutes; the launch-time recovery
            // sweep finalizes the whole directory instead.
            recoverableURL = nil
            try? FileManager.default.removeItem(at: audioURL)
            Self.logger.error("Audio merge failed: \(error.localizedDescription, privacy: .public)")
            throw RecordingError.mergeFailed(error.localizedDescription)
        }

        let artifacts = RecordingArtifacts(
            combinedURL: audioURL,
            microphoneURL: await Self.mixTrack(.microphone, from: result.segments, origin: origin, store: store),
            systemURL: await Self.mixTrack(.system, from: result.segments, origin: origin, store: store)
        )
        lastArtifacts = artifacts
        try? FileManager.default.removeItem(at: workDirectory)

        let mergedDuration = try await Self.duration(of: audioURL)
        Self.logger.info(
            "Finalized recording. expected=\(expectedDuration, privacy: .public)s captured=\(capturedDuration, privacy: .public)s merged=\(mergedDuration, privacy: .public)s segments=\(result.segments.count, privacy: .public)"
        )

        if let failure = reportedCaptureFailure ?? result.failure {
            throw RecordingError.captureInterrupted(failure.localizedDescription)
        }
        guard RecordingDurationValidator.isComplete(expected: expectedDuration, actual: capturedDuration) else {
            throw RecordingError.durationMismatch(expected: expectedDuration, actual: capturedDuration)
        }
        return artifacts
    }

    // How much of the timeline the segments actually cover: from the origin
    // to the end of the latest segment. Unreadable segments are skipped, so a
    // lost tail shows up as a shorter span.
    fileprivate static func capturedSpan(of segments: [AudioSegment], origin: CMTime) async -> TimeInterval {
        var end = origin
        for segment in segments {
            guard let duration = try? await AVURLAsset(url: segment.url).load(.duration),
                  duration.isNumeric
            else { continue }
            end = CMTimeMaximum(end, segment.sourceStartTime + duration)
        }
        return max(0, (end - origin).seconds)
    }

    // Per-source tracks are best-effort: a failed track mix degrades speaker
    // attribution, never the recording itself. Both sources must be present —
    // a single-source recording has nothing to attribute.
    fileprivate static func mixTrack(
        _ source: AudioSource,
        from segments: [AudioSegment],
        origin: CMTime,
        store: TranscriptStore
    ) async -> URL? {
        let sourceSegments = segments.filter { $0.source == source }
        guard !sourceSegments.isEmpty, sourceSegments.count < segments.count else { return nil }

        let suffix = source == .microphone ? "meeting-me" : "meeting-them"
        guard let url = try? store.newRecordingURL(extension: "m4a", suffix: suffix) else { return nil }
        do {
            try await Self.mixAudioSegments(sourceSegments, origin: origin, minimumDuration: 0, to: url)
            return url
        } catch {
            Self.logger.error("Track mix failed for \(source.rawValue, privacy: .public): \(error.localizedDescription, privacy: .public)")
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }

    func cancel() async {
        stopInputs()
        if let captureOutput { await captureOutput.cancel() }
        if let workDirectory { try? FileManager.default.removeItem(at: workDirectory) }
        recoverableURL = nil
        lastArtifacts = nil
        clearState()
    }

    private func captureDidFail(_ error: any Error) {
        guard isRecording, !isStopping, captureFailure == nil else { return }
        captureFailure = error
        for task in [healthTask, callRecovery, callTest, microphoneStart] { task?.cancel() }
        Self.logger.fault("Active recording failed: \(error.localizedDescription, privacy: .public)")
        if hasStarted {
            failureHandler?(error)
        }
    }

    private func clearState() {
        captureOutput = nil
        workDirectory = nil
        captureFailure = nil
        isStopping = false
        hasStarted = false
        healthTask = nil
        callRecovery = nil
        callTest = nil
        microphoneStart = nil
        microphonePolicy = MicrophoneHealthPolicy()
        openedMicrophone = nil
        microphoneAuthorized = false
        microphoneAvailable = false
        microphoneHasRecorded = false
        callSilence = CallSilencePolicy(start: .now)
        status = CaptureStatus()
    }

    fileprivate static func mixAudioSegments(
        _ segments: [AudioSegment],
        origin: CMTime,
        minimumDuration: TimeInterval,
        to destinationURL: URL
    ) async throws {
        let composition = AVMutableComposition()

        for segment in segments.sorted(by: { $0.sourceStartTime < $1.sourceStartTime }) {
            let asset = AVURLAsset(url: segment.url)
            guard let sourceTrack = try await asset.loadTracks(withMediaType: .audio).first,
                  let destinationTrack = composition.addMutableTrack(
                    withMediaType: .audio,
                    preferredTrackID: kCMPersistentTrackID_Invalid
                  )
            else { continue }

            let duration = try await asset.load(.duration)
            let insertionTime = CMTimeMaximum(.zero, segment.sourceStartTime - origin)
            // Materialize the leading gap explicitly. A source excluded at the
            // start of a recording produces its first segment mid-timeline, and
            // an empty track is not guaranteed to preserve an insertion offset —
            // silently shifting every timestamp on that track earlier.
            if insertionTime > .zero {
                destinationTrack.insertEmptyTimeRange(
                    CMTimeRange(start: .zero, duration: insertionTime)
                )
            }
            try destinationTrack.insertTimeRange(
                CMTimeRange(start: .zero, duration: duration),
                of: sourceTrack,
                at: insertionTime
            )
        }

        let requestedDuration = CMTime(seconds: minimumDuration, preferredTimescale: 600)
        if composition.duration < requestedDuration {
            composition.insertEmptyTimeRange(
                CMTimeRange(
                    start: composition.duration,
                    duration: requestedDuration - composition.duration
                )
            )
        }

        guard !composition.tracks(withMediaType: .audio).isEmpty,
              let exporter = AVAssetExportSession(
                asset: composition,
                presetName: AVAssetExportPresetAppleM4A
              )
        else {
            throw RecordingError.exportFailed("No audio tracks could be read from the captured segments.")
        }

        try? FileManager.default.removeItem(at: destinationURL)
        do {
            try await exporter.export(to: destinationURL, as: .m4a)
        } catch {
            let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
            let detail = underlying.map { " (\($0.domain) \($0.code))" } ?? ""
            throw RecordingError.exportFailed("\(error.localizedDescription)\(detail)")
        }
    }

    private static func duration(of url: URL) async throws -> TimeInterval {
        let seconds = try await AVURLAsset(url: url).load(.duration).seconds
        guard seconds.isFinite else { throw RecordingError.exportFailed("The merged file has no readable duration.") }
        return seconds
    }
}

// MARK: - Crash recovery

struct RecoveredRecording: Sendable {
    let artifacts: RecordingArtifacts
    let startedAt: Date
}

// Finalizes audio stranded in segment work directories when the app (or the
// whole Mac) died mid-recording. Only this app writes those directories, so a
// sweep is safe once the caller has confirmed no second app instance is
// running and has excluded the live recording's own directory.
enum RecordingRecovery {
    static let workDirectoryPrefix = ".capture-"

    static func orphanedWorkDirectories(
        in recordingsURL: URL,
        excluding activeDirectory: URL?
    ) -> [URL] {
        // No .skipsHiddenFiles: the work directories are deliberately
        // dot-prefixed so Finder and the library never show them.
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: recordingsURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        )) ?? []
        return urls
            .filter { url in
                url.lastPathComponent.hasPrefix(workDirectoryPrefix)
                    && (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    && url.standardizedFileURL.path != activeDirectory?.standardizedFileURL.path
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func parseSegmentFilename(_ filename: String) -> (source: AudioSource, index: Int)? {
        guard filename.hasSuffix(".m4a") else { return nil }
        let stem = filename.dropLast(4)
        guard let dash = stem.lastIndex(of: "-"),
              let source = AudioSource(rawValue: String(stem[..<dash])),
              let index = Int(stem[stem.index(after: dash)...]),
              index >= 0
        else { return nil }
        return (source, index)
    }

    // Mixes whatever the crashed recording left behind into the same artifact
    // set a clean stop produces, and removes the work directory. Returns nil
    // (still cleaning up) when nothing in the directory is readable audio.
    static func recover(
        workDirectory: URL,
        into store: TranscriptStore
    ) async throws -> RecoveredRecording? {
        let fileURLs = (try? FileManager.default.contentsOfDirectory(
            at: workDirectory,
            includingPropertiesForKeys: [.creationDateKey],
            options: []
        )) ?? []
        let named = fileURLs.compactMap { url -> (source: AudioSource, index: Int, url: URL)? in
            guard let parsed = parseSegmentFilename(url.lastPathComponent) else { return nil }
            return (parsed.source, parsed.index, url)
        }

        // The crash destroyed the capture timeline, so rebuild each source's
        // segments back to back: a segment starts where its predecessor rolled
        // over, and both sources began together at capture start. The tail
        // segment was never finalized and usually fails to load — skip it, and
        // anything else that no longer parses as audio, keeping the rest.
        var segments: [AudioSegment] = []
        var nextStart: [AudioSource: CMTime] = [:]
        for file in named.sorted(by: { ($0.source.rawValue, $0.index) < ($1.source.rawValue, $1.index) }) {
            guard let duration = try? await AVURLAsset(url: file.url).load(.duration),
                  duration.isNumeric, duration > .zero
            else { continue }
            let start = nextStart[file.source] ?? .zero
            segments.append(AudioSegment(source: file.source, url: file.url, sourceStartTime: start))
            nextStart[file.source] = start + duration
        }

        guard !segments.isEmpty else {
            try? FileManager.default.removeItem(at: workDirectory)
            return nil
        }

        let startedAt = named
            .compactMap { try? $0.url.resourceValues(forKeys: [.creationDateKey]).creationDate }
            .min()
            ?? (try? workDirectory.resourceValues(forKeys: [.creationDateKey]).creationDate)
            ?? .now

        let audioURL = try store.newRecordingURL(extension: "m4a", suffix: "recovered")
        try await MeetingAudioRecorder.mixAudioSegments(
            segments,
            origin: .zero,
            minimumDuration: 0,
            to: audioURL
        )
        let artifacts = RecordingArtifacts(
            combinedURL: audioURL,
            microphoneURL: await MeetingAudioRecorder.mixTrack(.microphone, from: segments, origin: .zero, store: store),
            systemURL: await MeetingAudioRecorder.mixTrack(.system, from: segments, origin: .zero, store: store)
        )
        try? FileManager.default.removeItem(at: workDirectory)
        return RecoveredRecording(artifacts: artifacts, startedAt: startedAt)
    }
}

enum AudioSource: String, Sendable {
    case system
    case microphone
}

struct AudioSegment: @unchecked Sendable {
    let source: AudioSource
    let url: URL
    let sourceStartTime: CMTime
}

struct CaptureFinishResult: @unchecked Sendable {
    let segments: [AudioSegment]
    let failure: (any Error)?
}

// Writes what both inputs hand over into files of two minutes for each side,
// and knows when something last arrived from each.
final class SegmentedAudioCapture: @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.chetangoel.MeetingRecorder", category: "Capture")

    let sampleQueue = DispatchQueue(
        label: "MeetingRecorder.AudioSamples",
        qos: .userInitiated
    )

    private let workDirectory: URL
    private let segmentDuration: TimeInterval = 2 * 60
    private let failureHandler: @Sendable (any Error) -> Void
    private let statusLock = NSLock()
    private var writers: [AudioSource: AudioSegmentWriter] = [:]
    private var finalizers: [(source: AudioSource, finalizer: SegmentFinalizer)] = []
    private var segmentCounts: [AudioSource: Int] = [:]
    private var generations: [AudioSource: Int] = [:]
    private var lastSamples: [AudioSource: ContinuousClock.Instant] = [:]
    private var lastSounds: [AudioSource: ContinuousClock.Instant] = [:]
    // When a source was last opened, until something arrives from it.
    private var waitingSince: [AudioSource: ContinuousClock.Instant] = [:]
    private var storedFailure: (any Error)?
    private var writerFailures: [AudioSource: any Error] = [:]
    private var acceptingSamples = true
    private var hasBegun = false
    private var includedSources = Set([AudioSource.system, .microphone])
    private var peakLevel: Float = 0

    // The loudest buffer (RMS) of either source since the last call, to tell
    // a room that has gone quiet from one where people still talk.
    func takePeakLevel() -> Float {
        statusLock.withLock {
            defer { peakLevel = 0 }
            return peakLevel
        }
    }

    init(
        workDirectory: URL,
        failureHandler: @escaping @Sendable (any Error) -> Void
    ) {
        self.workDirectory = workDirectory
        self.failureHandler = failureHandler
    }

    // Both sides start here. What arrives before that only shows that it does.
    func begin() {
        sampleQueue.sync { hasBegun = true }
    }

    // Called on the sample queue.
    func receive(_ sampleBuffer: CMSampleBuffer, source: AudioSource) {
        guard CMSampleBufferDataIsReady(sampleBuffer),
              CMSampleBufferGetNumSamples(sampleBuffer) > 0,
              acceptingSamples
        else { return }

        let isIncluded = hasBegun && includedSources.contains(source)
        let level = sampleBuffer.loudness ?? 0
        statusLock.withLock {
            lastSamples[source] = .now
            if level > 0 { lastSounds[source] = .now }
            if isIncluded { peakLevel = max(peakLevel, level) }
        }
        guard isIncluded, !hasWriterFailure(source) else { return }

        do {
            try append(sampleBuffer, source: source)
        } catch {
            writeDidFail(error, source: source)
        }
    }

    // Sound arrived that can't be read.
    func conversionFailed(_ source: AudioSource) {
        writeDidFail(AudioCaptureError.sampleWriteFailed, source: source)
    }

    private func writeDidFail(_ error: any Error, source: AudioSource) {
        if source == .microphone {
            microphoneWriterDidFail(error)
        } else {
            reportFailure(error)
        }
    }

    // MARK: - Changing an input

    // Finishes what the source has delivered so far. Whatever its old input
    // still hands over is late, and must neither open a new file nor make the
    // new input look healthy.
    func reset(_ source: AudioSource) {
        sampleQueue.sync {
            generations[source, default: 0] += 1
            if let writer = writers.removeValue(forKey: source) {
                finalizers.append((source, writer.beginFinish()))
            }
            statusLock.withLock {
                lastSamples[source] = nil
                lastSounds[source] = nil
                writerFailures[source] = nil
                waitingSince[source] = .now
            }
        }
    }

    // An input asks for this when it opens, and hands it back with each piece
    // of sound.
    func generation(of source: AudioSource) -> Int {
        sampleQueue.sync { generations[source, default: 0] }
    }

    func isCurrent(_ source: AudioSource, generation: Int) -> Bool {
        dispatchPrecondition(condition: .onQueue(sampleQueue))
        return acceptingSamples && generations[source, default: 0] == generation
    }

    // MARK: - Failures

    // The microphone is optional: a segment that cannot be written (an
    // encoder rejecting the device's format, say) stops the microphone, not
    // the recording. The health monitor sees the failure, opens it once more
    // and goes on with call audio only if it fails again. Call-audio writer
    // failures stay fatal.
    private func microphoneWriterDidFail(_ error: any Error) {
        writers[.microphone]?.cancel()
        writers[.microphone] = nil
        statusLock.withLock { writerFailures[.microphone] = error }
        // The description alone mostly says that the operation couldn't be
        // completed.
        let details = error as NSError
        let cause = details.userInfo[NSUnderlyingErrorKey] as? NSError
        Self.logger.error(
            "Microphone segment failed; dropping the microphone until it's opened again: \(details.localizedDescription, privacy: .public) (\(details.domain, privacy: .public) \(details.code, privacy: .public), \(cause?.code ?? 0, privacy: .public))"
        )
    }

    func writerFailure(for source: AudioSource) -> (any Error)? {
        statusLock.withLock { writerFailures[source] }
    }

    private func hasWriterFailure(_ source: AudioSource) -> Bool {
        statusLock.withLock { writerFailures[source] != nil }
    }

    func setIncluded(_ included: Bool, source: AudioSource) {
        sampleQueue.async { [self] in
            if included {
                includedSources.insert(source)
            } else {
                includedSources.remove(source)
            }
        }
    }

    var failure: (any Error)? {
        statusLock.withLock { storedFailure }
    }

    func hasReceived(_ source: AudioSource) -> Bool {
        statusLock.withLock { lastSamples[source] != nil }
    }

    // When something other than zeros last arrived.
    func lastSound(from source: AudioSource) -> ContinuousClock.Instant? {
        statusLock.withLock { lastSounds[source] }
    }

    // Waits for the first sample from a source. A stored writer failure is
    // always thrown; a timeout throws only when `throwing` is set, so the
    // optional microphone can be awaited without failing the recording.
    @discardableResult
    func waitForSamples(from source: AudioSource, timeout: TimeInterval, throwing: Bool = true) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while ContinuousClock.now < deadline {
            let (failure, ready) = statusLock.withLock {
                (storedFailure, lastSamples[source] != nil)
            }
            if let failure { throw failure }
            if ready { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        if throwing { throw RecordingError.noAudioCaptured }
        return false
    }

    // An input that was opened a moment ago gets the same time to deliver.
    func isStalled(_ source: AudioSource, maximumSilence: TimeInterval) -> Bool {
        statusLock.withLock {
            guard let last = lastSamples[source] ?? waitingSince[source] else { return true }
            return last.duration(to: .now) > .seconds(maximumSilence)
        }
    }

    func finish() async -> CaptureFinishResult {
        let pendingFinalizers: [(source: AudioSource, finalizer: SegmentFinalizer)] = await withCheckedContinuation { continuation in
            sampleQueue.async { [self] in
                acceptingSamples = false
                for (source, writer) in writers {
                    finalizers.append((source, writer.beginFinish()))
                }
                writers.removeAll()
                continuation.resume(returning: finalizers)
            }
        }

        var segments: [AudioSegment] = []
        var finishFailure: (any Error)?
        for (source, finalizer) in pendingFinalizers {
            switch await finalizer.wait() {
            case let .success(segment):
                segments.append(segment)
            case let .failure(error) where source == .microphone:
                // Consistent with live capture: losing a microphone segment
                // costs attribution for that stretch, never the recording.
                Self.logger.error("Microphone segment could not be finalized: \(error.localizedDescription, privacy: .public)")
            case let .failure(error):
                finishFailure = finishFailure ?? error
            }
        }

        let failure = statusLock.withLock { storedFailure ?? finishFailure }
        return CaptureFinishResult(segments: segments, failure: failure)
    }

    func cancel() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sampleQueue.async { [self] in
                acceptingSamples = false
                for writer in writers.values {
                    writer.cancel()
                }
                writers.removeAll()
                continuation.resume()
            }
        }
    }

    private func append(_ sampleBuffer: CMSampleBuffer, source: AudioSource) throws {
        let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard presentationTime.isNumeric else { return }

        var writer = writers[source]
        if let current = writer,
           current.elapsed(at: presentationTime) >= segmentDuration || !current.accepts(sampleBuffer) {
            finalizers.append((source, current.beginFinish()))
            writers[source] = nil
            writer = nil
        }

        if writer == nil {
            let index = segmentCounts[source, default: 0]
            segmentCounts[source] = index + 1
            writer = try AudioSegmentWriter(
                directory: workDirectory,
                source: source,
                index: index,
                firstSample: sampleBuffer
            )
            writers[source] = writer
        }

        try writer?.append(sampleBuffer)
    }

    private func reportFailure(_ error: any Error) {
        let isFirstFailure = statusLock.withLock {
            let isFirstFailure = storedFailure == nil
            if isFirstFailure { storedFailure = error }
            return isFirstFailure
        }

        guard isFirstFailure else { return }
        acceptingSamples = false
        failureHandler(error)
    }
}

private final class AudioSegmentWriter: @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.chetangoel.MeetingRecorder", category: "Capture")

    private let segment: AudioSegment
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let sourceFormat: CMFormatDescription
    private var droppedBuffers = 0

    init(
        directory: URL,
        source: AudioSource,
        index: Int,
        firstSample: CMSampleBuffer
    ) throws {
        guard let formatDescription = CMSampleBufferGetFormatDescription(firstSample),
              let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(
                formatDescription
              )?.pointee
        else {
            throw RecordingError.couldNotCreateRecording
        }

        // Both inputs stamp samples with the host clock, which is what lets
        // segments from a reopened input land at the right place on the
        // shared timeline. Guard that assumption: a stamp far from host
        // time would misplace minutes of audio, so fall back to host time.
        let presentationTime = CMSampleBufferGetPresentationTimeStamp(firstSample)
        let hostTime = CMClockGetTime(CMClockGetHostTimeClock())
        let drift = abs((presentationTime - hostTime).seconds)
        let startTime: CMTime
        if presentationTime.isNumeric, drift < 5 {
            startTime = presentationTime
        } else {
            Self.logger.error("Segment PTS is \(drift, privacy: .public)s from host time; using host time for placement")
            startTime = hostTime
        }
        let url = directory.appending(
            path: String(format: "%@-%04d.m4a", source.rawValue, index)
        )
        let channelCount = max(1, min(Int(streamDescription.mChannelsPerFrame), 2))
        var outputSettings = AACEncodingSettings.outputSettings(
            sourceSampleRate: streamDescription.mSampleRate,
            channelCount: channelCount
        )
        Self.logger.info(
            "\(source.rawValue, privacy: .public) segment \(index, privacy: .public): source \(streamDescription.mSampleRate, privacy: .public) Hz x\(streamDescription.mChannelsPerFrame, privacy: .public) (flags \(streamDescription.mFormatFlags, privacy: .public)) -> \(String(describing: outputSettings[AVSampleRateKey] ?? 0), privacy: .public) Hz x\(channelCount, privacy: .public) @ \(String(describing: outputSettings[AVEncoderBitRateKey] ?? 0), privacy: .public) bps"
        )
        var (writer, input) = try Self.makeWriter(url: url, outputSettings: outputSettings, sourceFormat: formatDescription)
        if !writer.startWriting() {
            let failure = writer.error ?? RecordingError.couldNotCreateRecording
            // The bitrate came from the encoder's own table, so a rejection
            // here means that table moved under us (new macOS). A segment at
            // the encoder's default bitrate beats a dead recording.
            guard outputSettings[AVEncoderBitRateKey] != nil else {
                try? FileManager.default.removeItem(at: url)
                throw failure
            }
            Self.logger.error(
                "\(source.rawValue, privacy: .public) segment \(index, privacy: .public) rejected \(String(describing: outputSettings[AVEncoderBitRateKey] ?? 0), privacy: .public) bps (\(failure.localizedDescription, privacy: .public)); retrying at the encoder default"
            )
            outputSettings[AVEncoderBitRateKey] = nil
            try? FileManager.default.removeItem(at: url)
            (writer, input) = try Self.makeWriter(url: url, outputSettings: outputSettings, sourceFormat: formatDescription)
            guard writer.startWriting() else {
                try? FileManager.default.removeItem(at: url)
                throw writer.error ?? failure
            }
        }
        writer.startSession(atSourceTime: startTime)

        segment = AudioSegment(source: source, url: url, sourceStartTime: startTime)
        self.writer = writer
        self.input = input
        self.sourceFormat = formatDescription
    }

    private static func makeWriter(
        url: URL,
        outputSettings: [String: Any],
        sourceFormat: CMFormatDescription
    ) throws -> (AVAssetWriter, AVAssetWriterInput) {
        let writer = try AVAssetWriter(url: url, fileType: .m4a)
        let input = AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: outputSettings,
            sourceFormatHint: sourceFormat
        )
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw RecordingError.couldNotCreateRecording }
        writer.add(input)
        return (writer, input)
    }

    // A writer is bound to the format of its first sample. Nearly every change
    // (a mono built-in mic swapped for a stereo interface mid-call) makes
    // append fail and takes the whole recording down, so callers rotate to a
    // new segment instead.
    func accepts(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let format = CMSampleBufferGetFormatDescription(sampleBuffer) else { return true }
        return AudioFormatCompatibility.isCompatible(sourceFormat, format)
    }

    func elapsed(at presentationTime: CMTime) -> TimeInterval {
        max(0, (presentationTime - segment.sourceStartTime).seconds)
    }

    func append(_ sampleBuffer: CMSampleBuffer) throws {
        // A real-time input that is briefly not ready (the encoder catching up
        // under load) costs one buffer of audio; ending the whole recording for
        // it would cost the meeting. Only a failed writer is fatal.
        guard input.isReadyForMoreMediaData else {
            if writer.status == .failed {
                throw writer.error ?? AudioCaptureError.writerBackpressure
            }
            droppedBuffers += 1
            if droppedBuffers == 1 || droppedBuffers.isMultiple(of: 100) {
                Self.logger.error("\(self.segment.source.rawValue, privacy: .public) writer not ready; dropped \(self.droppedBuffers, privacy: .public) buffer(s) in this segment")
            }
            return
        }
        guard input.append(sampleBuffer) else {
            throw writer.error ?? AudioCaptureError.sampleWriteFailed
        }
    }

    func beginFinish() -> SegmentFinalizer {
        input.markAsFinished()
        let finalizer = SegmentFinalizer()
        writer.finishWriting { [self] in
            if writer.status == .completed {
                finalizer.finish(.success(segment))
            } else {
                finalizer.finish(
                    .failure(writer.error ?? RecordingError.couldNotCreateRecording)
                )
            }
        }
        return finalizer
    }

    // A cancelled segment must not survive on disk: crash recovery sweeps the
    // work directory by filename and would try to merge the fragment.
    func cancel() {
        writer.cancelWriting()
        try? FileManager.default.removeItem(at: segment.url)
    }
}

private enum AudioCaptureError: LocalizedError {
    case callLost(String)
    case writerBackpressure
    case sampleWriteFailed

    var errorDescription: String? {
        switch self {
        case let .callLost(reason):
            return "Audio capture stopped and could not be restarted: \(reason)"
        case .writerBackpressure:
            return "The audio writer stopped accepting samples."
        case .sampleWriteFailed:
            return "An audio sample could not be saved."
        }
    }
}

private final class SegmentFinalizer: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Result<AudioSegment, any Error>, Never>?
    private var result: Result<AudioSegment, any Error>?

    func wait() async -> Result<AudioSegment, any Error> {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let result {
                lock.unlock()
                continuation.resume(returning: result)
                return
            }
            self.continuation = continuation
            lock.unlock()
        }
    }

    func finish(_ result: Result<AudioSegment, any Error>) {
        lock.lock()
        if let continuation {
            self.continuation = nil
            lock.unlock()
            continuation.resume(returning: result)
        } else {
            self.result = result
            lock.unlock()
        }
    }
}

// MARK: - AAC encoding

enum AACEncodingSettings {
    // AAC only encodes at these sample rates; AVAssetWriterInput raises an
    // ObjC exception for anything else (88.2/96 kHz interfaces) and
    // canApply(outputSettings:) does not catch it. AVAssetWriter resamples
    // when the output rate differs from the source.
    static let aacSampleRates: [Double] = [8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000]
    static let preferredBitRate = 96_000

    static func outputSettings(sourceSampleRate: Double, channelCount: Int) -> [String: Any] {
        let sampleRate = aacSampleRates.contains(sourceSampleRate) ? sourceSampleRate : 48_000
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channelCount,
        ]
        if let bitRate = bitRate(sampleRate: sampleRate, channelCount: channelCount) {
            settings[AVEncoderBitRateKey] = bitRate
        }
        return settings
    }

    // The encoder accepts only a per-rate, per-channel set of bitrates and
    // fails startWriting with "Cannot Encode Media" for anything else (a
    // 24 kHz mono Bluetooth microphone tops out at 64 kbps; a 16 kHz USB
    // webcam at 48 kbps). canApply(outputSettings:) reports true regardless,
    // so ask the encoder for its applicable set and take the highest entry
    // at or below the preferred rate.
    static func bitRate(sampleRate: Double, channelCount: Int) -> Int? {
        if let applicable = applicableBitRates(sampleRate: sampleRate, channelCount: channelCount),
           !applicable.isEmpty {
            let fitting = applicable.compactMap { range -> Int? in
                if range.contains(preferredBitRate) { return preferredBitRate }
                return range.upperBound <= preferredBitRate ? range.upperBound : nil
            }
            return fitting.max() ?? applicable.map(\.lowerBound).min()
        }
        return fallbackBitRate(sampleRate: sampleRate, channelCount: channelCount)
    }

    // kAudioConverterApplicableEncodeBitRates for an AAC encoder at the given
    // output format; nil when the encoder could not be asked.
    static func applicableBitRates(sampleRate: Double, channelCount: Int) -> [ClosedRange<Int>]? {
        let channels = UInt32(channelCount)
        var input = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4 * channels,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4 * channels,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var output = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatMPEG4AAC,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 1024,
            mBytesPerFrame: 0,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        var converter: AudioConverterRef?
        guard AudioConverterNew(&input, &output, &converter) == noErr, let converter else { return nil }
        defer { AudioConverterDispose(converter) }

        var size: UInt32 = 0
        var writable: DarwinBoolean = false
        guard AudioConverterGetPropertyInfo(
            converter, kAudioConverterApplicableEncodeBitRates, &size, &writable
        ) == noErr, size > 0 else { return nil }
        var ranges = [AudioValueRange](
            repeating: AudioValueRange(),
            count: Int(size) / MemoryLayout<AudioValueRange>.stride
        )
        guard AudioConverterGetProperty(
            converter, kAudioConverterApplicableEncodeBitRates, &size, &ranges
        ) == noErr else { return nil }
        // The property is zero-padded to a fixed length.
        return ranges
            .filter { $0.mMinimum > 0 }
            .map { Int($0.mMinimum)...Int(max($0.mMinimum, $0.mMaximum)) }
    }

    // Ceilings measured against the AAC encoder on macOS 26/27, used only if
    // the encoder cannot be queried. Below 16 kHz the encoder picks.
    static func fallbackBitRate(sampleRate: Double, channelCount: Int) -> Int? {
        guard sampleRate >= 16_000 else { return nil }
        let monoCeiling: Int
        switch sampleRate {
        case ..<22_050: monoCeiling = 48_000
        case ..<32_000: monoCeiling = 64_000
        case ..<44_100: monoCeiling = 96_000
        default: monoCeiling = 256_000
        }
        return min(preferredBitRate, monoCeiling * max(1, channelCount))
    }
}

// MARK: - Loudness

extension CMSampleBuffer {
    // How loud this piece of sound is (RMS, from 0 to 1), or nil for a format
    // this can't read. Some devices deliver every channel in a buffer of its
    // own, so the loudest one counts.
    var loudness: Float? {
        guard let format = formatDescription?.audioStreamBasicDescription else { return nil }
        return try? withAudioBufferList { buffers, _ in
            buffers.compactMap { $0.rootMeanSquare(format) }.max()
        }
    }
}

private extension AudioBuffer {
    func rootMeanSquare(_ format: AudioStreamBasicDescription) -> Float? {
        guard let mData, mDataByteSize > 0 else { return nil }
        let bytes = UnsafeRawBufferPointer(start: mData, count: Int(mDataByteSize))
        switch (format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel) {
        case (true, 32):
            return vDSP.rootMeanSquare(bytes.bindMemory(to: Float.self))
        // Some microphones deliver whole numbers.
        case (false, 16):
            let samples = vDSP.integerToFloatingPoint(bytes.bindMemory(to: Int16.self), floatingPointType: Float.self)
            return vDSP.rootMeanSquare(samples) / Float(Int16.max)
        default:
            return nil
        }
    }
}

// MARK: - Format compatibility

enum AudioFormatCompatibility {
    // Measured against AVAssetWriterInput: another number of channels fails
    // the write, and so does another layout of the same ones, which some
    // microphones change to right after they were opened. A different sample
    // rate would be converted, but what came before it may have been written
    // at the wrong speed. A new segment is in its place either way.
    static func isCompatible(_ current: CMFormatDescription, _ incoming: CMFormatDescription) -> Bool {
        guard let a = CMAudioFormatDescriptionGetStreamBasicDescription(current)?.pointee,
              let b = CMAudioFormatDescriptionGetStreamBasicDescription(incoming)?.pointee
        else { return true }
        return a.mSampleRate == b.mSampleRate
            && a.mChannelsPerFrame == b.mChannelsPerFrame
            && a.mFormatID == b.mFormatID
            && a.mFormatFlags == b.mFormatFlags
            && a.mBitsPerChannel == b.mBitsPerChannel
    }
}
