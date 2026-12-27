import Foundation
import Testing
@testable import MeetingRecorder

// Notes that move to iCloud Drive and back. The container is an ordinary
// folder here; what iCloud itself does can't be tested without an account.
struct LibraryMergeTests {
    private let root = URL.temporaryDirectory.appending(path: "LibraryMerge-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var local: URL { root.appending(path: "Local") }
    private var cloud: URL { root.appending(path: "Cloud") }
    private var replaced: URL { root.appending(path: "Replaced") }
    private var backup: URL { root.appending(path: "Backup") }

    private func write(_ text: String, _ path: String, in folder: URL, modified: TimeInterval = 1_000) throws {
        let url = folder.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: url.path)
    }

    private func read(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: path), encoding: .utf8)
    }

    @discardableResult
    private func merge() throws -> [URL] {
        try LibraryMerge(source: local, destination: cloud, files: LibraryFiles(isInCloud: false), replaced: replaced).run()
    }

    @Test func everythingArrivesInItsFolder() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try write("a", "a.md", in: local)
        try write("b", "Product/b.md", in: local)
        try write("bt", "Product/b.transcript.md", in: local)
        #expect(try merge().isEmpty)
        #expect(read("a.md", in: cloud) == "a")
        #expect(read("Product/b.md", in: cloud) == "b")
        #expect(read("Product/b.transcript.md", in: cloud) == "bt")
        #expect(read("a.md", in: local) == "a")
    }

    @Test func theNewerVersionStaysAndTheOtherIsKept() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try write("newer here", "a.md", in: local, modified: 2_000)
        try write("older there", "a.md", in: cloud, modified: 1_000)
        try write("older here", "b.md", in: local, modified: 1_000)
        try write("newer there", "b.md", in: cloud, modified: 2_000)
        try merge()
        #expect(read("a.md", in: cloud) == "newer here")
        #expect(read("a.md", in: replaced) == "older there")
        #expect(read("b.md", in: cloud) == "newer there")
        #expect(read("b.md", in: replaced) == nil)
    }

    @Test func aMeetingThatWasFiledElsewhereIsNotDoubled() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try write("a", "a.md", in: local)
        try write("a", "Product/a.md", in: cloud)
        try merge()
        #expect(read("a.md", in: cloud) == nil)
        #expect(LibraryMerge.files(in: cloud).count == 1)
    }

    @Test func aFileStillInCloudWaits() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try write("a", "a.md", in: local)
        try write("b", "b.md", in: local)
        try write("", ".a.md.icloud", in: cloud)
        let waiting = try merge()
        #expect(waiting.map(\.lastPathComponent) == ["a.md"])
        try LibraryMerge.setAside(local, into: backup, except: waiting)
        #expect(read("a.md", in: local) == "a")
        #expect(read("b.md", in: local) == nil)
        #expect(read("b.md", in: backup) == "b")
    }

    @Test func settingAsideKeepsEveryFile() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try write("first", "Product/a.md", in: backup)
        try write("second", "Product/a.md", in: local)
        try LibraryMerge.setAside(local, into: backup, except: [])
        #expect(read("Product/a.md", in: backup) == "first")
        #expect(read("Product/2 a.md", in: backup) == "second")
        #expect(LibraryMerge.subfolders(of: local).isEmpty)
    }

    @Test func runningItAgainChangesNothing() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try write("a", "Product/a.md", in: local)
        try merge()
        try merge()
        #expect(LibraryMerge.files(in: cloud).count == 1)
        #expect(LibraryMerge.files(in: replaced).isEmpty)
    }

    // MARK: - Two versions

    @Test func theOtherVersionIsANoteOfItsOwn() throws {
        let id = UUID()
        let text = "---\nid: \(id.uuidString)\ntitle: \"Sync\"\ntranscript: \"a.transcript.md\"\n---\n\n# Sync\n\n## Summary\n\nOther words.\n"
        let url = URL(filePath: "/notes/a.md")
        let other = try #require(OtherVersion.note(from: text, of: url, date: .now))
        let note = MeetingNote.parse(other.text, fileURL: url, fallbackDate: .now)
        #expect(note.id != id)
        #expect(note.title == "Sync (Other Version)")
        #expect(note.transcriptFilename == "a.transcript.md")
        #expect(note.analysisMarkdown?.contains("Other words.") == true)
        #expect(other.name.hasPrefix("a-"))
        #expect(other.name.hasSuffix(".md"))
        // Both devices come to the same file.
        #expect(try #require(OtherVersion.note(from: text, of: url, date: .now)).name == other.name)
    }

    @Test func theOtherVersionOfATranscriptIsKeptToo() throws {
        let other = try #require(OtherVersion.note(from: "Hello", of: URL(filePath: "/notes/a.transcript.md"), date: .now))
        #expect(other.text == "Hello")
        #expect(!other.name.hasSuffix(".transcript.md"))
    }
}
