import Foundation
import Observation

// The notes of the running recording. They live beside `AppModel`, so that a
// typed letter draws the note again and nothing else, and on disk beside the
// sound, so that a crash loses neither.
@MainActor
@Observable
final class LiveNotebook {
    var notes = LiveNotes() {
        didSet { if notes != oldValue { save() } }
    }

    // Where the recording is kept while it runs.
    @ObservationIgnored var directory: URL? {
        didSet { if directory != oldValue { save() } }
    }
    @ObservationIgnored private var saving: Task<Void, Never>?

    // Half a second after the last letter.
    private func save() {
        saving?.cancel()
        guard let directory else { return }
        saving = Task { [notes] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            Self.write(notes.text, in: directory)
        }
    }

    private static func write(_ text: String?, in directory: URL) {
        let url = url(in: directory)
        if let text {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // What belongs to the recording that stops now. It is on disk by then, in
    // case the sound can only be put together at the next launch.
    func finish() -> String? {
        saving?.cancel()
        let text = notes.text
        if let directory { Self.write(text, in: directory) }
        return text
    }

    // Once the notes belong to a meeting.
    func clear() {
        directory = nil
        notes = LiveNotes()
    }

    // Nothing was recorded, so they stay for the next recording. When the sound
    // is still to be recovered, they are beside it and come back with it.
    func keepUnlessRecoverable() {
        if let directory, FileManager.default.fileExists(atPath: directory.path) { return clear() }
        directory = nil
    }

    static func text(in directory: URL) -> String? {
        try? String(contentsOf: url(in: directory), encoding: .utf8)
    }

    private static func url(in directory: URL) -> URL {
        directory.appending(path: "notes.txt")
    }
}
