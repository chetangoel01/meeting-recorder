import SwiftUI

// The running recording, opened: how long, how loud, and a page to write on.
struct RecordingView: View {
    @Bindable var model: PhoneModel
    // What the page showed last. It keeps that while it slides away, although
    // the recording and its notes have already gone into the list.
    @State private var last = (state: RecorderState.starting, notes: "")
    @FocusState private var isTyping: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isOver = model.recorderState == .idle
        let face = RecordingFace(model: model, state: isOver ? last.state : model.recorderState)

        NavigationStack {
            page(face, isOver: isOver)
                .background(Color.page.ignoresSafeArea())
                // Only the calendar knows one before it is over.
                .navigationTitle(face.recording?.name ?? "")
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
        .onChange(of: model.recorderState, initial: true) { _, state in
            if state != .idle { last.state = state }
        }
    }

    // The keyboard takes the room of the large time, and then it is beside
    // Stop, as on every other screen. So it is with the largest text.
    private func page(_ face: RecordingFace, isOver: Bool) -> some View {
        let showsStage = !isTyping && !typeSize.isAccessibilitySize

        return VStack(alignment: .leading, spacing: 0) {
            if showsStage {
                RecordingStage(face: face)
                    .padding(.bottom, 24)
                    .transition(.opacity)
            }
            Text("My notes")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 20)
            OwnNotesEditor(text: isOver ? .constant(last.notes) : $model.ownNotes, isTyping: $isTyping)
                // What is typed after Stop would reach nobody.
                .disabled(model.activeRecording == nil)
        }
        .padding(.top, 8)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            RecordArea(face: face, showsTime: !showsStage)
                .background { Color.page.ignoresSafeArea(edges: .bottom) }
        }
        .animation(.recording(reduceMotion: reduceMotion), value: isTyping)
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
        .onAppear {
            text = record.ownNotes ?? ""
            isTyping = true
        }
    }
}

private struct OwnNotesEditor: View {
    @Binding var text: String
    let isTyping: FocusState<Bool>.Binding

    var body: some View {
        TextEditor(text: $text)
            .focused(isTyping)
            .lineSpacing(3)
            .tint(.primary)
            .accessibilityLabel("My notes")
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Write something down")
                        .foregroundStyle(.placeholder)
                        .fixedSize(horizontal: false, vertical: true)
                        // Where the editor puts its first line.
                        .padding(.top, 8)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .scrollContentBackground(.hidden)
            .padding(.horizontal, 15)
    }
}
