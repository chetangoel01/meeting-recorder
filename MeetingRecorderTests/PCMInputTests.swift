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

    private func stamp(_ hostTime: UInt64, frame: Int = 0) -> AudioTimeStamp {
        var stamp = AudioTimeStamp()
        stamp.mHostTime = hostTime
        stamp.mSampleTime = Double(frame)
        stamp.mFlags = [.hostTimeValid, .sampleTimeValid]
        return stamp
    }

    // The loudest sample of each channel, the pitch of the first one, and the
    // length in seconds.
    private func read(_ segment: AudioSegment?) throws -> (peaks: [Float], pitch: Double, duration: Double) {
        let file = try AVAudioFile(forReading: XCTUnwrap(segment).url)
        let sound = try XCTUnwrap(AVAudioPCMBuffer(
            pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)
        ))
        try file.read(into: sound)
        let channels = try XCTUnwrap(sound.floatChannelData)
        let frames = Int(sound.frameLength)
        let peaks = (0..<Int(sound.format.channelCount)).map { channel in
            (0..<frames).map { abs(channels[channel][$0]) }.max() ?? 0
        }
        // Files begin and end with a little silence of the encoder.
        let middle = frames / 4..<frames * 3 / 4
        let turns = middle.filter { channels[0][$0] < 0 && channels[0][$0 + 1] >= 0 }.count
        let rate = file.processingFormat.sampleRate
        return (peaks, Double(turns) * rate / Double(max(1, middle.count)), Double(frames) / rate)
    }

    private func receive(_ sample: CMSampleBuffer) {
        output.sampleQueue.sync { output.receive(sample, source: .microphone) }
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
                let time = start + AVAudioTime.hostTime(forSeconds: Double(block) / 100 + side.delay)
                input.push(lent.audioBufferList, at: stamp(time, frame: block * frames))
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
            let sound = try read(segment)
            XCTAssertEqual(sound.duration, 1, accuracy: 0.08)
            for peak in sound.peaks { XCTAssertEqual(peak, 0.25, accuracy: 0.1) }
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
        both.push(long.audioBufferList, at: stamp(mach_absolute_time()))
        // What comes first is the microphone of a headset, not the call.
        let second = try input(.microphone, rate: 48_000, skipping: 1)
        second.push(long.audioBufferList, at: stamp(mach_absolute_time()))

        let result = await output.finish()
        XCTAssertNil(result.failure)
        let call = try read(result.segments.first { $0.source == .system })
        XCTAssertEqual(call.duration, 1, accuracy: 0.08)
        XCTAssertLessThan(call.peaks[0], 0.05)
        XCTAssertGreaterThan(call.peaks[1], 0.15)
        let rest = try read(result.segments.first { $0.source == .microphone })
        for peak in rest.peaks { XCTAssertGreaterThan(peak, 0.15) }
    }

    // Headphones change their rate, and the device doesn't say so.
    func testSoundAtAnotherRateThanSaidIsWrittenAtItsPitch() async throws {
        let start = mach_absolute_time()
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 96_000, channels: 2, interleaved: true
        ))
        let sound = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960))
        sound.frameLength = sound.frameCapacity
        let samples = try XCTUnwrap(sound.floatChannelData?[0])
        let input = try input(.system, rate: 48_000)
        for block in 0..<150 {
            for index in 0..<1920 {
                let turn = Float((block * 960 + index / 2) % 96) / 96
                samples[index] = 0.25 * sin(2 * .pi * turn)
            }
            let time = start + AVAudioTime.hostTime(forSeconds: Double(block) / 100)
            input.push(sound.audioBufferList, at: stamp(time, frame: block * 960))
            if block.isMultiple(of: 10) { try await Task.sleep(for: .milliseconds(15)) }
        }
        let result = await output.finish()
        XCTAssertNil(result.failure)
        let segments = result.segments.sorted { $0.sourceStartTime < $1.sourceStartTime }
        XCTAssertEqual(segments.count, 2)
        let real = try read(segments.last)
        XCTAssertEqual(real.pitch, 1000, accuracy: 30)
        let offset = try XCTUnwrap(segments.last).sourceStartTime - XCTUnwrap(segments.first).sourceStartTime
        XCTAssertEqual(offset.seconds, 0.5, accuracy: 0.05)
        XCTAssertEqual(real.duration, 1, accuracy: 0.08)
    }

    // Both channels in turn at first, then one after the other: the file
    // writer fails at that, and the user's side of a meeting would be gone.
    func testAMicrophoneThatChangesItsLayoutGoesOn() async throws {
        let start = CMClockGetTime(CMClockGetHostTimeClock())
        for block in 0..<100 {
            let format = try XCTUnwrap(AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: block < 2
            ))
            let sound = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
            sound.frameLength = sound.frameCapacity
            for channel in 0..<2 {
                let samples = try XCTUnwrap(sound.floatChannelData?[channel])
                for frame in 0..<480 {
                    let turn = Float(frame % 48) / 48
                    samples[frame * sound.stride] = 0.25 * sin(2 * .pi * turn)
                }
            }
            receive(try sound.sample(at: start + CMTime(value: CMTimeValue(block), timescale: 100)))
            if block.isMultiple(of: 10) { try await Task.sleep(for: .milliseconds(15)) }
        }
        XCTAssertNil(output.writerFailure(for: .microphone))
        let result = await output.finish()
        let rest = try read(result.segments.max { $0.sourceStartTime < $1.sourceStartTime })
        XCTAssertEqual(rest.pitch, 1000, accuracy: 30)
        XCTAssertEqual(rest.duration, 0.98, accuracy: 0.08)
        for peak in rest.peaks { XCTAssertEqual(peak, 0.25, accuracy: 0.1) }
    }

    // An input that was replaced can still have sound under way.
    func testLateSoundOfAReplacedInputIsDropped() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let sound = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        sound.frameLength = sound.frameCapacity
        let old = try input(.system, rate: 48_000)
        output.reset(.system)
        old.push(sound.audioBufferList, at: stamp(mach_absolute_time()))
        output.sampleQueue.sync {}
        XCTAssertFalse(output.hasReceived(.system))
        try input(.system, rate: 48_000).push(sound.audioBufferList, at: stamp(mach_absolute_time()))
        output.sampleQueue.sync {}
        XCTAssertTrue(output.hasReceived(.system))
        XCTAssertNil(output.lastSound(from: .system), "zeros aren't a sound")
    }
}

