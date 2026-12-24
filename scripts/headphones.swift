import CoreAudio
import Foundation

// For test-sound.py: pretends that headphones are connected for a few seconds.
// The new output plays through the old one, so nothing else changes.
//
//   headphones <seconds>
var address = AudioObjectPropertyAddress(
    mSelector: kAudioHardwarePropertyDefaultOutputDevice,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain
)
let system = AudioObjectID(kAudioObjectSystemObject)

func check(_ status: OSStatus, _ step: String) {
    guard status != noErr else { return }
    print("\(step) failed (\(status))")
    exit(1)
}

var speakers = AudioObjectID(kAudioObjectUnknown)
var size = UInt32(MemoryLayout<AudioObjectID>.size)
check(AudioObjectGetPropertyData(system, &address, 0, nil, &size, &speakers), "Finding the speakers")

var property = AudioObjectPropertyAddress(
    mSelector: kAudioDevicePropertyDeviceUID,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain
)
var name: Unmanaged<CFString>?
size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
check(AudioObjectGetPropertyData(speakers, &property, 0, nil, &size, &name), "Reading their name")
let uid = name!.takeRetainedValue() as String

var headphones = AudioObjectID(kAudioObjectUnknown)
check(AudioHardwareCreateAggregateDevice([
    kAudioAggregateDeviceNameKey: "Headphones",
    kAudioAggregateDeviceUIDKey: UUID().uuidString,
    kAudioAggregateDeviceMainSubDeviceKey: uid,
    kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
] as CFDictionary, &headphones), "Making headphones")
Thread.sleep(forTimeInterval: 1)

func use(_ device: AudioObjectID) {
    var device = device
    check(AudioObjectSetPropertyData(
        system, &address, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &device
    ), "Changing the output")
}
use(headphones)
print("headphones connected, playing through \(uid)")
Thread.sleep(forTimeInterval: Double(CommandLine.arguments[1]) ?? 5)
use(speakers)
AudioHardwareDestroyAggregateDevice(headphones)
print("headphones gone")
