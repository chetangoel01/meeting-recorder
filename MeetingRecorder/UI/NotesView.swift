import SwiftUI

// A meeting's notes. Its action items are check boxes, and ticking one ticks
// it in the file.
struct NotesView: View {
    let model: AppModel
    let record: TranscriptRecord

    var body: some View {
        let blocks = NotesDocument(markdown: record.readableNotes).blocks

        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                row(block)
                    .padding(.top, block.isHeading && index > 0 ? 14 : 0)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func row(_ block: NotesDocument.Block) -> some View {
        switch block {
        case let .heading(text):
            Text(Self.inline(text))
                .font(.headline)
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
            Toggle(isOn: Binding(
                get: { task.isDone },
                set: { model.setTask(task, done: $0, in: record) }
            )) {
                line(task.text)
            }
            .toggleStyle(.checkbox)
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
            .font(.body)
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

private extension NotesDocument.Block {
    var isHeading: Bool {
        if case .heading = self { return true }
        return false
    }
}

// The transcript as a conversation: the speaker and time on a quiet line,
// and what they said as text to read.
struct TranscriptView: View {
    let text: String

    var body: some View {
        let blocks = TranscriptDocument(markdown: text).blocks

        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                VStack(alignment: .leading, spacing: 4) {
                    if block.speaker != nil || block.timestamp != nil {
                        HStack(spacing: 6) {
                            if let speaker = block.speaker {
                                Text(speaker)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(speaker == "Me" ? Color.accentColor : Color.secondary)
                            }
                            if let timestamp = block.timestamp {
                                Text(timestamp)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    Text(block.text)
                        .font(.body)
                        .lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .textSelection(.enabled)
    }
}
