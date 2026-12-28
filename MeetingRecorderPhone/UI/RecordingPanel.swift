import SwiftUI

extension View {
    // The running recording, at the bottom of a screen and above its search
    // field. Every screen of the stack adds it itself: around the whole stack
    // it would cover the search field.
    func recordingPanel(of model: PhoneModel, opensNotes: Bool = true) -> some View {
        safeAreaInset(edge: .bottom) {
            if model.recorderState != .idle {
                RecordingPanel(model: model, opensNotes: opensNotes)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: model.recorderState == .idle)
    }
}

private struct RecordingPanel: View {
    let model: PhoneModel
    let opensNotes: Bool

    var body: some View {
        GlassEffectContainer {
            HStack(spacing: 14) {
                switch model.recorderState {
                case .idle:
                    EmptyView()
                case .starting:
                    ProgressView()
                    Text("Starting…")
                case .saving:
                    ProgressView()
                    Text("Saving…")
                case let .recording(recording):
                    RecordingControls(model: model, recording: recording, opensNotes: opensNotes)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .glassEffect(.regular, in: .rect(cornerRadius: 28))
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recording")
    }
}

private struct RecordingControls: View {
    let model: PhoneModel
    let recording: ActiveRecording
    let opensNotes: Bool

    var body: some View {
        TimelineView(.periodic(from: recording.clock.timerStart ?? .now, by: 1)) { context in
            let elapsed = ElapsedTime.text(recording.clock.elapsed(at: context.date))
            Button { model.sheet = .recording } label: {
                status(elapsed)
            }
            .buttonStyle(.plain)
            .allowsHitTesting(opensNotes)
            .accessibilityLabel(recording.pause == nil ? "Recording" : detail)
            .accessibilityValue(elapsed)
            .accessibilityHint(opensNotes ? "Opens your notes" : "")
            .accessibilityIdentifier("elapsed")
        }

        Button(
            recording.pause == nil ? "Pause" : "Resume",
            systemImage: recording.pause == nil ? "pause.fill" : "record.circle"
        ) {
            Task { recording.pause == nil ? await model.pauseRecording() : await model.resumeRecording() }
        }
        .buttonStyle(.bordered)
        .tint(.primary)
        .contentTransition(.symbolEffect(.replace))
        .modifier(RoundButton())
        Button("Stop", systemImage: "stop.fill") { Task { await model.stopRecording() } }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .modifier(RoundButton())
    }

    private func status(_ elapsed: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                Text(elapsed)
                    .font(.title2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(recording.pause == nil ? .primary : .secondary)
                if recording.pause == nil {
                    LevelMeter(level: model.recorder.level)
                }
            }
            Text(detail)
                .font(.footnote)
                .foregroundStyle(recording.pause == .interrupted ? Color.orange : .secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    private var detail: String {
        switch recording.pause {
        case nil: opensNotes && model.ownNotes.isEmpty ? "Tap to add notes" : recording.name ?? "Recording"
        case .byUser: "Paused"
        case .interrupted: "The microphone is in use elsewhere"
        }
    }
}

private struct RoundButton: ViewModifier {
    func body(content: Content) -> some View {
        content
            .labelStyle(.iconOnly)
            .buttonBorderShape(.circle)
            .controlSize(.large)
    }
}

// The last moments of sound, so it shows that the microphone hears something.
private struct LevelMeter: View {
    let level: () -> Float
    @Environment(\.scenePhase) private var scenePhase
    @State private var levels = [Float](repeating: 0, count: 14)

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(levels.indices, id: \.self) { index in
                Capsule()
                    .fill(.red)
                    .frame(width: 3, height: 3 + CGFloat(levels[index]) * 21)
            }
        }
        .frame(height: 24)
        .animation(.linear(duration: 0.1), value: levels)
        .accessibilityHidden(true)
        .task(id: scenePhase) {
            // A long recording mostly runs with the screen off.
            while scenePhase == .active, !Task.isCancelled {
                levels = Array(levels.dropFirst()) + [level()]
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
}
