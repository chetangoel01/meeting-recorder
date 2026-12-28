import AudioToolbox
import AVFoundation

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
