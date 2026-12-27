import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct MeetingRecorderPhoneActivityBundle: WidgetBundle {
    var body: some Widget {
        RecordingLiveActivity()
        RecordMeetingControl()
    }
}

struct RecordingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivityAttributes.self) { context in
            LockScreenView(state: context.state)
                .padding(16)
                .activityBackgroundTint(nil)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 8) {
                        PhaseSymbol(phase: state.phase)
                        ElapsedText(phase: state.phase)
                    }
                    .font(.title2)
                    .padding(.leading, 6)
                    .frame(maxHeight: .infinity)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    RecordingButtons(phase: state.phase)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(state.title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 6)
                }
            } compactLeading: {
                PhaseSymbol(phase: state.phase)
            } compactTrailing: {
                ElapsedText(phase: state.phase)
                    .foregroundStyle(state.phase.color)
                    .frame(maxWidth: 60, alignment: .trailing)
            } minimal: {
                PhaseSymbol(phase: state.phase)
            }
            .keylineTint(state.phase.color)
        }
    }
}

private struct LockScreenView: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    PhaseSymbol(phase: state.phase)
                    ElapsedText(phase: state.phase)
                }
                .font(.title2.weight(.semibold))
                Text(state.title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            RecordingButtons(phase: state.phase)
        }
    }
}

private struct PhaseSymbol: View {
    let phase: RecordingActivityAttributes.Phase

    var body: some View {
        Image(systemName: phase.symbol)
            .foregroundStyle(phase.color)
            .accessibilityLabel(phase.label)
    }
}

private struct ElapsedText: View {
    let phase: RecordingActivityAttributes.Phase

    var body: some View {
        switch phase {
        case let .recording(since):
            // The system counts, so the app needn't send an update a second.
            Text(timerInterval: since...since.addingTimeInterval(24 * 3600), countsDown: false)
                .monospacedDigit()
        case let .paused(elapsed), let .interrupted(elapsed):
            Text(ElapsedTime.text(elapsed))
                .monospacedDigit()
        case .saving:
            Text("Saving")
        }
    }
}

private struct RecordingButtons: View {
    let phase: RecordingActivityAttributes.Phase

    var body: some View {
        HStack(spacing: 10) {
            switch phase {
            case .recording:
                button("Pause", "pause.fill", .secondary, PauseRecordingIntent())
                button("Stop", "stop.fill", .red, FinishRecordingIntent())
            case .paused, .interrupted:
                button("Resume", "record.circle", .secondary, ResumeRecordingIntent())
                button("Stop", "stop.fill", .red, FinishRecordingIntent())
            case .saving:
                EmptyView()
            }
        }
    }

    private func button(_ title: LocalizedStringKey, _ symbol: String, _ tint: Color, _ intent: some AppIntent) -> some View {
        Button(intent: intent) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.title3)
                .frame(width: 28, height: 28)
        }
        .buttonBorderShape(.circle)
        .buttonStyle(.bordered)
        .tint(tint)
    }
}

private extension RecordingActivityAttributes.ContentState {
    var title: String {
        switch phase {
        case .recording, .saving: name
        case .paused: "Paused · \(name)"
        case .interrupted: "The microphone is in use elsewhere"
        }
    }
}

private extension RecordingActivityAttributes.Phase {
    var symbol: String {
        switch self {
        case .recording, .saving: "waveform"
        case .paused: "pause.fill"
        case .interrupted: "microphone.slash.fill"
        }
    }

    var color: Color {
        switch self {
        case .recording: .red
        case .paused, .interrupted: .orange
        case .saving: .secondary
        }
    }

    var label: LocalizedStringKey {
        switch self {
        case .recording: "Recording"
        case .paused: "Paused"
        case .interrupted: "Interrupted"
        case .saving: "Saving"
        }
    }
}
