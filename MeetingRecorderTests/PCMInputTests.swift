import AVFoundation
import XCTest
@testable import MeetingRecorder

// From Core Audio's memory into a file.
final class PCMInputTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appending(path: "MeetingRecorderTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private lazy var output = SegmentedAudioCapture(workDirectory: directory) { _ in }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        output.begin()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func input(_ source: AudioSource, rate: Double, skipping: Int = 0) throws -> PCMInput {
        try XCTUnwrap(PCMInput(
            rate: rate, source: source, output: output, generation: output.generation(of: source), skippingBuffers: skipping
        ))
    }

    // The loudest sample of each channel, and the length in seconds.
    private func read(_ segment: AudioSegment?) throws -> (peaks: [Float], duration: Double) {
        let file = try AVAudioFile(forReading: XCTUnwrap(segment).url)
        let sound = try XCTUnwrap(AVAudioPCMBuffer(
            pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)
        ))
        try file.read(into: sound)
        let channels = try XCTUnwrap(sound.floatChannelData)
        let peaks = (0..<Int(sound.format.channelCount)).map { channel in
            (0..<Int(sound.frameLength)).map { abs(channels[channel][$0]) }.max() ?? 0
        }
        return (peaks, Double(sound.frameLength) / file.processingFormat.sampleRate)
    }

    // Core Audio uses its memory again as soon as the callback is done. A late
    // copy would be silent, and stereo counted as frames twice as long.
    func testSoundIsCopiedInTimeAndBothSidesStayTogether() async throws {
        let start = mach_absolute_time()
        let sides: [(source: AudioSource, rate: Double, channels: AVAudioChannelCount, delay: Double)] = [
            (.system, 48_000, 2, 0), (.microphone, 44_100, 1, 0.25),
        ]
        for side in sides {
            let format = try XCTUnwrap(AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: side.rate,
                channels: side.channels,
                interleaved: side.channels == 2
            ))
            let lent = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(side.rate / 100)))
            lent.frameLength = lent.frameCapacity
            let samples = try XCTUnwrap(lent.floatChannelData?[0])
            let frames = Int(lent.frameLength)
            let input = try input(side.source, rate: side.rate)
            for block in 0..<100 {
                for index in 0..<frames * lent.stride {
                    samples[index] = 0.25 * sin(Float(block * frames + index / lent.stride) * 0.1)
                }
                let time = Double(block) / 100 + side.delay
                input.push(lent.audioBufferList, hostTime: start + AVAudioTime.hostTime(forSeconds: time))
                samples.update(repeating: 0, count: frames * lent.stride)
                // Real sound doesn't come this fast, and the encoder needs a
                // moment.
                if block.isMultiple(of: 10) { try await Task.sleep(for: .milliseconds(15)) }
            }
        }
        let result = await output.finish()
        XCTAssertNil(result.failure)
        let call = result.segments.first { $0.source == .system }
        let microphone = result.segments.first { $0.source == .microphone }
        for segment in [call, microphone] {
            let (peaks, duration) = try read(segment)
            XCTAssertEqual(duration, 1, accuracy: 0.08)
            for peak in peaks { XCTAssertEqual(peak, 0.25, accuracy: 0.1) }
        }
        let offset = try XCTUnwrap(microphone).sourceStartTime - XCTUnwrap(call).sourceStartTime
        XCTAssertEqual(offset.seconds, 0.25, accuracy: 0.002)
    }

    // Some devices hand over a buffer for each side, or a lot at once.
    func testSeparateSidesAndLongPiecesKeepTheirPlace() async throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let long = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
        long.frameLength = long.frameCapacity
        for frame in 0..<48_000 {
            long.floatChannelData?[0][frame] = 0
            long.floatChannelData?[1][frame] = 0.25 * sin(Float(frame) * 0.1)
        }
        let both = try input(.system, rate: 48_000)
        both.push(long.audioBufferList, hostTime: mach_absolute_time())
        // What comes first is the microphone of a headset, not the call.
        let second = try input(.microphone, rate: 48_000, skipping: 1)
        second.push(long.audioBufferList, hostTime: mach_absolute_time())

        let result = await output.finish()
        XCTAssertNil(result.failure)
        let call = try read(result.segments.first { $0.source == .system })
        XCTAssertEqual(call.duration, 1, accuracy: 0.08)
        XCTAssertLessThan(call.peaks[0], 0.05)
        XCTAssertGreaterThan(call.peaks[1], 0.15)
        let rest = try read(result.segments.first { $0.source == .microphone })
        for peak in rest.peaks { XCTAssertGreaterThan(peak, 0.15) }
    }

    // An input that was replaced can still have sound under way.
    func testLateSoundOfAReplacedInputIsDropped() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let sound = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        sound.frameLength = sound.frameCapacity
        let old = try input(.system, rate: 48_000)
        output.reset(.system)
        old.push(sound.audioBufferList, hostTime: mach_absolute_time())
        output.sampleQueue.sync {}
        XCTAssertFalse(output.hasReceived(.system))
        try input(.system, rate: 48_000).push(sound.audioBufferList, hostTime: mach_absolute_time())
        output.sampleQueue.sync {}
        XCTAssertTrue(output.hasReceived(.system))
        XCTAssertNil(output.lastSound(from: .system), "zeros aren't a sound")
    }
}
