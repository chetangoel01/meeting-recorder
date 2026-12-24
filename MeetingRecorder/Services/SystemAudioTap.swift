import AVFoundation
import CoreAudio
import CoreMedia
import OSLog

// The call's side of a recording: everything that plays on this Mac except
// this app, through a Core Audio process tap. Whole apps can't be picked out,
// because browsers play their calls from helper processes. The screen isn't
// involved, so macOS neither shows it as shared nor holds back notifications.
//
// macOS asks for permission when a tap starts for the first time, and the call
// that starts it returns only once the user has answered. So all of this
// happens on a queue of its own.
final class SystemAudioTap: @unchecked Sendable {
    // What the tap was opened for. Headphones that come or go change it, and
    // so does a Bluetooth headset that switches to its call profile, which
    // plays at another rate.
    private struct Route: Equatable {
        var output = AudioObjectID(kAudioObjectUnknown)
        var outputRate = 0.0
        var deviceRate = 0.0
    }

    private static let logger = Logger(subsystem: "com.chetangoel.MeetingRecorder", category: "Capture")

    private let queue = DispatchQueue(label: "MeetingRecorder.SystemAudioTap", qos: .userInitiated)
    // All of these belong to the queue.
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var callback: AudioDeviceIOProcID?
    private var route: Route?

    deinit { close() }

    func start(output: SegmentedAudioCapture) async throws {
        let generation = output.generation(of: .system)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            queue.async { [self] in
                do {
                    close()
                    try open(output: output, generation: generation)
                    continuation.resume()
                } catch {
                    close()
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // Doesn't wait: the next start does, on the queue.
    func stop() {
        queue.async { [self] in close() }
    }

    // Another output is in use by now, or the same one at another rate.
    func routeChanged() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: route.map { $0 != currentRoute } ?? false)
            }
        }
    }

    // Headphones came or went, or the user picked another output or
    // microphone. This goes on for as long as the app runs.
    static func watchDevices(_ changed: @escaping @MainActor @Sendable () -> Void) {
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultInputDevice] {
            AudioObjectID.system.watch(selector, changed)
        }
    }

    private var currentRoute: Route {
        let output = AudioObjectID.system.object(kAudioHardwarePropertyDefaultOutputDevice)
        return Route(output: output, outputRate: output.nominalRate, deviceRate: device.nominalRate)
    }

    // MARK: - Opening and closing

    private func open(output: SegmentedAudioCapture, generation: Int) throws {
        let speakers = AudioObjectID.system.object(kAudioHardwarePropertyDefaultOutputDevice)
        let speakersRate = speakers.nominalRate

        let ownProcess = AudioObjectID.ownProcess
        let description = CATapDescription(
            stereoGlobalTapButExcludeProcesses: ownProcess == kAudioObjectUnknown ? [] : [ownProcess]
        )
        description.name = "Meeting Recorder"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try Self.check(AudioHardwareCreateProcessTap(description, &tap), "The tap")

        var parts: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Meeting Recorder",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            // Otherwise it would wait for the first sound, and a call in
            // which nobody has spoken yet would look like a failed start.
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        // A tap has no clock of its own. The output's clock keeps the sound
        // coming while nothing plays.
        let clock = speakers.clockDevice
        if let uid = clock.text(kAudioDevicePropertyDeviceUID) {
            parts[kAudioAggregateDeviceMainSubDeviceKey] = uid
            parts[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: uid]]
        }
        try Self.check(AudioHardwareCreateAggregateDevice(parts as CFDictionary, &device), "The recording device")

        // A headset brings its microphone along, and the tap comes after it.
        let microphones = clock.streams(kAudioObjectPropertyScopeInput).count
        let streams = tapStreams(after: microphones)
        let rate = device.nominalRate > 0 ? device.nominalRate : 48_000
        let first = max(0, min(microphones, streams.count - 1))
        guard let input = PCMInput(
            rate: rate, source: .system, output: output, generation: generation, skippingBuffers: first
        ) else { throw RecordingError.couldNotCreateRecording }

        var callback: AudioDeviceIOProcID?
        try Self.check(AudioDeviceCreateIOProcIDWithBlock(&callback, device, nil) { _, sound, time, _, _ in
            input.push(sound, at: time.pointee)
        }, "The callback")
        self.callback = callback
        if first > 0, let callback { leaveMicrophonesAlone(first, of: streams.count, callback) }

        let status = AudioDeviceStart(device, callback)
        guard status != Self.timedOut else { throw RecordingError.systemAudioNotAllowed }
        try Self.check(status, "Starting")

        route = Route(output: speakers, outputRate: speakersRate, deviceRate: device.nominalRate)
        Self.logger.info(
            "System audio open: \(clock.text(kAudioObjectPropertyName) ?? "no output", privacy: .public), \(rate, privacy: .public) Hz, stream \(first + 1, privacy: .public) of \(streams.count, privacy: .public)"
        )
    }

    private func close() {
        if let callback {
            AudioDeviceStop(device, callback)
            AudioDeviceDestroyIOProcID(device, callback)
        }
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        callback = nil
        device = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
        route = nil
    }

    // A new device takes a moment until it has all its streams.
    private func tapStreams(after microphones: Int) -> [AudioObjectID] {
        for _ in 0..<50 {
            let streams = device.streams(kAudioObjectPropertyScopeInput)
            if streams.count > microphones { return streams }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return device.streams(kAudioObjectPropertyScopeInput)
    }

    // The microphone of a headset would run along with its speakers, and
    // switch a headset to its call profile. The recording opens the
    // microphone it wants by itself.
    private func leaveMicrophonesAlone(_ microphones: Int, of streams: Int, _ callback: AudioDeviceIOProcID) {
        guard let flags = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn) else { return }
        let size = flags + streams * MemoryLayout<UInt32>.stride
        let usage = UnsafeMutableRawPointer.allocate(
            byteCount: size,
            alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment
        )
        defer { usage.deallocate() }
        usage.storeBytes(of: unsafeBitCast(callback, to: UnsafeMutableRawPointer.self), as: UnsafeMutableRawPointer.self)
        usage.storeBytes(
            of: UInt32(streams),
            toByteOffset: MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mNumberStreams) ?? flags,
            as: UInt32.self
        )
        for index in 0..<streams {
            usage.storeBytes(
                of: index < microphones ? 0 : 1,
                toByteOffset: flags + index * MemoryLayout<UInt32>.stride,
                as: UInt32.self
            )
        }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyIOProcStreamUsage,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(size), usage)
        if status != noErr {
            Self.logger.error("The headset's microphone couldn't be left out (\(status, privacy: .public))")
        }
    }

    // What starting returns when nobody has answered macOS's question.
    private static let timedOut = OSStatus(MACH_RCV_TIMED_OUT)

    private static func check(_ status: OSStatus, _ step: String) throws {
        guard status != noErr else { return }
        throw SystemAudioError(step: step, status: status)
    }
}

