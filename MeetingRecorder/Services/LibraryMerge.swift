import CryptoKit
import Foundation

// Brings the notes of one folder into another, for when they move to iCloud
// Drive or back. It can be run again at any time: what is there already stays
// as it is, and nothing is ever overwritten without a copy.
struct LibraryMerge {
    let source: URL
    let destination: URL
    let files: LibraryFiles
    // Where notes go that were replaced by a newer version.
    let replaced: URL

    // Returns the files that could not be compared yet, because the other
    // version is still in iCloud.
    func run() throws -> [URL] {
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        // The names are unique across folders, so a meeting that was filed
        // elsewhere in the meantime stays there.
        var known: [String: URL] = [:]
        for file in Self.files(in: destination) { known[file.lastPathComponent] = file }

        var waiting: [URL] = []
        for file in Self.files(in: source) {
            let folder = Self.folder(of: file, in: source)
            if let folder {
                try FileManager.default.createDirectory(
                    at: destination.appending(path: folder, directoryHint: .isDirectory),
                    withIntermediateDirectories: true
                )
            }
            guard let existing = known[file.lastPathComponent] else {
                let copy = [folder, file.lastPathComponent].compactMap { $0 }
                    .reduce(destination) { $0.appending(path: $1) }
                guard !FileManager.default.fileExists(atPath: Self.placeholder(for: copy).path) else {
                    waiting.append(file)
                    continue
                }
                try files.copy(file, to: copy)
                guard Self.haveSameContents(file, copy) else { throw CocoaError(.fileWriteUnknown) }
                continue
            }
            guard LibraryFiles.isDownloaded(existing) else {
                waiting.append(file)
                continue
            }
            guard !Self.haveSameContents(file, existing), Self.modified(file) > Self.modified(existing) else { continue }
            try FileManager.default.createDirectory(at: replaced, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: existing, to: Self.freeName(for: existing, in: replaced))
            try files.write(try String(contentsOf: file, encoding: .utf8), to: existing)
        }
        return waiting
    }

    // Puts what has been brought over out of the way, so it isn't there twice.
    // The folders stay behind only as long as something in them waits.
    static func setAside(_ source: URL, into backup: URL, except waiting: [URL]) throws {
        let waiting = Set(waiting.map(\.standardizedFileURL.path))
        for file in files(in: source) where !waiting.contains(file.standardizedFileURL.path) {
            let folder = folder(of: file, in: source).map { backup.appending(path: $0, directoryHint: .isDirectory) } ?? backup
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: file, to: freeName(for: file, in: folder))
        }
        for folder in subfolders(of: source) where contents(of: folder, hidden: true).allSatisfy({ $0.lastPathComponent == ".DS_Store" }) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: - Files

    // Notes are in the folder itself or one below.
    static func files(in root: URL) -> [URL] {
        ([root] + subfolders(of: root)).flatMap { contents(of: $0) }
            .filter { !isDirectory($0) }
            .sorted { $0.path < $1.path }
    }

    static func subfolders(of root: URL) -> [URL] {
        contents(of: root).filter(isDirectory)
    }

    // iCloud Drive keeps the place of a file that isn't here yet.
    static func placeholder(for url: URL) -> URL {
        url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).icloud")
    }

    private static func contents(of folder: URL, hidden: Bool = false) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: hidden ? [] : [.skipsHiddenFiles]
        )) ?? []
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private static func folder(of file: URL, in root: URL) -> String? {
        let parent = file.deletingLastPathComponent()
        return parent.standardizedFileURL.path == root.standardizedFileURL.path ? nil : parent.lastPathComponent
    }

    private static func modified(_ url: URL) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantPast
    }

    private static func haveSameContents(_ first: URL, _ second: URL) -> Bool {
        FileManager.default.contentsEqual(atPath: first.path, andPath: second.path)
    }

    static func freeName(for file: URL, in folder: URL) -> URL {
        var url = folder.appending(path: file.lastPathComponent)
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appending(path: "\(counter) \(file.lastPathComponent)")
            counter += 1
        }
        return url
    }
}

// Two devices changed the same note before they heard of each other. iCloud
// Drive picks one version; the other is kept as a note of its own.
enum OtherVersion {
    // The name and the ID come from the text, so both devices make the same
    // copy instead of one each.
    static func note(from text: String, of url: URL, date: Date) -> (name: String, text: String)? {
        let digest = SHA256.hash(data: Data(text.utf8))
        let mark = digest.prefix(4).map { String(format: "%02x", $0) }.joined()
        let filename = url.lastPathComponent
        let suffix = filename.lowercased().hasSuffix(TranscriptStore.transcriptSuffix) ? TranscriptStore.transcriptSuffix : ".md"
        guard filename.lowercased().hasSuffix(suffix) else { return nil }
        let base = "\(filename.dropLast(suffix.count))-\(mark)"

        // A transcript has no ID or title to change.
        guard suffix == ".md" else { return ("\(base).md", text) }
        var note = MeetingNote.parse(text, fileURL: url, fallbackDate: date)
        note.id = NSUUID(uuidBytes: Array(digest.prefix(16))) as UUID
        note.title += " (Other Version)"
        // Nothing to point to means that the text itself has the transcript.
        return ("\(base).md", note.renderedNote())
    }
}
