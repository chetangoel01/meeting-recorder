import Foundation
import XCTest
@testable import MeetingRecorder

final class TranscriptStoreTests: XCTestCase {
    private var root: URL!
    private var store: TranscriptStore!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory
            .appending(path: "MeetingRecorderTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        store = TranscriptStore(rootURL: root)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func makeNote(analysis: String? = nil) -> MeetingNote {
        MeetingNote(
            id: UUID(),
            title: "Design review",
            sourceApplication: "Google Meet",
            startedAt: Date(timeIntervalSince1970: 1_800_000_000),
            duration: 95,
            cost: 0.01,
            audioFilename: nil,
            analysisMarkdown: analysis,
            transcriptMarkdown: "**Me** [0:00]\nWe agreed to ship the smaller version.",
            transcriptFilename: nil
        )
    }

    func testSavingACollidingNoteNeverOverwritesTheExistingOne() throws {
        let first = try store.save(makeNote(), folder: nil)
        _ = try store.move(first, toFolder: "Design")
        let second = try store.save(makeNote(), folder: nil)
        let third = try store.save(makeNote(), folder: nil)

        XCTAssertTrue(second.markdownURL.lastPathComponent.hasSuffix("-design-review-2.md"))
        XCTAssertTrue(third.markdownURL.lastPathComponent.hasSuffix("-design-review-3.md"))
        let secondText = try String(contentsOf: second.markdownURL, encoding: .utf8)
        XCTAssertTrue(secondText.contains("-design-review-2.transcript.md\""))
        XCTAssertEqual(store.loadTranscripts().count, 3)
    }

    func testSavesNoteAndTranscriptAsSiblingFiles() throws {
        let note = makeNote(analysis: "## Summary\n\nShipped the smaller version.")
        let saved = try store.save(note, folder: nil)

        let noteText = try String(contentsOf: saved.markdownURL, encoding: .utf8)
        XCTAssertFalse(
            noteText.contains("We agreed to ship"),
            "The transcript body must not live in the note file"
        )
        XCTAssertTrue(noteText.contains("transcript: \""))

        let siblingURL = saved.markdownURL.deletingPathExtension()
            .appendingPathExtension("transcript.md")
        XCTAssertEqual(
            try String(contentsOf: siblingURL, encoding: .utf8),
            "**Me** [0:00]\nWe agreed to ship the smaller version.\n"
        )
    }

    func testTranscriptSiblingsAreNotDoubleCountedAsNotes() throws {
        _ = try store.save(makeNote(analysis: "## Summary\n\nOne meeting."), folder: nil)

        let loaded = store.loadTranscripts()
        XCTAssertEqual(loaded.count, 1, "The .transcript.md sibling must not appear as its own note")
        XCTAssertEqual(loaded.first?.text, "**Me** [0:00]\nWe agreed to ship the smaller version.")
        XCTAssertEqual(loaded.first?.analysis, "## Summary\n\nOne meeting.")
    }

