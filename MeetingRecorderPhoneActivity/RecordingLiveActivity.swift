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
                .widgetURL(RecordingActivityAttributes.link)
        } dynamicIsland: { context in
            let state = context.state
            // An iPhone's activity also opens like this in the menu bar and
            // the Dynamic Island of a Mac nearby. It is laid out like the Mac
            // app's own, so the two look like one app.
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    IslandMark(phase: state.phase)
                        .frame(width: Island.side, height: Island.top, alignment: .leading)
                        .padding(.leading, Island.corner)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    ElapsedText(phase: state.phase)
                        .font(.title3)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .multilineTextAlignment(.trailing)
                        .frame(width: Island.side, height: Island.top, alignment: .trailing)
                        .padding(.trailing, Island.corner)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        RecordingButtons(phase: state.phase, diameter: 46, spacing: 14)
                        // The waveform and the time say that it records.
                        if let words = state.words {
                            Text(words)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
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
            .widgetURL(RecordingActivityAttributes.link)
            .keylineTint(state.phase.color)
        }
    }
}

// The same room on both sides of the camera, so everything sits centered.
private enum Island {
    static let side: CGFloat = 84
    // The island cuts off what is nearer to its round corners.
    static let corner: CGFloat = 12
    static let top: CGFloat = 34
}

private struct IslandMark: View {
    private static let bars: [CGFloat] = [6, 11, 18, 9, 14, 23, 14, 7, 17, 10, 5]

    let phase: RecordingActivityAttributes.Phase

    var body: some View {
        if case .recording = phase {
            HStack(spacing: 2.5) {
                ForEach(Self.bars.indices, id: \.self) { index in
                    Capsule()
                        .frame(width: 3, height: Self.bars[index])
                }
            }
            .foregroundStyle(phase.color)
            .accessibilityElement()
            .accessibilityLabel(phase.label)
        } else {
            PhaseSymbol(phase: phase)
                .font(.title2)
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
            RecordingButtons(phase: state.phase, diameter: 44, spacing: 10)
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
    let diameter: CGFloat
    let spacing: CGFloat

    var body: some View {
        HStack(spacing: spacing) {
            switch phase {
            case .recording:
                button("Pause", "pause.fill", .primary, .primary.opacity(0.15), PauseRecordingIntent())
                stop
            case .paused, .interrupted:
                button("Resume", "record.circle", .primary, .primary.opacity(0.15), ResumeRecordingIntent())
                stop
            case .saving:
                EmptyView()
            }
        }
    }

    private var stop: some View {
        button("Stop", "stop.fill", .red, .red.opacity(0.2), FinishRecordingIntent())
    }

    private func button(
        _ title: LocalizedStringKey,
        _ symbol: String,
        _ color: Color,
        _ fill: Color,
        _ intent: some AppIntent
    ) -> some View {
        Button(intent: intent) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.system(size: diameter * 0.38, weight: .medium))
                .foregroundStyle(color)
                .frame(width: diameter, height: diameter)
                .background(fill, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
    }
}

private extension RecordingActivityAttributes.ContentState {
    var title: String { words ?? "Recording" }

    // What the waveform and the time don't say.
    var words: String? {
        switch phase {
        case .recording: name
        case .saving: name ?? "Saving the recording"
        case .paused: name.map { "Paused · \($0)" } ?? "Paused"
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
