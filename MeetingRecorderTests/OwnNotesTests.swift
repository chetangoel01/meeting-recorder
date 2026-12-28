import Foundation
import Testing
@testable import MeetingRecorder

struct OwnNotesTests {
    private func note(_ ownNotes: String?, analysis: String? = "## Summary\n\nIt went well.") -> MeetingNote {
        MeetingNote(
            id: UUID(),
            title: "Sync",
            sourceApplication: "iPhone",
            startedAt: Date(timeIntervalSince1970: 1_800_000_000),
            duration: 60,
            cost: nil,
            audioFilename: nil,
            analysisMarkdown: analysis,
            transcriptMarkdown: "",
            transcriptFilename: "sync.transcript.md",
            ownNotes: ownNotes
        )
    }

    private func roundTrip(_ note: MeetingNote) -> MeetingNote {
        MeetingNote.parse(note.renderedNote(), fileURL: URL(filePath: "/sync.md"), fallbackDate: .now)
    }

    @Test(arguments: [
        "Ask Tom",
        "Ask Tom\n\n# Big\n## Summary\n- one\n- [ ] two",
        "[Transcript](is not a link here)\nand more",
    ])
    func comeBackAsTheyWereTyped(_ text: String) {
        let read = roundTrip(note(text))
        #expect(read.ownNotes == text)
        #expect(read.analysisMarkdown == "## Summary\n\nIt went well.")
    }

    @Test func areKeptWithoutWrittenNotes() {
        let read = roundTrip(note("Ask Tom", analysis: nil))
        #expect(read.ownNotes == "Ask Tom")
        #expect(read.analysisMarkdown == nil)
    }

    @Test func aHeadingLikeOursStaysText() {
        let read = roundTrip(note("one\n## My notes\ntwo"))
        #expect(read.ownNotes == "one\nMy notes\ntwo")
    }

    @Test func aModelsOwnSectionStaysInTheAnalysis() {
        let analysis = "## Summary\n\nShort.\n\n## My notes\n\nWritten by a model."
        let read = roundTrip(note(nil, analysis: analysis))
        #expect(read.ownNotes == nil)
        #expect(read.analysisMarkdown == analysis)
    }

    @Test func reachTheModelBeforeTheTranscript() throws {
        var context = AnalysisContext(
            fallbackTitle: "Sync",
            sourceApplication: "iPhone",
            startedAt: .now,
            duration: 60,
            calendarEvent: nil,
            existingFolders: []
        )
        #expect(!AnalysisClient.userPrompt(transcript: "Hello.", context: context).contains("typed"))
        context.ownNotes = "Ask Tom"
        let prompt = AnalysisClient.userPrompt(transcript: "Hello.", context: context)
        let typed = try #require(prompt.range(of: "Ask Tom"))
        let transcript = try #require(prompt.range(of: "Transcript:\n"))
        #expect(typed.upperBound < transcript.lowerBound)
    }
}
