import SwiftUI

// The running recording, opened: a page to write on, above the same panel.
struct RecordingView: View {
    @Bindable var model: PhoneModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            OwnNotesEditor(text: $model.ownNotes)
                // What is typed after Stop would reach nobody.
                .disabled(model.activeRecording == nil)
                .recordingPanel(of: model, opensNotes: false)
                .navigationTitle(model.activeRecording?.name ?? "Recording")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "chevron.down") { dismiss() }
                    }
                }
        }
        .phoneAlert(of: model, isActive: model.recorderState != .idle)
        .onChange(of: model.recorderState == .idle, initial: true) { _, isOver in
            if isOver { dismiss() }
        }
    }
}

// The same page for a meeting that is over.
struct OwnNotesSheet: View {
    let model: PhoneModel
    let record: TranscriptRecord
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            OwnNotesEditor(text: $text)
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
    @FocusState private var isTyping: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        TextEditor(text: $text)
            .focused($isTyping)
            .lineSpacing(3)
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
            .onAppear { isTyping = true }
    }
}
