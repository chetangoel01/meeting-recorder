import Foundation
import Testing
@testable import MeetingRecorder

struct LiveNotesTests {
    @Test func aLineHasTheTimeOfItsFirstLetter() {
        var notes = LiveNotes()
        #expect(notes.text == nil)
        notes.type(" ", at: 1)
        notes.type(" A", at: 65.9)
        notes.type(" Ask Priya ", at: 70)
        notes.finishLine()
        #expect(notes.draft.isEmpty)
        #expect(notes.text == "[1:05] Ask Priya")

        // Enter on an empty line adds nothing.
        notes.finishLine()
        #expect(notes.lines.count == 1)

        // Stop comes in the middle of a line.
        notes.type("Monday is fix", at: 3_725)
        #expect(notes.text == "[1:05] Ask Priya\n[1:02:05] Monday is fix")
    }

    @Test func linesCanBeChangedAndTakenAway() {
        var notes = LiveNotes()
        for (time, text) in [(1.0, "one"), (2.0, "two")] {
            notes.type(text, at: time)
            notes.finishLine()
        }
        notes.change(notes.lines[1].id, to: "three")
        notes.change(notes.lines[0].id, to: " ")
        #expect(notes.lines.count == 2)
        #expect(notes.text == "[0:02] three")
        notes.removeEmptyLines()
        #expect(notes.lines.map(\.text) == ["three"])
    }

    @Test func notesFromBothAppsCanBeRead() {
        let lines = OwnNoteLine.lines(of: "[1:05] Ask Priya\nplain\n[1:02:05] late\n[see] this\n[1:75] odd")
        #expect(lines.map(\.time) == [65, nil, 3_725, nil, nil])
        #expect(lines.map(\.text) == ["Ask Priya", "plain", "late", "[see] this", "[1:75] odd"])
    }

    @Test func theTranscriptKnowsWhatIsBeingSaid() {
        let blocks = TranscriptDocument(markdown: "**Me** [0:00]\nHi\n\n**Them** [0:07]\nHello\n\nAside\n\n**Me** [1:00:00]\nBye").blocks
        let times = blocks.map(\.time)
        #expect(times == [0, 7, nil, 3_600])
        #expect(TranscriptDocument.index(at: 6.9, in: times) == 0)
        #expect(TranscriptDocument.index(at: 7, in: times) == 1)
        #expect(TranscriptDocument.index(at: 4_000, in: times) == 3)
        #expect(TranscriptDocument.index(at: 4, in: [nil, 5]) == nil)
    }
}
