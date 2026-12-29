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
        #expect(try #require(RecordingParts.length(of: copy)) >= 4)
        withExtendedLifetime(file) {}
    }
}

struct RecordingPartsTests {
    private let folder: URL

    init() throws {
        folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    // Every sample has the same value, so the test sees whose sound it is.
    private func write(_ name: String, seconds: Double, value: Int16 = 1) throws -> URL {
        let url = folder.appending(path: name)
        let file = try AVAudioFile(forWriting: url, settings: PhoneRecorder.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        let count = AVAudioFrameCount(seconds * 16_000)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: max(count, 1)))
        buffer.frameLength = count
        for index in 0..<Int(count) { buffer.int16ChannelData![0][index] = value }
        if count > 0 { try file.write(from: buffer) }
        file.close()
        return url
    }

    // The sound as "value×count", so a failure says where it went wrong.
    private func sound(in url: URL) throws -> [String] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096))
        var runs: [(value: Int16, count: Int)] = []
        // One read may bring less than the buffer holds.
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard buffer.frameLength > 0 else { break }
            for index in 0..<Int(buffer.frameLength) {
                let value = buffer.int16ChannelData![0][index]
                if runs.last?.value == value { runs[runs.count - 1].count += 1 } else { runs.append((value, 1)) }
            }
        }
        return runs.map { "\($0.value)×\($0.count)" }
    }

    private var names: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    // December 29: two other apps played something during a meeting, and only
    // the last of its three parts was left.
    @Test func everyPartEndsUpInTheRecording() async throws {
        let first = try write("a-recording.caf", seconds: 6, value: 100)
        let second = RecordingParts.next(after: first)
        #expect(second.lastPathComponent == "a-recording.2.caf")
        _ = try write(second.lastPathComponent, seconds: 3, value: 200)
        let third = RecordingParts.next(after: first)
        #expect(third.lastPathComponent == "a-recording.3.caf")
        _ = try write(third.lastPathComponent, seconds: 2, value: 300)

        let saved = await RecordingParts.join([first, second, third])
        #expect(saved.count == 1)
        #expect(saved.first?.duration == 11)
        #expect(try sound(in: #require(saved.first).url) == ["100×96000", "200×48000", "300×32000"])
        // Nothing goes before the queue is saved.
        #expect(names.count == 4)
        RecordingParts.removeLeftovers(of: [first, second, third], keeping: saved)
        #expect(names == ["a-recording.joined.caf"])
    }

    @Test func aRecordingWithoutPausesStaysAsItIs() async throws {
        let url = try write("a-recording.caf", seconds: 4)
        let saved = await RecordingParts.join([url])
        #expect(saved.map(\.url) == [url])
        RecordingParts.removeLeftovers(of: [url], keeping: saved)
        #expect(names == ["a-recording.caf"])
    }

    @Test func nothingRecordedLeavesNothing() async throws {
        let url = try write("a-recording.caf", seconds: 0.2)
        let saved = await RecordingParts.join([url])
        #expect(saved.isEmpty)
        RecordingParts.removeLeftovers(of: [url], keeping: saved)
        #expect(names.isEmpty)
    }

    // Before, a file that couldn't be read counted as empty and was deleted.
    @Test func whatCannotBeReadIsKept() async throws {
        let good = try write("a-recording.caf", seconds: 4)
        let broken = folder.appending(path: "a-recording.2.caf")
        try Data(repeating: 7, count: 200_000).write(to: broken)
        let saved = await RecordingParts.join([good, broken])
        #expect(saved.map(\.url) == [good, broken])
        #expect(saved.last?.duration == nil)
        RecordingParts.removeLeftovers(of: [good, broken], keeping: saved)
        #expect(names == ["a-recording.2.caf", "a-recording.caf"])
    }

    @Test func partsOfOneRecordingAreRecoveredTogether() {
        let files = [
            "b-recording.caf", "a-recording.10.caf", "a-recording.2.caf", "a-recording.caf",
            // Not recordings of this app, or not only parts.
            "c-meeting.caf", "c-recording.m4a", "a-recording.joined.caf", "a-recording.notes.txt",
        ].map { folder.appending(path: $0) }
        let found = RecordingParts.unfinished(in: files, known: []).map { $0.map(\.lastPathComponent) }
        #expect(found == [["a-recording.caf", "a-recording.2.caf", "a-recording.10.caf"], ["b-recording.caf"]])
        // The meeting is in the queue, only its parts were left behind.
        #expect(RecordingParts.unfinished(in: files, known: ["a-recording.joined.caf", "b-recording.caf"]).isEmpty)
    }
}