private struct SystemAudioError: LocalizedError {
    let step: String
    let status: OSStatus

    var errorDescription: String? { "macOS didn’t open the call’s audio. \(step) failed (\(status))." }
}

// MARK: - Copying

// Core Audio lends its buffers only while its callback runs, and the callback
// mustn't wait for anything. So the sound is copied into buffers made ahead of
// time and handed on, in order, on the recording's own queue.
final class PCMInput: @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.chetangoel.MeetingRecorder", category: "Capture")
    // More than a second of sound, for when the disk is busy.
    private static let slotCount = 128
    private static let slotFrames: AVAudioFrameCount = 4096

    private let source: AudioSource
    private let output: SegmentedAudioCapture
    private let generation: Int
    private let skippedBuffers: Int
    private let slots: [AVAudioPCMBuffer]
    private let free: DispatchSemaphore
    // Only the callback uses these.
    private var next = 0
    private var lost = 0
    private var rate: SoundRate
    // This one belongs to the recording's queue.
    private var format: AVAudioFormat

    init?(
        rate: Double,
        source: AudioSource,
        output: SegmentedAudioCapture,
        generation: Int,
        skippingBuffers skipped: Int = 0
    ) {
        guard let format = Self.format(rate: rate) else { return nil }
        self.format = format
        self.rate = SoundRate(said: rate)
        slots = (0..<Self.slotCount).compactMap { _ in AVAudioPCMBuffer(pcmFormat: format, frameCapacity: Self.slotFrames) }
        free = DispatchSemaphore(value: slots.count)
        self.source = source
        self.output = output
        skippedBuffers = skipped
        self.generation = generation
    }

    private static func format(rate: Double) -> AVAudioFormat? {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: true)
    }

    func push(_ list: UnsafePointer<AudioBufferList>, at stamp: AudioTimeStamp) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list)).dropFirst(skippedBuffers)
        guard let frames = Self.frameCount(buffers) else { return }
        var time = CMClockMakeHostTimeFromSystemUnits(stamp.mHostTime == 0 ? mach_absolute_time() : stamp.mHostTime)
        rate.count(frames, from: stamp.mSampleTime, at: time.seconds)
        // One slot is enough for nearly every device. A longer piece takes
        // several.
        var start = 0
        while start < frames {
            let count = min(frames - start, Int(Self.slotFrames))
            guard free.wait(timeout: .now()) == .success else {
                lost += count
                return
            }
            Self.copy(buffers, from: start, count: count, to: slots[next])
            handOn(next, at: time, rate: rate.value)
            start += count
            time = time + CMTime(value: CMTimeValue(count), timescale: CMTimeScale(rate.value))
            next = (next + 1) % slots.count
        }
    }

    private static func frameCount(_ buffers: Slice<UnsafeMutableAudioBufferListPointer>) -> Int? {
        guard let first = buffers.first, first.mData != nil, first.mNumberChannels > 0 else { return nil }
        return Int(first.mDataByteSize) / (Int(first.mNumberChannels) * MemoryLayout<Float>.stride)
    }

    // Both sides of the call arrive in one buffer, or in a buffer each. One
    // side alone counts for both.
    private static func copy(
        _ buffers: Slice<UnsafeMutableAudioBufferListPointer>,
        from start: Int,
        count: Int,
        to slot: AVAudioPCMBuffer
    ) {
        slot.frameLength = AVAudioFrameCount(count)
        guard let first = buffers.first,
              let left = first.mData?.assumingMemoryBound(to: Float.self),
              let target = slot.floatChannelData?[0]
        else { return }
        let channels = Int(first.mNumberChannels)
        if channels == 2 {
            target.update(from: left + 2 * start, count: 2 * count)
            return
        }
        var right = left + (channels > 1 ? 1 : 0)
        if channels == 1, let second = buffers.dropFirst().first, second.mDataByteSize == first.mDataByteSize,
           let data = second.mData?.assumingMemoryBound(to: Float.self) {
            right = data
        }
        for frame in 0..<count {
            target[2 * frame] = left[(start + frame) * channels]
            target[2 * frame + 1] = right[(start + frame) * channels]
        }
    }

    private func handOn(_ slot: Int, at time: CMTime, rate: Double) {
        let lost = lost
        self.lost = 0
        output.sampleQueue.async { [self] in
            defer { free.signal() }
            if lost > 0 {
                Self.logger.error("\(self.source.rawValue, privacy: .public): \(lost, privacy: .public) frames came too fast and are lost")
            }
            guard output.isCurrent(source, generation: generation) else { return }
            if rate != format.sampleRate, let real = Self.format(rate: rate) {
                Self.logger.info("\(self.source.rawValue, privacy: .public): \(rate, privacy: .public) Hz arrive instead of \(self.format.sampleRate, privacy: .public)")
                format = real
            }
            guard let sample = Self.sampleBuffer(slots[slot], format, at: time) else {
                output.conversionFailed(source)
                return
            }
            output.receive(sample, source: source)
        }
    }

    private static func sampleBuffer(_ sound: AVAudioPCMBuffer, _ format: AVAudioFormat, at time: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(format.sampleRate)),
            presentationTimeStamp: time,
            decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreate(
            allocator: nil,
            dataBuffer: nil,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: format.formatDescription,
            sampleCount: CMItemCount(sound.frameLength),
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sample
        ) == noErr, let sample,
        CMSampleBufferSetDataBufferFromAudioBufferList(
            sample,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            bufferList: sound.audioBufferList
        ) == noErr
        else { return nil }
        return sample
    }
}

