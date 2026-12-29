import AVFoundation
import Foundation
import Testing
@testable import MeetingRecorderPhone

struct RecordingClockTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func pausesDoNotCount() {
        var clock = RecordingClock(startedAt: start)
        #expect(clock.elapsed(at: start + 60) == 60)
        clock.pause(at: start + 60)
        #expect(!clock.isRunning)
        #expect(clock.timerStart == nil)
        #expect(clock.elapsed(at: start + 500) == 60)
        clock.resume(at: start + 500)
        #expect(clock.elapsed(at: start + 510) == 70)
        // A timer that starts here shows the same.
        #expect(clock.timerStart == start + 440)
    }

    @Test func resumingTwiceChangesNothing() {
        var clock = RecordingClock(startedAt: start)
        clock.resume(at: start + 30)
        #expect(clock.elapsed(at: start + 40) == 40)
    }

    @Test func aClockSetBackNeverShowsLessThanNothing() {
        #expect(RecordingClock(startedAt: start).elapsed(at: start - 100) == 0)
    }
}

@MainActor
struct PhoneRecorderTests {
    @Test(arguments: [(Float(-160), Float(0)), (-50, 0), (-30, 0.5), (-10, 1), (0, 1)])
    func levels(power: Float, level: Float) {
        #expect(PhoneRecorder.level(ofDecibels: power) == level)
    }

    @Test func onlyRecordingsOfThisAppAreRecovered() {
        #expect(PhoneModel.isUnfinishedRecording(URL(filePath: "/r/2026-12-27-101500-recording.caf")))
        #expect(!PhoneModel.isUnfinishedRecording(URL(filePath: "/r/2026-12-27-101500-meeting.caf")))
        #expect(!PhoneModel.isUnfinishedRecording(URL(filePath: "/r/2026-12-27-101500-recording.m4a")))
    }

    // What is left when iOS ends the app in the middle of a recording: a file
    // whose length was never written down.
    @Test func aFileThatWasNeverClosedCanBeRead() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let open = folder.appending(path: "open.caf"), copy = folder.appending(path: "copy.caf")

        let file = try AVAudioFile(forWriting: open, settings: PhoneRecorder.settings)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_000))
        buffer.frameLength = 16_000
        for _ in 0..<5 { try file.write(from: buffer) }
        try FileManager.default.copyItem(at: open, to: copy)
        #expect(PhoneRecorder.length(of: copy) >= 4)
        withExtendedLifetime(file) {}
    }
}