private extension AVAudioPCMBuffer {
    func sample(at time: CMTime) throws -> CMSampleBuffer {
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(format.sampleRate)),
            presentationTimeStamp: time,
            decodeTimeStamp: .invalid
        )
        var created: CMSampleBuffer?
        CMSampleBufferCreate(
            allocator: nil,
            dataBuffer: nil,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: format.formatDescription,
            sampleCount: CMItemCount(frameLength),
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &created
        )
        let sample = try XCTUnwrap(created)
        XCTAssertEqual(CMSampleBufferSetDataBufferFromAudioBufferList(
            sample,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            bufferList: audioBufferList
        ), noErr)
        return sample
    }
}

final class SoundRateTests: XCTestCase {
    // Pieces of 512 frames, numbered as Core Audio does it.
    private func play(
        _ rate: inout SoundRate,
        at real: Double,
        seconds: Double,
        from beginning: Double = 0,
        losing isLost: (Int) -> Bool = { _ in false }
    ) {
        for piece in 0..<Int(seconds * real / 512) where !isLost(piece) {
            let frame = Double(piece * 512)
            rate.count(512, from: frame, at: beginning + frame / real)
        }
    }

    func testWhatTheDeviceSaysIsKeptWhenItFits() {
        for said in [24_000.0, 44_100, 48_000, 96_000] {
            var rate = SoundRate(said: said)
            play(&rate, at: said * 1.002, seconds: 5)
            XCTAssertEqual(rate.value, said)
        }
    }

    func testTheRealRateIsFoundWithinASecond() {
        for (said, real) in [(48_000.0, 96_000.0), (48_000, 24_000), (48_000, 16_000), (48_000, 44_100), (44_100, 48_000)] {
            var rate = SoundRate(said: said)
            play(&rate, at: real * 0.999, seconds: 0.4)
            XCTAssertEqual(rate.value, said, "too early to tell")
            play(&rate, at: real * 0.999, seconds: 0.6)
            XCTAssertEqual(rate.value, real)
        }
    }

    // A headset that switches to its call profile and back.
    func testItFollowsAChange() {
        var rate = SoundRate(said: 48_000)
        play(&rate, at: 48_000, seconds: 3)
        play(&rate, at: 24_000, seconds: 1, from: 3.2)
        XCTAssertEqual(rate.value, 24_000)
        play(&rate, at: 48_000, seconds: 1, from: 4.5)
        XCTAssertEqual(rate.value, 48_000)
    }

    // A busy Mac skips some now and then. That isn't a slower rate.
    func testLostPiecesDontCount() {
        var rate = SoundRate(said: 48_000)
        play(&rate, at: 48_000, seconds: 10) { $0 % 100 < 20 }
        XCTAssertEqual(rate.value, 48_000)
    }

    // One that belongs to no device that is known.
    func testAnUnusualRateIsTakenAsItIs() {
        var rate = SoundRate(said: 48_000)
        play(&rate, at: 37_800, seconds: 1)
        XCTAssertEqual(rate.value, 37_800, accuracy: 40)
    }
}
