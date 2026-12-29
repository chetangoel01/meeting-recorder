import AVFoundation

// A recording has a new file after each pause: "…-recording.caf", then
// "…-recording.2.caf" and so on. When it ends they become one. Audio is only
// deleted here once it is in the joined file, or when there is none in it.
enum RecordingParts {
    struct File: Equatable, Sendable {
        let url: URL
        // None if it can't be read.
        let duration: TimeInterval?
        let startedAt: Date
    }

    static let suffix = "recording"
    private static let joined = "joined"

    // MARK: - Names

    static func next(after first: URL) -> URL {
        var number = 2
        while FileManager.default.fileExists(atPath: named("\(number)", like: first).path) { number += 1 }
        return named("\(number)", like: first)
    }

    // The same for every part, and for the joined file.
    static func first(of url: URL) -> URL {
        let folder = url.deletingLastPathComponent()
        return folder.appending(path: "\(stem(of: url)).\(PhoneRecorder.fileExtension)")
    }

    private static func stem(of url: URL) -> String {
        let name = url.lastPathComponent
        return name.firstIndex(of: ".").map { String(name[..<$0]) } ?? name
    }

    private static func named(_ part: String, like url: URL) -> URL {
        let folder = url.deletingLastPathComponent()
        return folder.appending(path: "\(stem(of: url)).\(part).\(PhoneRecorder.fileExtension)")
    }

    // None if it isn't a part of a recording.
    static func number(of url: URL) -> Int? {
        let pieces = url.lastPathComponent.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.first?.hasSuffix("-\(suffix)") == true, pieces.last == Substring(PhoneRecorder.fileExtension) else { return nil }
        switch pieces.count {
        case 2: return 1
        case 3: return Int(pieces[1])
        default: return nil
        }
    }

    // The parts of every recording that no meeting has yet, in order.
    static func unfinished(in files: [URL], known: Set<String>) -> [[URL]] {
        let parts = files.filter { number(of: $0) != nil && !known.contains($0.lastPathComponent) }
        return Dictionary(grouping: parts, by: stem)
            // The app ended after its parts were joined and before they were
            // deleted.
            .filter { stem, _ in !known.contains("\(stem).\(joined).\(PhoneRecorder.fileExtension)") }
            .sorted { $0.key < $1.key }
            .map { $0.value.sorted { number(of: $0)! < number(of: $1)! } }
    }

    // MARK: - Joining

    // One file as a rule. All of them if they can't be joined, and none if
    // nothing was recorded.
    @concurrent
    static func join(_ parts: [URL]) async -> [File] {
        let files = parts.compactMap(file)
        guard files.count > 1 else { return files }
        let lengths = files.compactMap(\.duration)
        let url = named(joined, like: files[0].url)
        do {
            guard lengths.count == files.count else { throw CocoaError(.fileReadCorruptFile) }
            try write(files.map(\.url), to: url)
            let expected = lengths.reduce(0, +)
            guard let duration = length(of: url), abs(duration - expected) < 0.1 else {
                throw CocoaError(.fileWriteUnknown)
            }
            return [File(url: url, duration: duration, startedAt: files[0].startedAt)]
        } catch {
            try? FileManager.default.removeItem(at: url)
            return files
        }
    }

    // Once the joined file is in the queue, and the queue is on the disk.
    static func removeLeftovers(of parts: [URL], keeping saved: [File]) {
        let kept = Set(saved.map(\.url.lastPathComponent))
        let isJoined = saved.contains { number(of: $0.url) == nil }
        for url in parts where !kept.contains(url.lastPathComponent) {
            if isJoined || isEmpty(url) { try? FileManager.default.removeItem(at: url) }
        }
    }

    // None if it has nothing in it. Less than a second is no recording.
    private static func file(_ url: URL) -> File? {
        guard !isEmpty(url) else { return nil }
        let values = try? url.resourceValues(forKeys: [.creationDateKey])
        return File(url: url, duration: readableLength(of: url), startedAt: values?.creationDate ?? .now)
    }

    // A file that can't be read only counts as empty if it is too small to
    // have a second of sound in it.
    private static func isEmpty(_ url: URL) -> Bool {
        if let length = length(of: url), length >= 1 { return false }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attributes?[.size] as? Int else {
            return !FileManager.default.fileExists(atPath: url.path)
        }
        // A second is 32 kB, after a header of 4 kB.
        return size < 36_000
    }

    // None too if there is clearly more in the file than can be read.
    private static func readableLength(of url: URL) -> TimeInterval? {
        guard let length = length(of: url) else { return nil }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int ?? 0
        return Double(size) / 32_000 > length + 5 ? nil : length
    }

    static func length(of url: URL) -> TimeInterval? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        return Double(file.length) / file.fileFormat.sampleRate
    }

    private static func write(_ parts: [URL], to url: URL) throws {
        let output = try AVAudioFile(
            forWriting: url,
            settings: PhoneRecorder.settings,
            commonFormat: .pcmFormatInt16,
            interleaved: true
        )
        guard let buffer = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: 65_536) else {
            throw CocoaError(.fileWriteUnknown)
        }
        for part in parts {
            let input = try AVAudioFile(forReading: part, commonFormat: .pcmFormatInt16, interleaved: true)
            while input.framePosition < input.length {
                try input.read(into: buffer)
                guard buffer.frameLength > 0 else { break }
                try output.write(from: buffer)
            }
        }
        output.close()
    }
}
