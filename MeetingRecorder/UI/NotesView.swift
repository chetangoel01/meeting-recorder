import SwiftUI

// A meeting's notes. Its action items are check boxes, and ticking one ticks
// it in the file.
struct NotesView: View {
    let model: AppModel
    let record: TranscriptRecord

    var body: some View {
        let sections = NotesDocument(markdown: record.analysis ?? "").sectionsToRead

        VStack(alignment: .leading, spacing: 24) {
            ForEach(Array(sections.enumerated()), id: \.offset) { index, blocks in
                // The first one is what the meeting was about. It is read first
                // and needs no name.
                if index == 0 { lead(blocks) } else { section(blocks) }
            }
        }
        .textSelection(.enabled)
    }

    private func lead(_ blocks: [NotesDocument.Block]) -> some View {
        var blocks = blocks
        if case let .heading(text) = blocks.first, blocks.count > 1, text.lowercased() == "summary" { blocks.removeFirst() }
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                if index == 0, case let .paragraph(text) = block {
                    Text(Self.inline(text))
                        .font(.system(size: 17))
                        .lineSpacing(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    row(block)
                }
            }
        }
    }

    private func section(_ blocks: [NotesDocument.Block]) -> some View {
        let areQuestions = NotesDocument.isAboutQuestions(blocks)
        return VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                if areQuestions, case let .bullet(text, 0) = block {
                    QuestionLine(text: InlineMarkdown.plain(text))
                } else {
                    row(block)
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ block: NotesDocument.Block) -> some View {
        switch block {
        case let .heading(text):
            Text(Self.inline(text))
                .font(.system(size: 14, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
        case let .paragraph(text):
            line(text)
        case let .bullet(text, level):
            item(text, level: level) {
                Circle()
                    .fill(.tertiary)
                    .frame(width: 4, height: 4)
                    .offset(y: -3)
            }
        case let .numbered(text, number, level):
            item(text, level: level) {
                Text("\(number).")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        case let .task(task, level):
            TaskCheck(model: model, record: record, task: task)
                .padding(.leading, indent(level))
        case let .quote(text):
            line(text)
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(.quaternary)
                        .frame(width: 3)
                }
        case let .table(table):
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow {
                    ForEach(Array(table.header.enumerated()), id: \.offset) { _, name in
                        line(name).fontWeight(.semibold)
                    }
                }
                ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                    Divider()
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in line(cell) }
                    }
                }
            }
        }
    }

    private func item(_ text: String, level: Int, @ViewBuilder mark: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            mark()
                .accessibilityHidden(true)
            line(text)
        }
        .padding(.leading, 2 + indent(level))
    }

    private func line(_ text: String) -> some View {
        Text(Self.inline(text))
            .font(.system(size: 15))
            .lineSpacing(3)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func indent(_ level: Int) -> CGFloat {
        CGFloat(level) * 18
    }

    private static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

// As they were typed. A line with a time leads to that moment of the recording.
struct OwnNotesView: View {
    let model: AppModel
    let library: LibraryState
    let text: String
    let player: RecordingPlayer?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("My notes")
                .font(.system(size: 14, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(OwnNoteLine.lines(of: text).enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if let timestamp = line.timestamp, let time = line.time {
                        TimeButton(model: model, library: library, timestamp: timestamp, time: time, isPlayable: player?.isReady == true)
                            .frame(minWidth: 32, alignment: .leading)
                    }
                    Text(line.text)
                        .font(.system(size: 15))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.top, 6)
    }
}

// The time of something that was said. With the sound it can be heard.
private struct TimeButton: View {
    let model: AppModel
    let library: LibraryState
    let timestamp: String
    let time: TimeInterval
    let isPlayable: Bool

    var body: some View {
        let text = Text(timestamp)
            .font(.system(size: 12))
            .monospacedDigit()
            .foregroundStyle(.secondary)
        if isPlayable {
            Button { library.play(from: time, in: model) } label: { text.contentShape(.rect) }
                .buttonStyle(.plain)
                .help("Play from here")
                .accessibilityLabel("Play from \(timestamp)")
        } else {
            text
        }
    }
}

// The transcript as a conversation: the speaker and time on a quiet line, and
// what they said as text to read. With the sound, a click on a line plays from
// there, and the line that is being said is marked.
struct TranscriptView: View {
    let model: AppModel
    let library: LibraryState
    let text: String
    let player: RecordingPlayer?
    var follow: (Int) -> Void = { _ in }
    @State private var spoken: Int?

    var body: some View {
        let blocks = TranscriptDocument(markdown: text).blocks
        let isPlayable = player?.isReady == true

        // An hour of talk is a lot of text to lay out at once.
        LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                TranscriptLine(block: block, isSpoken: spoken == index, play: isPlayable ? block.time.map { time in
                    { library.play(from: time, in: model) }
                } : nil)
                .id(index)
            }
        }
        .task(id: player?.isPlaying) {
            guard let player else { return }
            let times = blocks.map(\.time)
            repeat {
                let line = player.time > 0 ? TranscriptDocument.index(at: player.time, in: times) : nil
                if line != spoken {
                    spoken = line
                    if let line, player.isPlaying { follow(line) }
                }
                try? await Task.sleep(for: .milliseconds(200))
            } while !Task.isCancelled && player.isPlaying
        }
        // Moved by hand while it was still.
        .onChange(of: player?.position) {
            guard let player, !player.isPlaying else { return }
            spoken = player.time > 0 ? TranscriptDocument.index(at: player.time, in: blocks.map(\.time)) : nil
        }
    }
}

private struct TranscriptLine: View {
    let block: TranscriptDocument.Block
    let isSpoken: Bool
    let play: (() -> Void)?
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // What the iPhone recorded has times, but nobody's name.
            if block.speaker != nil || block.timestamp != nil {
                HStack(spacing: 7) {
                    if let speaker = block.speaker {
                        Text(speaker)
                            .fontWeight(.semibold)
                            .foregroundStyle(speaker == "Me" ? Color.accentColor : Color.secondary)
                    }
                    if let timestamp = block.timestamp {
                        Text(timestamp)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    if isHovered, play != nil {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
                .font(.system(size: 12))
            }
            Text(block.text)
                .font(.system(size: 14))
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            isSpoken ? AnyShapeStyle(Color.accentColor.opacity(0.13)) : AnyShapeStyle(.primary.opacity(isHovered && play != nil ? 0.04 : 0)),
            in: .rect(cornerRadius: 10, style: .continuous)
        )
        .contentShape(.rect)
        // Beside the text's own clicks, so a word can still be marked and copied.
        .simultaneousGesture(TapGesture().onEnded { play?() })
        .onHover { isHovered = $0 }
        // Combined, the text that can be marked would be left out.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([block.speaker, block.timestamp, block.text].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(isSpoken ? [.isStaticText, .isSelected] : .isStaticText)
        .accessibilityAction(named: "Play from Here") { play?() }
    }
}
