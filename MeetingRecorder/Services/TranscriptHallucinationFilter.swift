import Foundation

// Whisper emits stock filler on silence, music, and room noise: "Thank you.",
// "you", "Bye.", "Thanks for watching." and the like, sometimes dozens of
// times in a row. OpenRouter's providers report no_speech_prob as 0 for every
// segment, so the only reliable signal is the text itself.
//
// Two kinds of filler are handled differently. Stock video phrases ("thanks
// for watching", "[Music]") never come from a meeting and are always dropped.
// Conversational ones ("Okay.", "Thanks.", "Bye.") are real replies in the
// middle of a conversation — especially on the Me track, where a short
// acknowledgement is often all the user says — so they are dropped only at
// the edges of a chunk, where Whisper's hallucinations cluster, and when a
// chunk contains nothing else. Loops of identical segments are collapsed.
enum TranscriptHallucinationFilter {
    static let alwaysFillerPhrases: Set<String> = [
        "you", "the end", "oh", "um", "uh", "hmm",
        "thank you for watching", "thanks for watching", "thank you for listening",
        "thanks for listening", "thank you for your attention",
        "subscribe", "please subscribe", "like and subscribe", "please like and subscribe",
        "see you in the next video", "see you next time", "see you in the next one",
        "music", "applause", "laughter", "silence", "blank audio", "inaudible",
        "ご視聴ありがとうございました",
    ]

    static let conversationalFillerPhrases: Set<String> = [
        "thank you", "thank you very much", "thank you so much", "thanks", "thanks a lot",
        "bye", "bye bye", "goodbye", "okay", "ok",
        "شکریہ", "धन्यवाद", "शुक्रिया", "gracias", "merci", "danke", "obrigado", "grazie",
        "ありがとうございました", "谢谢", "謝謝", "감사합니다",
    ]

    static var fillerPhrases: Set<String> { alwaysFillerPhrases.union(conversationalFillerPhrases) }

    static func clean(segments: [String]) -> [String] {
        clean(segments, text: { $0 }).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    // Generic form so timed segments keep their timestamps through cleaning.
    static func clean<Item>(_ items: [Item], text: (Item) -> String) -> [Item] {
        var kept: [Item] = []
        var previous: String?
        for item in items {
            let raw = text(item).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty, !isFiller(raw, in: alwaysFillerPhrases) else { continue }
            let key = normalize(raw)
            if key == previous { continue }
            previous = key
            kept.append(item)
        }

        func isEdgeFiller(_ item: Item) -> Bool {
            isFiller(text(item), in: conversationalFillerPhrases)
        }
        while let first = kept.first, isEdgeFiller(first) { kept.removeFirst() }
        while let last = kept.last, isEdgeFiller(last) { kept.removeLast() }
        return kept
    }

    // Plain-text fallback for providers that cannot return segments. Whisper
    // joins segments with two spaces, so that is the split point.
    static func clean(text: String) -> String {
        clean(segments: text.components(separatedBy: "  ")).joined(separator: " ")
    }

    static func isFiller(_ text: String) -> Bool {
        isFiller(text, in: fillerPhrases)
    }

    static func isFiller(_ text: String, in phrases: Set<String>) -> Bool {
        let key = normalize(text)
        guard !key.isEmpty else { return true }
        if phrases.contains(key) { return true }
        // "Thank you. Thank you. Thank you." inside a single segment.
        return phrases.contains { phrase in
            key.hasPrefix(phrase)
                && key.replacingOccurrences(of: phrase, with: "")
                    .trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    private static func normalize(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.lowercased().unicodeScalars {
            if CharacterSet.punctuationCharacters.contains(scalar)
                || CharacterSet.symbols.contains(scalar) {
                continue
            }
            scalars.append(scalar)
        }
        return String(scalars)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
