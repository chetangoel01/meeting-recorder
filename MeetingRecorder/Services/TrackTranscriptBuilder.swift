import Foundation

// Builds the transcript body from per-source timed entries. Entries are
// either whole chunks (when the provider returned no segment timestamps) or
// individual Whisper segments; either way each block is everything one side
// said until the other side spoke, ordered on the shared recording timeline.
struct TrackTranscriptBuilder {
    // A long monologue made of timed segments is broken into paragraphs, each
    // with its own timestamp, so the transcript stays navigable.
    static let paragraphLength: TimeInterval = 60

    static func markdown(
        me: [TimedTranscriptChunk],
        them: [TimedTranscriptChunk]
    ) -> String {
        struct Block {
            let speaker: String
            let offset: TimeInterval
            var body: String
            var lastJoinsInline: Bool
        }

        let labeled = me.map { (speaker: "Me", chunk: $0) } + them.map { (speaker: "Them", chunk: $0) }
        let ordered = labeled.sorted {
            if $0.chunk.offset != $1.chunk.offset { return $0.chunk.offset < $1.chunk.offset }
            // Equal offsets mean both sides spoke in the same chunk window;
            // keep Them first so replies from "Me" read as responses.
            return $0.speaker > $1.speaker
        }

        var blocks: [Block] = []
        for entry in ordered {
            let chunk = entry.chunk
            if var last = blocks.last,
               last.speaker == entry.speaker,
               !(chunk.joinsInline && last.lastJoinsInline && chunk.offset - last.offset >= paragraphLength) {
                let separator = last.lastJoinsInline && chunk.joinsInline ? " " : "\n\n"
                last.body += separator + chunk.text
                last.lastJoinsInline = chunk.joinsInline
                blocks[blocks.count - 1] = last
            } else {
                blocks.append(
                    Block(speaker: entry.speaker, offset: chunk.offset, body: chunk.text, lastJoinsInline: chunk.joinsInline)
                )
            }
        }

        return blocks
            .map { "**\($0.speaker)** [\(timestamp($0.offset))]\n\($0.body)" }
            .joined(separator: "\n\n")
    }

    // One microphone heard everyone, so nobody has a name. Each paragraph says
    // when it was, and is short enough to be found by listening to it.
    static func markdown(room: [TimedTranscriptChunk], paragraphLength: TimeInterval = 30) -> String {
        var paragraphs: [(offset: TimeInterval, text: String, isOpen: Bool)] = []
        for chunk in room where !chunk.text.isEmpty {
            if let last = paragraphs.last, last.isOpen, chunk.joinsInline, chunk.offset - last.offset < paragraphLength {
                paragraphs[paragraphs.count - 1].text += " " + chunk.text
            } else {
                paragraphs.append((chunk.offset, chunk.text, chunk.joinsInline))
            }
        }
        return paragraphs
            .map { "**[\(timestamp($0.offset))]**\n\($0.text)" }
            .joined(separator: "\n\n")
    }

    static func timestamp(_ offset: TimeInterval) -> String {
        let total = max(0, Int(offset.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}
