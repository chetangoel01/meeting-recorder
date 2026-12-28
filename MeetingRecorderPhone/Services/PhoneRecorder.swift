import AVFoundation

// The microphone, into one file. The sound is saved uncompressed in the
// 16 kHz that transcription uses: a file like that can be read up to its last
// moment, however the app ended, and an hour takes about 115 MB until it is
// transcribed.
@MainActor
final class PhoneRecorder: NSObject {
    static let fileExtension = "caf"
    static let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: TranscriptionClient.uploadSampleRate,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
    ]

    enum Event: Sendable {
        case interrupted
        // The microphone may be free again.
        case interruptionEnded
        // The recorder stopped and can't go on.
        case failed
    }

    var handler: (Event) -> Void = { _ in }

    private var recorder: AVAudioRecorder?
    private var observers: [any NSObjectProtocol] = []

    var isRecording: Bool { recorder?.isRecording == true }

    func start(to url: URL) throws {
        try activateSession()
        do {
            let recorder = try AVAudioRecorder(url: url, settings: Self.settings)
            recorder.isMeteringEnabled = true
            recorder.delegate = self
            guard recorder.record() else { throw RecordingProblem.microphoneInUse }
            self.recorder = recorder
            observe()
        } catch {
            deactivateSession()
            throw error
        }
    }

    func pause() {
        recorder?.pause()
    }

    func resume() throws {
        try activateSession()
        guard recorder?.record() == true else { throw RecordingProblem.microphoneInUse }
    }

    // The file is complete once this returns.
    func stop() {
        let finished = recorder
        recorder = nil
        finished?.delegate = nil
        finished?.stop()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        deactivateSession()
    }

    // How loud it is right now, from 0 to 1.
    func level() -> Float {
        guard let recorder, recorder.isRecording else { return 0 }
        recorder.updateMeters()
        return Self.level(ofDecibels: recorder.averagePower(forChannel: 0))
    }

    // Quiet rooms are around -50 dB, and speech close by reaches -15.
    static func level(ofDecibels power: Float) -> Float {
        min(max((power + 50) / 40, 0), 1)
    }

    // MARK: - The audio session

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

extension PhoneRecorder: AVAudioRecorderDelegate {
    // Only reached when nobody asked it to stop.
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in self.handler(.failed) }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
        Task { @MainActor in self.handler(.failed) }
    }
}