// How fast sound really arrives. A device doesn't always say it right, above
// all while headphones change to another rate, and at the wrong one everybody
// would talk too slowly or too fast.
struct SoundRate {
    private static let usual: [Double] = [
        8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000, 88200, 96000, 176_400, 192_000,
    ]
    // Seconds, long enough to tell 44.1 from 48 kHz with certainty.
    private static let stretch = 0.5
    // Every clock is a little off.
    private static let tolerance = 0.04

    private(set) var value: Double
    private var beginning: (number: Double, seconds: Double)?
    private var next = 0.0

    init(said: Double) {
        value = said
    }

    // Core Audio numbers the frames. When some are missing, or it starts to
    // count anew, so does this.
    mutating func count(_ frames: Int, from number: Double, at seconds: Double) {
        let goesOn = abs(number - next) < 1
        next = number + Double(frames)
        guard goesOn, let beginning else {
            self.beginning = (number, seconds)
            return
        }
        let time = seconds - beginning.seconds
        guard time >= Self.stretch else { return }
        self.beginning = (number, seconds)
        let measured = (number - beginning.number) / time
        guard abs(measured / value - 1) > Self.tolerance else { return }
        value = Self.usual.first { abs(measured / $0 - 1) <= Self.tolerance } ?? measured.rounded()
    }
}