    func testNoteRoundTripsThroughFrontmatter() throws {
        let note = makeNote(analysis: "## Summary\n\nShipped it.\n\n## Action items\n- [ ] Update the spec — Me")
        _ = try store.save(note, folder: nil)

        let loaded = store.loadTranscripts()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.id, note.id)
        XCTAssertEqual(loaded.first?.title, "Design review")
        XCTAssertEqual(loaded.first?.sourceApplication, "Google Meet")
        XCTAssertEqual(loaded.first?.startedAt, note.startedAt)
        XCTAssertEqual(loaded.first?.duration, 95)
        XCTAssertEqual(loaded.first?.text, note.transcriptMarkdown)
        XCTAssertEqual(
            loaded.first?.analysis,
            "## Summary\n\nShipped it.\n\n## Action items\n- [ ] Update the spec — Me"
        )
        XCTAssertNil(loaded.first?.folder)
    }

    func testTickingATaskKeepsTheRestOfTheFile() throws {
        let saved = try store.save(
            makeNote(analysis: "## Action items\n- [ ] Update the spec\n- [ ] Call Ana"),
            folder: nil
        )
        // Written into the file in Obsidian, where the app doesn't look.
        let file = try String(contentsOf: saved.markdownURL, encoding: .utf8)
            .replacingOccurrences(of: "source:", with: "tags: [work]\nsource:")
        try file.write(to: saved.markdownURL, atomically: true, encoding: .utf8)
        let task = NotesDocument.Task(text: "Call Ana", isDone: false, occurrence: 0)

        let ticked = try store.setTask(task, done: true, in: saved)

        XCTAssertEqual(ticked.analysis, "## Action items\n- [ ] Update the spec\n- [x] Call Ana")
        XCTAssertEqual(ticked.id, saved.id)
        XCTAssertEqual(ticked.text, saved.text)
        XCTAssertEqual(
            try String(contentsOf: saved.markdownURL, encoding: .utf8),
            file.replacingOccurrences(of: "[ ] Call Ana", with: "[x] Call Ana")
        )
        XCTAssertThrowsError(try store.setTask(.init(text: "Gone", isDone: false, occurrence: 0), done: true, in: saved))
    }

    func testParsesLegacyNoteWithInlineTranscript() throws {
        try store.prepareDirectories()
        let legacy = """
        # Standup

        - Recorded: August 9, 2026 at 1:00 PM
        - Source: Zoom

        ## Transcript

        Old style transcript body.
        """
        let url = store.transcriptsURL.appending(path: "2026-08-09-130000-standup.md")
        try legacy.write(to: url, atomically: true, encoding: .utf8)

        let loaded = store.loadTranscripts()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.title, "Standup")
        XCTAssertEqual(loaded.first?.text, "Old style transcript body.")
        XCTAssertNil(loaded.first?.analysis, "Metadata bullets must not be mistaken for analysis")
        XCTAssertEqual(loaded.first?.id, MeetingNote.stableID(for: url), "IDs must be stable across loads")
    }

    func testUpdatingLegacyNoteCreatesTranscriptSibling() throws {
        try store.prepareDirectories()
        let legacy = "# Standup\n\n## Transcript\n\nOld style transcript body."
        let url = store.transcriptsURL.appending(path: "2026-08-09-130000-standup.md")
        try legacy.write(to: url, atomically: true, encoding: .utf8)

        guard let record = store.loadTranscripts().first else {
            return XCTFail("Legacy note did not load")
        }
        var note = MeetingNote.parse(legacy, fileURL: url, fallbackDate: .now)
        note.analysisMarkdown = "## Summary\n\nAdded later."
        _ = try store.update(record, with: note)

        let reloaded = store.loadTranscripts()
        XCTAssertEqual(reloaded.count, 1)
        XCTAssertEqual(reloaded.first?.analysis, "## Summary\n\nAdded later.")
        XCTAssertEqual(
            reloaded.first?.text,
            "Old style transcript body.",
            "Upgrading a legacy note must not drop its transcript"
        )
        let sibling = url.deletingPathExtension().appendingPathExtension("transcript.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sibling.path))
    }

    func testMovingANoteCarriesItsTranscript() throws {
        let saved = try store.save(makeNote(), folder: nil)
        _ = try store.createFolder("Interviews")

        _ = try store.move(saved, toFolder: "Interviews")
        let loaded = store.loadTranscripts()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.folder, "Interviews")
        XCTAssertEqual(loaded.first?.id, saved.id, "Frontmatter id survives a move")
        XCTAssertEqual(
            loaded.first?.text,
            "**Me** [0:00]\nWe agreed to ship the smaller version.",
            "The transcript sibling must move with its note"
        )
    }

    func testRenameChangesTitleButKeepsFilenameAndSibling() throws {
        let saved = try store.save(makeNote(analysis: "## Summary\n\nNotes."), folder: nil)
        let originalURL = saved.markdownURL

        let renamed = try store.rename(saved, to: "Q3 Planning")

        XCTAssertEqual(renamed.title, "Q3 Planning")
        XCTAssertEqual(renamed.markdownURL, originalURL, "Renaming must not move the file")
        let noteText = try String(contentsOf: originalURL, encoding: .utf8)
        XCTAssertTrue(noteText.contains("title: \"Q3 Planning\""))
        XCTAssertTrue(noteText.contains("# Q3 Planning"))
        XCTAssertEqual(store.loadTranscripts().first?.text, saved.text, "The transcript must survive a rename")
    }

    func testRenameFolderMovesNotesWithIt() throws {
        _ = try store.createFolder("Work")
        _ = try store.save(makeNote(analysis: "## Summary\n\nNotes."), folder: "Work")

        let renamed = try store.renameFolder("Work", to: "Clients")

        XCTAssertEqual(renamed, "Clients")
        XCTAssertEqual(store.folders(), ["Clients"])
        let loaded = store.loadTranscripts()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.folder, "Clients")
    }

    func testRenameFolderRefusesExistingName() throws {
        _ = try store.createFolder("Work")
        _ = try store.createFolder("Clients")
        XCTAssertThrowsError(try store.renameFolder("Work", to: "Clients"))
    }

    func testRenameFolderAllowsCaseOnlyRename() throws {
        _ = try store.createFolder("work")
        XCTAssertEqual(try store.renameFolder("work", to: "Work"), "Work")
        XCTAssertEqual(store.folders(), ["Work"])
    }

    func testDeleteFolderMovesContentsToUnfiled() throws {
        _ = try store.createFolder("Work")
        _ = try store.save(makeNote(analysis: "## Summary\n\nNotes."), folder: "Work")

        try store.deleteFolder("Work")

        XCTAssertTrue(store.folders().isEmpty)
        let loaded = store.loadTranscripts()
        XCTAssertEqual(loaded.count, 1, "Deleting a folder must never delete meetings")
        XCTAssertNil(loaded.first?.folder)
        XCTAssertEqual(loaded.first?.text, "**Me** [0:00]\nWe agreed to ship the smaller version.")
    }

    func testAttendeesRoundTripThroughFrontmatter() throws {
        var note = makeNote(analysis: "## Summary\n\nNotes.")
        note.attendees = ["Sam Doe", "riya@example.com"]

        let saved = try store.save(note, folder: nil)
        XCTAssertEqual(saved.attendees, ["Sam Doe", "riya@example.com"])
        XCTAssertEqual(store.loadTranscripts().first?.attendees, ["Sam Doe", "riya@example.com"])
    }

    func testAttendeeNamesWithCommasSurvive() throws {
        var note = makeNote(analysis: "## Summary\n\nNotes.")
        note.attendees = ["Doe, Jane", "Sam \"Sammy\" Lee"]

        _ = try store.save(note, folder: nil)
        XCTAssertEqual(store.loadTranscripts().first?.attendees, ["Doe, Jane", "Sam \"Sammy\" Lee"])
    }

    func testReadsCommaJoinedAttendeesFromOlderNotes() {
        let text = """
        ---
        id: \(UUID().uuidString)
        title: "Sync"
        attendees: "Sam Doe, riya@example.com"
        ---

        # Sync
        """
        let note = MeetingNote.parse(text, fileURL: URL(filePath: "/tmp/sync.md"), fallbackDate: .now)
        XCTAssertEqual(note.attendees, ["Sam Doe", "riya@example.com"])
    }

    func testTitlesWithQuotesAndNewlinesRoundTrip() throws {
        var note = makeNote(analysis: "## Summary\n\nNotes.")
        note.title = "The \"big\" launch\nplan"

        _ = try store.save(note, folder: nil)
        XCTAssertEqual(store.loadTranscripts().first?.title, "The \"big\" launch plan")
    }

    func testAnalysisInAnyShapeLoadsFromTwoFileNotes() throws {
        let bullets = "- Shipped the smaller version\n- Spec update owed by Me"
        _ = try store.save(makeNote(analysis: bullets), folder: nil)
        XCTAssertEqual(store.loadTranscripts().first?.analysis, bullets)
    }

    func testTranscriptNamedHeadingIsNotATranscriptBoundary() throws {
        let analysis = "## Summary\n\nShipped.\n\n## Transcript highlights\n\n- \"Ship it\""
        _ = try store.save(makeNote(analysis: analysis), folder: nil)
        XCTAssertEqual(store.loadTranscripts().first?.analysis, analysis)
    }

    func testLongTitlesStillProduceValidFilenames() throws {
        var note = makeNote()
        note.title = String(repeating: "会議の議事録とアクションアイテム", count: 12)

        let record = try store.save(note, folder: nil)
        let name = record.markdownURL.deletingPathExtension().lastPathComponent + TranscriptStore.transcriptSuffix
        XCTAssertLessThanOrEqual(name.utf8.count, 255)
        XCTAssertEqual(store.loadTranscripts().count, 1)
    }

    func testFilenameSlugCollapsesSeparators() {
        XCTAssertEqual(TranscriptStore.safeFilename("Q3 --- Planning: (draft)!"), "q3-planning-draft")
        XCTAssertEqual(TranscriptStore.safeFilename("!!!"), "meeting")
    }

    func testAnalysisPlaceholderDetection() {
        XCTAssertEqual(
            AnalysisPlaceholder.message(in: AnalysisPlaceholder.unavailable("The server said no.")),
            "Analysis unavailable: The server said no."
        )
        XCTAssertNotNil(AnalysisPlaceholder.message(in: AnalysisPlaceholder.skipped))
        XCTAssertNil(AnalysisPlaceholder.message(in: "## Summary\n\nA real analysis paragraph."))
        XCTAssertNil(AnalysisPlaceholder.message(in: nil))
        XCTAssertNil(
            AnalysisPlaceholder.message(in: "## Summary\n\n_Analysis unavailable: x_\n\n## Decisions\n\n- Kept going"),
            "Placeholders followed by real content are not placeholders"
        )
    }
}
