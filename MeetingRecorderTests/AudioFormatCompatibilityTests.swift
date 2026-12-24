import AVFoundation
import XCTest
@testable import MeetingRecorder

final class AudioFormatCompatibilityTests: XCTestCase {
    private func format(rate: Double, channels: UInt32, interleaved: Bool = false) -> CMFormatDescription {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: interleaved)!
            .formatDescription
    }

    func testTheSameFormatStaysOnTheSameWriter() {
        XCTAssertTrue(AudioFormatCompatibility.isCompatible(
            format(rate: 48_000, channels: 2), format(rate: 48_000, channels: 2)
        ))
    }

    func testSampleRateChangeRotatesTheWriter() {
        XCTAssertFalse(AudioFormatCompatibility.isCompatible(
            format(rate: 48_000, channels: 1), format(rate: 16_000, channels: 1)
        ))
    }

    func testChannelCountChangeRotatesTheWriter() {
        XCTAssertFalse(AudioFormatCompatibility.isCompatible(
            format(rate: 48_000, channels: 1), format(rate: 48_000, channels: 2)
        ))
    }

    func testAnotherLayoutRotatesTheWriter() {
        XCTAssertFalse(AudioFormatCompatibility.isCompatible(
            format(rate: 48_000, channels: 2, interleaved: true), format(rate: 48_000, channels: 2)
        ))
    }
}

// A recording whose call is over goes on while people talk, so the app has to
// hear them in every format the sound arrives in.
final class LoudnessTests: XCTestCase {
    private func sound<Sample>(_ samples: [Sample], frames: Int, _ format: AVAudioFormat?) throws -> CMSampleBuffer {
        let format = try XCTUnwrap(format)
        let size = samples.count * MemoryLayout<Sample>.stride
        var created: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil,
            memoryBlock: nil,
            blockLength: size,
            blockAllocator: nil,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: size,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &created
        )
        let data = try XCTUnwrap(created)
        try samples.withUnsafeBytes { bytes in
            let start = try XCTUnwrap(bytes.baseAddress)
            CMBlockBufferReplaceDataBytes(with: start, blockBuffer: data, offsetIntoDestination: 0, dataLength: size)
        }

        var sampleBuffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil,
            dataBuffer: data,
            formatDescription: format.formatDescription,
            sampleCount: frames,
            presentationTimeStamp: .zero,
            packetDescriptions: nil,
            sampleBufferOut: &sampleBuffer
        )
        return try XCTUnwrap(sampleBuffer)
    }

    // The call arrives like this: all of the left side, then all of the right.
    func testAVoiceOnOneSideOfTheCallCounts() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)
        let silence = [Float](repeating: 0, count: 480)
        let voice = (0..<480).map { Float($0.isMultiple(of: 2) ? 0.25 : -0.25) }

        let call = try sound(silence + voice, frames: 480, format)
        XCTAssertEqual(try XCTUnwrap(call.loudness), 0.25, accuracy: 0.001)
        XCTAssertEqual(try sound(silence + silence, frames: 480, format).loudness, 0)
    }

    func testAMicrophoneWithWholeNumbersCounts() throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)
        let voice = (0..<160).map { Int16($0.isMultiple(of: 2) ? 8_192 : -8_192) }

        let microphone = try sound(voice, frames: 160, format)
        XCTAssertEqual(try XCTUnwrap(microphone.loudness), 0.25, accuracy: 0.001)
    }
}
