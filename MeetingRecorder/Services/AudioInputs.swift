import AVFoundation
import Foundation

// Where a recording gets its sound from. Tests put made-up sound in place of
// the Mac's.
@MainActor
protocol AudioInputs: AnyObject, Sendable {
    var microphoneAuthorized: Bool { get }

    // The first time, macOS asks whether the app may hear other apps, and
    // this returns only once the user has answered.
    func startSystem(output: SegmentedAudioCapture) async throws
    func startMicrophone(output: SegmentedAudioCapture, preferredID: String) async throws -> MicrophoneInput.Opened
    func stopSystem()
    func stopMicrophone()
    // Headphones came or went, or a headset switched to another profile.
    func systemRouteChanged() async -> Bool
    func microphoneRouteChanged() async -> Bool
    // Called when it may be so, to save the wait for the next look.
    var routeHandler: (@MainActor () -> Void)? { get set }
    // False when it couldn't be played.
    func playTestTone() async -> Bool
}

final class MacAudioInputs: AudioInputs {
    private let tap = SystemAudioTap()
    private let microphone = MicrophoneInput()
    var routeHandler: (@MainActor () -> Void)?

    init() {
        SystemAudioTap.watchDevices { [weak self] in self?.routeHandler?() }
    }

    var microphoneAuthorized: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }

    func startSystem(output: SegmentedAudioCapture) async throws { try await tap.start(output: output) }
    func startMicrophone(output: SegmentedAudioCapture, preferredID: String) async throws -> MicrophoneInput.Opened {
        try await microphone.start(output: output, preferredID: preferredID)
    }
    func stopSystem() { tap.stop() }
    func stopMicrophone() { microphone.stop() }
    func systemRouteChanged() async -> Bool { await tap.routeChanged() }
    func microphoneRouteChanged() async -> Bool { await microphone.routeChanged() }
    func playTestTone() async -> Bool { await TestTone.play() }
}

// MARK: - Does macOS let the call through?

// No API says whether the app may record other apps, and a tap that may not
// just delivers zeros. So the app plays something and listens for it.
enum SystemAudioCheck {
    // Asks the user, the first time. Nil when it didn't come to a test, for
    // example because nobody answered.
    static func isAllowed() async -> Bool? {
        // It never begins, so nothing of what it hears is written anywhere.
        let output = SegmentedAudioCapture(workDirectory: .temporaryDirectory) { _ in }
        let tap = SystemAudioTap()
        defer { tap.stop() }
        do {
            try await tap.start(output: output)
            try await output.waitForSamples(from: .system, timeout: 10)
        } catch {
            return nil
        }
        // Without a tone, nothing speaks against it.
        return await output.hears(tone: TestTone.play) ?? true
    }
}

extension SegmentedAudioCapture {
    // Nil when the tone couldn't be played, which says nothing about the tap.
    func hears(tone play: @Sendable () async -> Bool) async -> Bool? {
        let start = ContinuousClock.now
        guard await play() else { return nil }
        // Its end is still on the way.
        try? await Task.sleep(for: .milliseconds(300))
        guard let sound = lastSound(from: .system) else { return false }
        return sound >= start
    }
}

// A second of a very low and very quiet tone. No speaker or headphone makes it
// loud enough to hear, but it isn't zeros. Another program has to play it,
// because the recording leaves out what this app plays.
enum TestTone {
    static func play() async -> Bool {
        let file = URL.temporaryDirectory.appending(path: "Meeting Recorder Test Tone.caf")
        // macOS clears this folder now and then.
        if !FileManager.default.fileExists(atPath: file.path) {
            do { try write(to: file) } catch { return false }
        }
        let player = Process()
        player.executableURL = URL(filePath: "/usr/bin/afplay")
        player.arguments = [file.path]
        return await withCheckedContinuation { continuation in
            player.terminationHandler = { player in
                continuation.resume(returning: player.terminationReason == .exit && player.terminationStatus == 0)
            }
            do {
                try player.run()
            } catch {
                player.terminationHandler = nil
                continuation.resume(returning: false)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                if player.isRunning { player.terminate() }
            }
        }
    }

    private static func write(to file: URL) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1),
              let tone = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000),
              let samples = tone.floatChannelData?[0]
        else { throw RecordingError.couldNotCreateRecording }
        tone.frameLength = tone.frameCapacity
        // 50 Hz at −90 dB.
        for frame in 0..<Int(tone.frameLength) {
            samples[frame] = 0.000_03 * sin(2 * .pi * 50 * Float(frame) / 48_000)
        }
        try AVAudioFile(forWriting: file, settings: format.settings).write(from: tone)
    }
}
