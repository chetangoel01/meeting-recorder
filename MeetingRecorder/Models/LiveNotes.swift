import Foundation

// What someone types while a meeting is recorded. Each line knows when it was
// begun, so it can be found again in the recording.
struct LiveNotes: Equatable, Sendable {
    struct Line: Identifiable, Equatable, Sendable {
        let id: UUID
        let time: TimeInterval
        var text: String
    }

    private(set) var lines: [Line] = []
    private(set) var draft = ""
    private var draftTime: TimeInterval = 0

    // The time is that of the first letter: by the last one the conversation
    // has gone on.
    mutating func type(_ text: String, at time: TimeInterval) {
        if Self.trimmed(draft).isEmpty { draftTime = max(0, time) }
        draft = text
    }

    mutating func finishLine() {
        let text = Self.trimmed(draft)
        if !text.isEmpty { lines.append(Line(id: UUID(), time: draftTime, text: text)) }
        draft = ""
    }

    mutating func change(_ id: UUID, to text: String) {
        guard let index = lines.firstIndex(where: { $0.id == id }) else { return }
        lines[index].text = text
    }

    // A line without words is a line that was taken away.
    mutating func removeEmptyLines() {
        lines.removeAll { Self.trimmed($0.text).isEmpty }
    }

    // As it is kept in the meeting's file, with a line that wasn't finished.
    var text: String? {
        var notes = self
        notes.finishLine()
        notes.removeEmptyLines()
        guard !notes.lines.isEmpty else { return nil }
        return notes.lines
            .map { "[\(TrackTranscriptBuilder.timestamp($0.time.rounded(.down)))] \(Self.trimmed($0.text))" }
            .joined(separator: "\n")
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// Notes of one's own, to read: those from the Mac have a time before each
// line, and those from the iPhone are plain text.
struct OwnNoteLine: Equatable, Sendable {
    let timestamp: String?
    let text: String

    var time: TimeInterval? { timestamp.flatMap(Timestamp.seconds) }

    static func lines(of notes: String) -> [OwnNoteLine] {
        notes.components(separatedBy: "\n").map { line in
            guard line.hasPrefix("["), let end = line.firstIndex(of: "]") else { return OwnNoteLine(timestamp: nil, text: line) }
            let timestamp = String(line[line.index(after: line.startIndex)..<end])
            guard Timestamp.seconds(timestamp) != nil else { return OwnNoteLine(timestamp: nil, text: line) }
            return OwnNoteLine(
                timestamp: timestamp,
                text: line[line.index(after: end)...].trimmingCharacters(in: .whitespaces)
            )
        }
    }
}

// "4:05" and "1:02:05", as transcripts and notes write them.
enum Timestamp {
    static func seconds(_ text: String) -> TimeInterval? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) else { return nil }
        var seconds = 0
        for (index, part) in parts.enumerated() {
            guard let number = Int(part), number >= 0, index == 0 || (part.count == 2 && number < 60) else { return nil }
            seconds = seconds * 60 + number
        }
        return TimeInterval(seconds)
    }
}
