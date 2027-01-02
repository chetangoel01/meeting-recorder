import AVFoundation

// The microphone, into one file. The sound is saved uncompressed in the
// 16 kHz that transcription uses: a file like that can be read up to its last
// moment, however the app ended, and an hour takes about 115 MB until it is
// transcribed.
@MainActor
final class PhoneRecorder {
    nonisolated static let fileExtension = "caf"
    nonisolated static var settings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: TranscriptionClient.uploadSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
    }

    enum Event: Sendable {
        case interrupted
        // The microphone may be free again.
        case interruptionEnded
        // The recorder stopped and can't go on.
        case failed
    }

    var handler: (Event) -> Void = { _ in }

    private let microphone = Microphone()
    private var observers: [any NSObjectProtocol] = []

    func start(to url: URL) async throws {
        try await microphone.start(to: url) { [weak self] in
            Task { @MainActor [weak self] in self?.handler(.failed) }
        }
        observe()
    }

    func pause() async {
        await microphone.pause()
    }

    func resume() async throws {
        try await microphone.resume()
    }

    // The file is complete once this returns. The microphone stays reserved
    // until release(), because without it iOS may suspend an app that isn't in
    // front before the recording is in the queue.
    func stop() async {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        await microphone.stop()
    }

    func release() async {
        await microphone.release()
    }

    // For listening to a meeting. On the microphone's own queue, so a recording
    // that starts right after has the last word.
    func allowPlaying() async -> Bool {
        await microphone.allowPlaying()
    }

    // How loud it is right now, from 0 to 1.
    func level() async -> Float {
        await microphone.level()
    }

    // Quiet rooms are around -50 dB, and speech close by reaches -15.
    nonisolated static func level(ofDecibels power: Float) -> Float {
        min(max((power + 50) / 40, 0), 1)
    }

    @concurrent
    nonisolated static func duration(of url: URL) async -> TimeInterval {
        length(of: url)
    }

    nonisolated static func length(of url: URL) -> TimeInterval {
        guard let file = try? AVAudioFile(forReading: url) else { return 0 }
        return Double(file.length) / file.fileFormat.sampleRate
    }

    private func observe() {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
                let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let event: Event = raw == AVAudioSession.InterruptionType.ended.rawValue ? .interruptionEnded : .interrupted
                MainActor.assumeIsolated { self?.handler(event) }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handler(.failed) }
            },
        ]
    }
}

// Turning the microphone on and off takes iOS a few tenths of a second. That
// happens on a queue of its own, because on the main one it would hold up the
// animations that start at the same moment.
private actor Microphone {
    private let queue = DispatchSerialQueue(label: "Microphone", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private var recorder: AVAudioRecorder?
    // The recorder doesn't keep it.
    private var ending: Ending?

    func start(to url: URL, failed: @escaping @Sendable () -> Void) throws {
        try activateSession()
        do {
            let recorder = try AVAudioRecorder(url: url, settings: PhoneRecorder.settings)
            let ending = Ending(failed: failed)
            recorder.isMeteringEnabled = true
            recorder.delegate = ending
            guard recorder.record() else { throw RecordingProblem.microphoneInUse }
            self.recorder = recorder
            self.ending = ending
        } catch {
            deactivateSession()
            throw error
        }
    }

    func pause() {
        recorder?.pause()
    }

    func resume() throws {
        // Stopped in the meantime.
        guard let recorder else { throw RecordingProblem.microphoneInUse }
        try activateSession()
        guard recorder.record() else { throw RecordingProblem.microphoneInUse }
    }

    func stop() {
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        ending = nil
    }

    func release() {
        // The next recording may already need it.
        if recorder == nil { deactivateSession() }
    }

    func allowPlaying() -> Bool {
        guard recorder == nil else { return false }
        let session = AVAudioSession.sharedInstance()
        return (try? session.setCategory(.playback, mode: .spokenAudio)) != nil && (try? session.setActive(true)) != nil
    }

    func level() -> Float {
        guard let recorder, recorder.isRecording else { return 0 }
        recorder.updateMeters()
        return PhoneRecorder.level(ofDecibels: recorder.averagePower(forChannel: 0))
    }

    private func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        // Without Bluetooth, so headphones in a pocket don't take over from
        // the iPhone on the table.
        try session.setCategory(.record, mode: .default)
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        // An incoming call only interrupts when it is answered.
        try? session.setPrefersNoInterruptionsFromSystemAlerts(true)
        do {
            try session.setActive(true)
        } catch {
            throw RecordingProblem.microphoneInUse
        }
    }

    private func deactivateSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

// Only told when nobody asked the recorder to stop.
private final class Ending: NSObject, AVAudioRecorderDelegate, Sendable {
    private let failed: @Sendable () -> Void

    init(failed: @escaping @Sendable () -> Void) {
        self.failed = failed
    }

    func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        failed()
    }

    func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
        failed()
    }
}
