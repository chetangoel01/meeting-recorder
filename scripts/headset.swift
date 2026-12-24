import CoreAudio
import Foundation

// For test-sound.py: pretends that a headset is connected for a few seconds.
// It plays through the Mac's own output, but at another rate, like a headset
// in a call.
//
//   headset <seconds>
let system = AudioObjectID(kAudioObjectSystemObject)

func check(_ status: OSStatus, _ step: String) {
    guard status != noErr else { return }
    print("\(step) failed (\(status))")
    exit(1)
}

// With the time, to compare it with what the app logs.
func report(_ what: String) {
    let clock = DateFormatter()
    clock.dateFormat = "HH:mm:ss.S"
    print("| \(clock.string(from: .now))  \(what)")
}

func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
        mSelector: selector,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
}

func read<Value>(_ selector: AudioObjectPropertySelector, of object: AudioObjectID, into value: inout Value) {
    var address = address(selector)
    var size = UInt32(MemoryLayout<Value>.size)
    let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
    check(status, "Reading \(selector)")
}

func write<Value>(_ value: Value, _ selector: AudioObjectPropertySelector, of object: AudioObjectID) {
    var address = address(selector)
    let status = withUnsafePointer(to: value) {
        AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<Value>.size), $0)
    }
    check(status, "Changing \(selector)")
}

func rates(of device: AudioObjectID) -> [Double] {
    var address = address(kAudioDevicePropertyAvailableNominalSampleRates)
    var size: UInt32 = 0
    check(AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size), "Counting the rates")
    var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.stride)
    check(AudioObjectGetPropertyData(device, &address, 0, nil, &size, &ranges), "Reading the rates")
    return ranges.flatMap { [$0.mMinimum, $0.mMaximum] }
}

var speakers = AudioObjectID(kAudioObjectUnknown)
read(kAudioHardwarePropertyDefaultOutputDevice, of: system, into: &speakers)
var name: Unmanaged<CFString>?
read(kAudioDevicePropertyDeviceUID, of: speakers, into: &name)
let uid = name!.takeRetainedValue() as String
var usualRate = 0.0
read(kAudioDevicePropertyNominalSampleRate, of: speakers, into: &usualRate)

var headset = AudioObjectID(kAudioObjectUnknown)
check(AudioHardwareCreateAggregateDevice([
    kAudioAggregateDeviceNameKey: "Headset",
    kAudioAggregateDeviceUIDKey: UUID().uuidString,
    kAudioAggregateDeviceMainSubDeviceKey: uid,
    kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
] as CFDictionary, &headset), "Making a headset")
Thread.sleep(forTimeInterval: 1)

let rate = rates(of: headset).filter { $0 >= 16_000 && $0 != usualRate }.min() ?? usualRate
write(headset, kAudioHardwarePropertyDefaultOutputDevice, of: system)
write(rate, kAudioDevicePropertyNominalSampleRate, of: headset)
report("Headset connected, \(Int(rate)) Hz instead of \(Int(usualRate)) Hz")
Thread.sleep(forTimeInterval: Double(CommandLine.arguments[1]) ?? 5)
write(speakers, kAudioHardwarePropertyDefaultOutputDevice, of: system)
AudioHardwareDestroyAggregateDevice(headset)
write(usualRate, kAudioDevicePropertyNominalSampleRate, of: speakers)
report("Headset gone")