// MARK: - Asking Core Audio

private extension AudioObjectID {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    // Unknown until the app has used audio for the first time. Then there is
    // nothing of its own to leave out either.
    static var ownProcess: AudioObjectID {
        var address = Self.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var process = getpid()
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(
            system, &address, UInt32(MemoryLayout<pid_t>.size), &process, &size, &object
        ) == noErr else { return AudioObjectID(kAudioObjectUnknown) }
        return object
    }

    private static func address(
        _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    func value<Value: BitwiseCopyable>(_ selector: AudioObjectPropertySelector, initial: Value) -> Value? {
        guard self != kAudioObjectUnknown else { return nil }
        var address = Self.address(selector)
        var value = initial
        var size = UInt32(MemoryLayout<Value>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(self, &address, 0, nil, &size, $0)
        }
        return status == noErr ? value : nil
    }

    func watch(_ selector: AudioObjectPropertySelector, _ changed: @escaping @MainActor @Sendable () -> Void) {
        var address = Self.address(selector)
        AudioObjectAddPropertyListenerBlock(self, &address, DispatchQueue.main) { _, _ in
            MainActor.assumeIsolated { changed() }
        }
    }

    func object(_ selector: AudioObjectPropertySelector) -> AudioObjectID {
        value(selector, initial: AudioObjectID(kAudioObjectUnknown)) ?? AudioObjectID(kAudioObjectUnknown)
    }

    func text(_ selector: AudioObjectPropertySelector) -> String? {
        guard self != kAudioObjectUnknown else { return nil }
        var address = Self.address(selector)
        var text: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(self, &address, 0, nil, &size, &text) == noErr else { return nil }
        return text?.takeRetainedValue() as String?
    }

    func streams(_ scope: AudioObjectPropertyScope) -> [AudioObjectID] {
        guard self != kAudioObjectUnknown else { return [] }
        var address = Self.address(kAudioDevicePropertyStreams, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var streams = [AudioObjectID](
            repeating: AudioObjectID(kAudioObjectUnknown),
            count: Int(size) / MemoryLayout<AudioObjectID>.stride
        )
        guard AudioObjectGetPropertyData(self, &address, 0, nil, &size, &streams) == noErr else { return [] }
        return streams
    }

    var nominalRate: Double { value(kAudioDevicePropertyNominalSampleRate, initial: 0.0) ?? 0 }

    // One combined device can't be part of another. A Multi-Output Device
    // lends the clock of the output that it follows itself.
    var clockDevice: AudioObjectID {
        guard value(kAudioDevicePropertyTransportType, initial: UInt32(0)) == kAudioDeviceTransportTypeAggregate,
              let main = text(kAudioAggregateDevicePropertyMainSubDevice)
        else { return self }
        let device = AudioObjectID.device(uid: main)
        return device == kAudioObjectUnknown ? self : device
    }

    private static func device(uid: String) -> AudioObjectID {
        var address = Self.address(kAudioHardwarePropertyTranslateUIDToDevice)
        var uid = uid as CFString
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafePointer(to: &uid) {
            AudioObjectGetPropertyData(system, &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &device)
        }
        return status == noErr ? device : AudioObjectID(kAudioObjectUnknown)
    }
}
