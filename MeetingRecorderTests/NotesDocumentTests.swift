import Foundation
import XCTest
@testable import MeetingRecorder

final class NotesDocumentTests: XCTestCase {
    private let notes = """
    ## Summary
    The team agreed to ship the **new** pricing page.

    ## Decisions
    - Ship on Thursday.
      - Tell support first.
    - Keep the beta to 50 people.

    ## Action items
    - [ ] Update the yearly price
    - [x] Share the beta list
    """

    func testReadsTheShapesNotesHave() {
        XCTAssertEqual(NotesDocument(markdown: notes).blocks, [
            .heading("Summary"),
            .paragraph("The team agreed to ship the **new** pricing page."),
            .heading("Decisions"),
            .bullet("Ship on Thursday.", level: 0),
            .bullet("Tell support first.", level: 1),
            .bullet("Keep the beta to 50 people.", level: 0),
            .heading("Action items"),
            .task(.init(text: "Update the yearly price", isDone: false, occurrence: 0), level: 0),
            .task(.init(text: "Share the beta list", isDone: true, occurrence: 0), level: 0),
        ])
    }

    // Prompts can be changed, and notes can be edited in Obsidian.
    func testReadsWhatOtherPromptsAndEditorsWrite() {
        XCTAssertEqual(NotesDocument(markdown: """
        ### Agenda ###
        1. First
           * Detail
        2) Second
        \t+ [X] Done

        ---
        A line
        and the next.

        #hashtag -not a list
        """).blocks, [
            .heading("Agenda"),
            .numbered("First", number: 1, level: 0),
            .bullet("Detail", level: 1),
            .numbered("Second", number: 2, level: 0),
            .task(.init(text: "Done", isDone: true, occurrence: 0), level: 1),
            .paragraph("A line\nand the next."),
            .paragraph("#hashtag -not a list"),
        ])
    }

    func testTickingATaskChangesNothingElse() throws {
        let file = "---\ntitle: \"Sync\"\nattendees:\n  - \"Ana\"\n---\n\n# Sync\n\n" + notes + "\n\n[Transcript](sync.transcript.md)\n"
        let open = NotesDocument.Task(text: "Update the yearly price", isDone: false, occurrence: 0)

        let ticked = try XCTUnwrap(NotesDocument.setting(open, done: true, in: file))
        XCTAssertEqual(ticked, file.replacingOccurrences(of: "- [ ] Update", with: "- [x] Update"))
        XCTAssertEqual(NotesDocument.setting(open, done: false, in: ticked), file)
        XCTAssertEqual(NotesDocument.setting(open, done: false, in: file), file)
    }

    func testTasksWithTheSameWordsStayApart() throws {
        let text = "- [ ] Send the copy\n- [ ] Call Ana\n- [ ] Send the copy"
        let tasks: [NotesDocument.Task] = NotesDocument(markdown: text).blocks.compactMap {
            if case let .task(task, _) = $0 { task } else { nil }
        }

        XCTAssertEqual(
            NotesDocument.setting(try XCTUnwrap(tasks.last), done: true, in: text),
            "- [ ] Send the copy\n- [ ] Call Ana\n- [x] Send the copy"
        )
    }

    func testATaskThatWasRewrittenElsewhereIsLeftAlone() {
        let task = NotesDocument.Task(text: "Call Ana", isDone: false, occurrence: 0)
        XCTAssertNil(NotesDocument.setting(task, done: true, in: "- [ ] Call Ana on Friday"))
    }

    func testPlainTextHasNoMarkdown() {
        XCTAssertEqual(NotesDocument(markdown: notes).plainText, """
        Summary
        The team agreed to ship the new pricing page.

        Decisions
        • Ship on Thursday.
            • Tell support first.
        • Keep the beta to 50 people.

        Action items
        ☐ Update the yearly price
        ☑ Share the beta list
        """)
    }

    func testHTMLKeepsHeadingsAndLists() {
        XCTAssertEqual(
            NotesDocument(markdown: notes).html,
            "<h2>Summary</h2><p>The team agreed to ship the <strong>new</strong> pricing page.</p>"
                + "<h2>Decisions</h2><ul><li>Ship on Thursday.<ul><li>Tell support first.</li></ul></li>"
                + "<li>Keep the beta to 50 people.</li></ul>"
                + "<h2>Action items</h2><div>☐ Update the yearly price</div><div>☑ Share the beta list</div>"
        )
        XCTAssertEqual(
            NotesDocument(markdown: "1. One\n2. Two\n- Three").html,
            "<ol><li>One</li><li>Two</li></ol><ul><li>Three</li></ul>"
        )
    }

