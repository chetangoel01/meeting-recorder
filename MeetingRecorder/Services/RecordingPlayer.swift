import AVFoundation
import Observation

// Plays what was kept of a meeting.
@MainActor
@Observable
final class RecordingPlayer {
    private(set) var isPlaying = false
    private(set) var duration: TimeInterval = 0
    // How loud it is from beginning to end, each from 0 to 1.
    private(set) var levels: [Float] = []
    // Where it was left, for everything that isn't drawn in every frame.
    private(set) var position: TimeInterval = 0

    nonisolated static let bars = 48

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var ending: PlayerEnding?
    @ObservationIgnored private var starting: Task<Void, Never>?

    var isReady: Bool { duration > 0 }

    // The latest moment, also between two changes of `position`.
    var time: TimeInterval { isPlaying ? player?.currentTime ?? position : position }

    func load(_ url: URL) async {
        guard player == nil, let sound = await Self.sound(in: url), !Task.isCancelled else { return }
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return }
        let ending = PlayerEnding { [weak self] in
            Task { @MainActor in self?.ended() }
        }
        player.delegate = ending
        self.player = player
        self.ending = ending
        levels = sound
        duration = player.duration
    }

    // Whoever calls it makes sure that nothing is being recorded. On the iPhone
    // the microphone and this can't both have the sound, so its recorder is
    // asked first and takes it back for itself: nothing here ever turns it off.
    func play(ifAllowed isAllowed: @escaping @MainActor () async -> Bool = { true }) {
        guard let player, !isPlaying else { return }
        isPlaying = true
        starting = Task {
            let isAllowed = await isAllowed()
            guard !Task.isCancelled else { return }
            guard isAllowed else { return isPlaying = false }
            if position >= duration - 0.1 { position = 0 }
            player.currentTime = position
            isPlaying = player.play()
        }
    }

    func pause() {
        starting?.cancel()
        guard let player, isPlaying else { return }
        position = player.currentTime
        player.pause()
        isPlaying = false
    }

    func seek(to fraction: Double) {
        position = min(max(fraction, 0), 1) * duration
        player?.currentTime = position
    }

    private func ended() {
        isPlaying = false
        position = 0
    }

    // MARK: - The picture of it

    // Listens in three times for each bar. All of an hour would take seconds.
    @concurrent
    private nonisolated static func sound(in url: URL) async -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2048)
        else { return nil }
        let samples = bars * 3
        var levels: [Float] = []
        var loudest: Float = 0
        for index in 0..<samples {
            if Task.isCancelled { return nil }
            file.framePosition = file.length * AVAudioFramePosition(index) / AVAudioFramePosition(samples)
            if (try? file.read(into: buffer, frameCount: 2048)) != nil, let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 {
                let count = Int(buffer.frameLength)
                let power = (0..<count).reduce(Float(0)) { $0 + channel[$1] * channel[$1] } / Float(count)
                loudest = max(loudest, SoundLevel.fraction(ofDecibels: 10 * log10(max(power, 1e-10))))
            }
            if index % 3 == 2 {
                levels.append(loudest)
                loudest = 0
            }
        }
        return levels
    }
}

private final class PlayerEnding: NSObject, AVAudioPlayerDelegate, Sendable {
    private let ended: @Sendable () -> Void

    init(ended: @escaping @Sendable () -> Void) {
        self.ended = ended
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        ended()
    }
}
