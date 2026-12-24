import AVFoundation
import CoreMedia
import OSLog

// The user's side of a recording. Opening a microphone can take a second or
// two, because a Bluetooth headset has to switch to its call profile first.
// So it happens on a queue of its own.
final class MicrophoneInput: @unchecked Sendable {
    struct Opened: Equatable, Sendable {
        let name: String
        // The chosen one isn't connected or can't be opened.
        let isFallback: Bool
    }

    private static let logger = Logger(subsystem: "com.chetangoel.MeetingRecorder", category: "Capture")

    private let queue = DispatchQueue(label: "MeetingRecorder.MicrophoneInput", qos: .userInitiated)
    // All of these belong to the queue.
    private var session: AVCaptureSession?
    // The session only keeps a weak reference to it.
    private var receiver: MicrophoneReceiver?
    private var preferredID = ""
    private var usesChosen = false
    // What it was opened for, also when that failed.
    private var route: [String?]?

    deinit { session?.stopRunning() }

    func start(output: SegmentedAudioCapture, preferredID: String) async throws -> Opened {
        let generation = output.generation(of: .microphone)
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                close()
                self.preferredID = preferredID
                continuation.resume(with: Result { try open(output: output, generation: generation) })
            }
        }
    }

    // Doesn't wait: the next start does, on the queue.
    func stop() {
        queue.async { [self] in close() }
    }

    // Another microphone should be recording by now.
    func routeChanged() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: route.map { $0 != currentRoute } ?? false)
            }
        }
    }

    // The chosen microphone while it's connected, otherwise the system's
    // default. What the default is only matters while it records.
    private var currentRoute: [String?] {
        let chosen = chosenDevice?.uniqueID
        return usesChosen ? [chosen] : [chosen, Self.defaultDevice?.uniqueID]
    }

    private var chosenDevice: AVCaptureDevice? {
        guard !preferredID.isEmpty,
              let device = AVCaptureDevice(uniqueID: preferredID),
              device.isConnected, device.hasMediaType(.audio)
        else { return nil }
        return device
    }

    private static var defaultDevice: AVCaptureDevice? { .default(for: .audio) }

    private func open(output: SegmentedAudioCapture, generation: Int) throws -> Opened {
        if let device = chosenDevice {
            do {
                try open(device, output: output, generation: generation)
                usesChosen = true
                route = currentRoute
                return Opened(name: device.localizedName, isFallback: false)
            } catch {
                Self.logger.error("\(device.localizedName, privacy: .public) can't be opened (\(error.localizedDescription, privacy: .public)); using the system default")
            }
        }
        usesChosen = false
        route = currentRoute
        guard let device = Self.defaultDevice else { throw MicrophoneError.notConnected }
        try open(device, output: output, generation: generation)
        return Opened(name: device.localizedName, isFallback: !preferredID.isEmpty)
    }

    private func open(_ device: AVCaptureDevice, output: SegmentedAudioCapture, generation: Int) throws {
        let session = AVCaptureSession()
        let sound = AVCaptureAudioDataOutput()
        // Otherwise a microphone can change how it lays out its channels right
        // after the start. Its rate and their number stay its own.
        sound.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let receiver = MicrophoneReceiver(session: session, output: output, generation: generation)
        sound.setSampleBufferDelegate(receiver, queue: output.sampleQueue)

        let input = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(sound) else {
            session.commitConfiguration()
            throw MicrophoneError.notOpened
        }
        session.addInput(input)
        session.addOutput(sound)
        session.commitConfiguration()
        session.startRunning()
        guard session.isRunning else { throw MicrophoneError.notOpened }
        self.session = session
        self.receiver = receiver
        Self.logger.info("Microphone open: \(device.localizedName, privacy: .public)")
    }

    private func close() {
        session?.stopRunning()
        session = nil
        receiver = nil
        route = nil
    }
}

private enum MicrophoneError: LocalizedError {
    case notConnected
    case notOpened

    var errorDescription: String? {
        switch self {
        case .notConnected: "No microphone is connected."
        case .notOpened: "macOS didn’t open the microphone."
        }
    }
}

// Hands the microphone's sound to the recording, on the recording's queue.
private final class MicrophoneReceiver: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private weak var session: AVCaptureSession?
    private let output: SegmentedAudioCapture
    private let generation: Int

    init(session: AVCaptureSession, output: SegmentedAudioCapture, generation: Int) {
        self.session = session
        self.output = output
        self.generation = generation
    }

    func captureOutput(_: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from _: AVCaptureConnection) {
        guard output.isCurrent(.microphone, generation: generation) else { return }
        guard let sample = sampleBuffer.onHostTime(from: session?.synchronizationClock) else {
            output.conversionFailed(.microphone)
            return
        }
        output.receive(sample, source: .microphone)
    }
}

private extension CMSampleBuffer {
    // The microphone may run by a clock of its own. The call's sound is
    // stamped with the Mac's, so both sides have to agree on that one.
    func onHostTime(from clock: CMClock?) -> CMSampleBuffer? {
        let host = CMClockGetHostTimeClock()
        guard let clock, !CFEqual(clock, host) else { return self }
        var timing = CMSampleTimingInfo(
            duration: CMTime(
                value: 1,
                timescale: CMTimeScale(formatDescription?.audioStreamBasicDescription?.mSampleRate ?? 48_000)
            ),
            presentationTimeStamp: CMSyncConvertTime(presentationTimeStamp, from: clock, to: host),
            decodeTimeStamp: .invalid
        )
        var copy: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(
            allocator: nil,
            sampleBuffer: self,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleBufferOut: &copy
        )
        return copy
    }
}
