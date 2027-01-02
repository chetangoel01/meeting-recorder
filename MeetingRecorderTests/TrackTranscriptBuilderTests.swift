import XCTest
@testable import MeetingRecorder

final class TrackTranscriptBuilderTests: XCTestCase {
    func testInterleavesSpeakersByChunkStartTime() {
        let markdown = TrackTranscriptBuilder.markdown(
            me: [
                TimedTranscriptChunk(offset: 120, text: "Sounds good, I will take that."),
            ],
            them: [
                TimedTranscriptChunk(offset: 0, text: "Welcome everyone."),
                TimedTranscriptChunk(offset: 240, text: "Next topic."),
            ]
        )

        XCTAssertEqual(
            markdown,
            """
            **Them** [0:00]
            Welcome everyone.

            **Me** [2:00]
            Sounds good, I will take that.

            **Them** [4:00]
            Next topic.
            """
        )
    }

    func testMergesConsecutiveSameSpeakerChunks() {
        let markdown = TrackTranscriptBuilder.markdown(
            me: [],
            them: [
                TimedTranscriptChunk(offset: 0, text: "Part one."),
                TimedTranscriptChunk(offset: 120, text: "Part two."),
            ]
        )

        XCTAssertEqual(
            markdown,
            """
            **Them** [0:00]
            Part one.

            Part two.
            """
        )
    }

    func testEqualOffsetsPutThemBeforeMe() {
        let markdown = TrackTranscriptBuilder.markdown(
            me: [TimedTranscriptChunk(offset: 0, text: "Reply.")],
            them: [TimedTranscriptChunk(offset: 0, text: "Question?")]
        )

        XCTAssertTrue(markdown.hasPrefix("**Them** [0:00]"))
        XCTAssertTrue(markdown.contains("**Me** [0:00]"))
    }

    func testSegmentLevelEntriesInterleaveTurnByTurn() {
        let markdown = TrackTranscriptBuilder.markdown(
            me: [TimedTranscriptChunk(offset: 4, text: "Sounds good.", joinsInline: true)],
            them: [
                TimedTranscriptChunk(offset: 0, text: "Shall we start?", joinsInline: true),
                TimedTranscriptChunk(offset: 2, text: "First item is pricing.", joinsInline: true),
                TimedTranscriptChunk(offset: 6, text: "Great.", joinsInline: true),
            ]
        )

        XCTAssertEqual(
            markdown,
            """
            **Them** [0:00]
            Shall we start? First item is pricing.

            **Me** [0:04]
            Sounds good.

            **Them** [0:06]
            Great.
            """
        )
    }

    func testLongMonologuesBreakIntoTimestampedParagraphs() {
        let markdown = TrackTranscriptBuilder.markdown(
            me: [],
            them: [
                TimedTranscriptChunk(offset: 0, text: "Part one.", joinsInline: true),
                TimedTranscriptChunk(offset: 30, text: "Still part one.", joinsInline: true),
                TimedTranscriptChunk(offset: 75, text: "Part two.", joinsInline: true),
            ]
        )

        XCTAssertEqual(
            markdown,
            """
            **Them** [0:00]
            Part one. Still part one.

            **Them** [1:15]
            Part two.
            """
        )
    }

    func testARoomHasTimesAndNoNames() {
        let markdown = TrackTranscriptBuilder.markdown(room: [
            TimedTranscriptChunk(offset: 0, text: "Okay.", joinsInline: true),
            TimedTranscriptChunk(offset: 12, text: "Let's start.", joinsInline: true),
            TimedTranscriptChunk(offset: 31, text: "The import step.", joinsInline: true),
            TimedTranscriptChunk(offset: 40, text: "_[Transcription failed]_"),
            TimedTranscriptChunk(offset: 42, text: "Anyway.", joinsInline: true),
        ])

        XCTAssertEqual(
            markdown,
            """
            **[0:00]**
            Okay. Let's start.

            **[0:31]**
            The import step.

            **[0:40]**
            _[Transcription failed]_

            **[0:42]**
            Anyway.
            """
        )
        XCTAssertEqual(TranscriptDocument(markdown: markdown).blocks.map(\.timestamp), ["0:00", "0:31", "0:40", "0:42"])
    }

    func testTimestampFormatting() {
        XCTAssertEqual(TrackTranscriptBuilder.timestamp(0), "0:00")
        XCTAssertEqual(TrackTranscriptBuilder.timestamp(65), "1:05")
        XCTAssertEqual(TrackTranscriptBuilder.timestamp(3_725), "1:02:05")
    }
}
