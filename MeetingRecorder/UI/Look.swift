import SwiftUI

// What the library's views share: text on a plain page, a grey card for what is
// going on right now, and red for nothing but recording.
extension Color {
    static let page = Color(light: 0xFFFFFF, dark: 0x161618)
    static let card = Color(light: 0xF4F4F6, dark: 0x222225)
}

extension View {
    func card() -> some View {
        background(Color.card, in: .rect(cornerRadius: 16, style: .continuous))
    }

    // Large letters need less room between them.
    func meetingTitle(_ size: CGFloat) -> some View {
        font(.system(size: size, weight: .bold))
            .tracking(size * -0.025)
    }
}

// Something large to press that isn't drawn as a button. It only answers the
// pointer.
struct SurfaceStyle<Outline: Shape>: ButtonStyle {
    let outline: Outline
    var isSelected = false
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                if isSelected { outline.fill(.primary.opacity(0.08)) }
                outline.fill(.primary.opacity(configuration.isPressed ? 0.08 : isHovered ? 0.04 : 0))
            }
            .contentShape(outline)
            .onHover { isHovered = $0 }
    }
}

// A round box to tick. It writes into the meeting's file.
struct TaskCheck: View {
    let model: AppModel
    let record: TranscriptRecord
    let task: NotesDocument.Task
    @State private var isHovered = false

    var body: some View {
        Button {
            model.setTask(task, done: !task.isDone, in: record)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17.5))
                    .foregroundStyle(task.isDone || isHovered ? .primary : .tertiary)
                    .contentTransition(.symbolEffect(.replace))
                Text(InlineMarkdown.plain(task.text))
                    .font(.system(size: 15))
                    .foregroundStyle(task.isDone ? .secondary : .primary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        // The notes are being written, and the box would be gone with the old ones.
        .disabled(model.isWritingNotes(for: record.id))
        .accessibilityLabel(InlineMarkdown.plain(task.text))
        .accessibilityValue(task.isDone ? "Done" : "Not done")
        .accessibilityAddTraits(task.isDone ? [.isToggle, .isSelected] : .isToggle)
    }
}

struct QuestionLine: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 17.5))
                .foregroundStyle(.orange)
                .accessibilityLabel("Open question")
            Text(text)
                .font(.system(size: 15))
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// What to do about a failure, or that it's the app's turn.
struct Warning: View {
    let text: String

    var body: some View {
        Label {
            Text(text).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .labelStyle(.titleAndIcon)
    }
}
