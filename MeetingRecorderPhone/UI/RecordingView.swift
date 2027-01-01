import SwiftUI

// The running recording, opened: a page to write on, above the same panel.
struct RecordingView: View {
    @Bindable var model: PhoneModel
    // What the page showed last. It keeps that while it slides away, although
    // the recording and its notes have already gone into the list.
    @State private var last = (name: String?.none, startedAt: Date?.none, notes: "")
    // It opens with the keyboard, so the drawer starts out small.
    @State private var hasTyped = false
    @FocusState private var isTyping: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let isOver = model.recorderState == .idle

        NavigationStack {
            page(isOver: isOver)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "chevron.down") { dismiss() }
                    }
                    if isTyping {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Hide Keyboard", systemImage: "keyboard.chevron.compact.down") { isTyping = false }
                        }
                    }
                }
        }
        .phoneAlert(of: model, isActive: model.recorderState != .idle)
        .onChange(of: isOver, initial: true) { if isOver { dismiss() } }
        .onChange(of: model.ownNotes, initial: true) {
            if model.recorderState != .idle { last.notes = model.ownNotes }
        }
        .onChange(of: model.activeRecording?.session.startedAt, initial: true) {
            guard let recording = model.activeRecording else { return }
            last.name = recording.name
            last.startedAt = recording.session.startedAt
        }
        .onChange(of: isTyping) { if isTyping { hasTyped = true } }
    }

    private var title: String { model.activeRecording?.name ?? last.name ?? "New Meeting" }

    // Large text leaves no room for a title of its own and a drawer.
    @ViewBuilder
    private func page(isOver: Bool) -> some View {
        let editor = OwnNotesEditor(text: isOver ? .constant(last.notes) : $model.ownNotes, isTyping: $isTyping)
            // What is typed after Stop would reach nobody.
            .disabled(model.activeRecording == nil)

        if typeSize.isAccessibilitySize {
            editor.recordingPanel(of: model, opensNotes: false)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .pageTitle()
                        .lineLimit(2)
                    if let startedAt = last.startedAt {
                        Text("Started at \(startedAt.formatted(date: .omitted, time: .shortened))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 20)
                editor
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                RecordingDrawer(model: model, isCompact: isTyping || !hasTyped)
            }
            .toolbar(removing: .title)
        }
    }
}

// The same page for a meeting that is over.
struct OwnNotesSheet: View {
    let model: PhoneModel
    let record: TranscriptRecord
    @State private var text = ""
    @FocusState private var isTyping: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            OwnNotesEditor(text: $text, isTyping: $isTyping)
                .navigationTitle("My Notes")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", role: .cancel) { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save", role: .confirm) {
                            dismiss()
                            model.setOwnNotes(text, in: record)
                        }
                    }
                }
        }
        .interactiveDismissDisabled(text != (record.ownNotes ?? ""))
        .onAppear { text = record.ownNotes ?? "" }
    }
}

private struct OwnNotesEditor: View {
    @Binding var text: String
    let isTyping: FocusState<Bool>.Binding
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        TextEditor(text: $text)
            .focused(isTyping)
            .lineSpacing(3)
            .tint(.primary)
            .accessibilityLabel("My notes")
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Write down what matters to you."
                        // Above the keyboard there is no room for more.
                        + (typeSize.isAccessibilitySize ? "" : " The summary takes it into account."))
                        .foregroundStyle(.placeholder)
                        .fixedSize(horizontal: false, vertical: true)
                        // Where the editor puts its first line.
                        .padding(.top, 8)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 15)
            .onAppear { isTyping.wrappedValue = true }
    }
}