    func testReadsTablesAndQuotes() {
        let document = NotesDocument(markdown: """
        Who does what:
        | Task | Owner | Due |
        |:-----|-------|----:|
        | Write the **copy** | Priya | Monday |
        | Pick a \\| or a / | Tom |

        > We ship when it works,
        > not before.
        After the quote

        Either | or, without a table
        """)
        let table = NotesDocument.Table(header: ["Task", "Owner", "Due"], rows: [
            ["Write the **copy**", "Priya", "Monday"],
            ["Pick a | or a /", "Tom", ""],
        ])
        XCTAssertEqual(document.blocks, [
            .paragraph("Who does what:"),
            .table(table),
            .quote("We ship when it works,\nnot before."),
            .paragraph("After the quote"),
            .paragraph("Either | or, without a table"),
        ])
        XCTAssertEqual(document.plainText, """
        Who does what:

        Task: Write the copy · Owner: Priya · Due: Monday
        Task: Pick a | or a / · Owner: Tom

        “We ship when it works,
        not before.”

        After the quote

        Either | or, without a table
        """)
        XCTAssertEqual(
            NotesDocument(markdown: "A | B\n--|--\n1 | <2>\n> Yes").html,
            "<table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>&lt;2&gt;</td></tr></table><blockquote>Yes</blockquote>"
        )
    }

    // A list that mentions a bar stays a list, and dashes stay a rule.
    func testNotEverythingWithABarIsATable() {
        XCTAssertEqual(NotesDocument(markdown: "- Yes | No\n--|--\nText\n---\nMore").blocks, [
            .bullet("Yes | No", level: 0),
            .paragraph("--|--\nText\nMore"),
        ])
    }

    func testInlineMarkdown() {
        XCTAssertEqual(InlineMarkdown.plain("Use `swift test`, *then* __ship__ it"), "Use swift test, then ship it")
        XCTAssertEqual(InlineMarkdown.plain("See [the plan](https://example.com/plan)"), "See the plan (https://example.com/plan)")
        XCTAssertEqual(
            InlineMarkdown.html("[Plan](https://example.com/?a=1&b=2) <b>"),
            "<a href=\"https://example.com/?a=1&amp;b=2\">Plan</a> &lt;b&gt;"
        )
        // Only the marks of emphasis go. Names and sums keep theirs.
        XCTAssertEqual(InlineMarkdown.plain("snake_case_name and 3 * 4 * 5"), "snake_case_name and 3 * 4 * 5")
        XCTAssertEqual(InlineMarkdown.html("[x](javascript:alert)"), "[x](javascript:alert)")
    }
}

final class TranscriptDocumentTests: XCTestCase {
    private func blocks(_ markdown: String) -> [TranscriptDocument.Block] {
        TranscriptDocument(markdown: markdown).blocks
    }

    func testHeaderOnItsOwnLine() {
        XCTAssertEqual(blocks("**Me** [0:05]\nHello there"), [.init(speaker: "Me", timestamp: "0:05", text: "Hello there")])
    }

    // "**Name:** text" used to render only the name.
    func testUtteranceOnTheHeaderLineIsKept() {
        XCTAssertEqual(
            blocks("**Alex:** Let's start.\nAgenda first."),
            [.init(speaker: "Alex", timestamp: nil, text: "Let's start.\nAgenda first.")]
        )
        XCTAssertEqual(
            blocks("**Sam** [1:10] Sounds good"),
            [.init(speaker: "Sam", timestamp: "1:10", text: "Sounds good")]
        )
    }

    func testATimeWithoutANameIsATime() {
        XCTAssertEqual(blocks("**[1:02:03]**\nHello"), [.init(speaker: nil, timestamp: "1:02:03", text: "Hello")])
        XCTAssertEqual(TranscriptDocument(markdown: "**[0:05]**\nHello").plainText, "[0:05]\nHello")
        XCTAssertEqual(TranscriptDocument(markdown: "**[0:05]**\nHello").html, "<p>[0:05]<br>Hello</p>")
        XCTAssertEqual(blocks("**[draft]** Hello"), [.init(speaker: "[draft]", timestamp: nil, text: "Hello")])
        XCTAssertEqual(TranscriptDocument.seconds("1:02:03"), 3723)
        XCTAssertEqual(TranscriptDocument.seconds("0:05"), 5)
        XCTAssertNil(TranscriptDocument.seconds("5"))
        XCTAssertNil(TranscriptDocument.seconds("a:05"))
    }

    func testPlainParagraphsStayPlain() {
        XCTAssertEqual(blocks("Just text"), [.init(speaker: nil, timestamp: nil, text: "Just text")])
    }

    func testCopiesWithoutMarkdown() {
        let transcript = TranscriptDocument(markdown: "**Me** [0:05]\nHello <there>\n\n**Them** [0:07]\nHi")
        XCTAssertEqual(transcript.plainText, "Me [0:05]\nHello <there>\n\nThem [0:07]\nHi")
        XCTAssertEqual(
            transcript.html,
            "<p><strong>Me</strong> [0:05]<br>Hello &lt;there&gt;</p><p><strong>Them</strong> [0:07]<br>Hi</p>"
        )
    }

    // MARK: - Without things to do

    func testActionItemsCanBeLeftOut() {
        let notes = NotesDocument(markdown: """
            ## Summary
            All fine.
            ## **Action Items:**
            - [ ] Write the copy
            - Ask Tom
            ## Open questions
            - [x] Done already
            - Who pays?
            """)
        XCTAssertEqual(notes.withoutActionItems.blocks, [
            .heading("Summary"), .paragraph("All fine."), .heading("Open questions"), .bullet("Who pays?", level: 0),
        ])
    }
}
