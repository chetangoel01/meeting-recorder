import Foundation

// A transcript as the library shows, copies and shares it: who spoke, when,
// and what they said.
struct TranscriptDocument: Equatable, Sendable {
    struct Block: Equatable, Sendable {
        let speaker: String?
        let timestamp: String?
        let text: String
    }

    let blocks: [Block]

    // "**Speaker** [0:00]" on its own line, or "**Speaker:** text" with the
    // utterance on the same line: anything after the name and an optional
    // [m:ss] is the start of the text. "**[0:00]**" has a time and nobody's
    // name, because one microphone heard everyone.
    init(markdown: String) {
        blocks = markdown.components(separatedBy: "\n\n").map { paragraph in
            let lines = paragraph.components(separatedBy: "\n")
            guard let header = lines.first,
                  header.hasPrefix("**"),
                  let nameEnd = header.range(of: "**", range: header.index(header.startIndex, offsetBy: 2)..<header.endIndex)
            else {
                return Block(speaker: nil, timestamp: nil, text: paragraph)
            }
            let name = String(header[header.index(header.startIndex, offsetBy: 2)..<nameEnd.lowerBound])
                .trimmingCharacters(in: .whitespaces)
            let isTime = name.hasPrefix("[") && Self.seconds(name.trimmingCharacters(in: ["[", "]"])) != nil
            let speaker: String? = isTime ? nil : name.hasSuffix(":") ? String(name.dropLast()) : name
            var remainder = header[nameEnd.upperBound...].trimmingCharacters(in: .whitespaces)
            if remainder.hasPrefix(":") { remainder = String(remainder.dropFirst()).trimmingCharacters(in: .whitespaces) }
            var timestamp = isTime ? name.trimmingCharacters(in: ["[", "]"]) : nil
            if !isTime, remainder.hasPrefix("["), let close = remainder.firstIndex(of: "]") {
                timestamp = String(remainder[remainder.index(after: remainder.startIndex)..<close])
                remainder = String(remainder[remainder.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            }
            let text = ([remainder].filter { !$0.isEmpty } + lines.dropFirst()).joined(separator: "\n")
            return Block(speaker: speaker, timestamp: timestamp, text: text)
        }
    }

    // "1:02:03" is 3723.
    static func seconds(_ timestamp: String) -> TimeInterval? {
        let parts = timestamp.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
        guard (2...3).contains(parts.count), parts.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
        return TimeInterval(parts.reduce(0) { $0 * 60 + ($1 ?? 0) })
    }

    var plainText: String {
        blocks.map { block in
            let header = [block.speaker, block.timestamp.map { "[\($0)]" }].compactMap { $0 }.joined(separator: " ")
            return header.isEmpty ? block.text : "\(header)\n\(block.text)"
        }
        .joined(separator: "\n\n")
    }

    var html: String {
        blocks.map { block in
            let text = InlineMarkdown.escaped(block.text).replacingOccurrences(of: "\n", with: "<br>")
            let header = [
                block.speaker.map { "<strong>\(InlineMarkdown.escaped($0))</strong>" },
                block.timestamp.map { "[\(InlineMarkdown.escaped($0))]" },
            ].compactMap { $0 }.joined(separator: " ")
            return header.isEmpty ? "<p>\(text)</p>" : "<p>\(header)<br>\(text)</p>"
        }
        .joined()
    }
}
