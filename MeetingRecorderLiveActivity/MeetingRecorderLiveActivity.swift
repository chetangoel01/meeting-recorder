import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

// The system draws this: in the Dynamic Island on MacBook Pros that have
// one, and in the menu bar on every other Mac running macOS 27.3 or later.
// It mirrors the camera overlay's states, with the same symbols and words.
@main
struct MeetingRecorderLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        MeetingLiveActivity()
    }
}

struct MeetingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MeetingActivityAttributes.self) { context in
            // The banner and the menu bar's open presentation.
            MeetingActivityBanner(state: context.state)
                .padding(14)
                .activityBackgroundTint(.black)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    StageSymbol(state: state)
                        .font(.title2)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.title)
                            .font(.headline)
                            .lineLimit(1)
                        DetailLine(state: state)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if state.stage == .recording, let start = state.startedAt {
                        // A timer Text claims all the width it is offered,
                        // so it needs a fixed frame to stay visible.
                        Text(start, style: .timer)
                            .font(.title3.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.red)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 72, alignment: .trailing)
                            .padding(.trailing, 4)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ActionRow(state: state)
                }
            } compactLeading: {
                StageSymbol(state: state)
            } compactTrailing: {
                CompactTrailing(state: state)
            } minimal: {
                StageSymbol(state: state)
            }
            .keylineTint(state.stage == .recording ? .red : .accentColor)
        }
    }
}

// MARK: - Pieces

private struct StageSymbol: View {
    let state: MeetingActivityContent

    var body: some View {
        switch state.stage {
        case .prompt:
            Image(systemName: state.fromBrowser ? "globe" : "video.fill")
                .foregroundStyle(.tint)
        case .preparing:
            Image(systemName: "record.circle")
                .foregroundStyle(.red)
        case .recording:
            Image(systemName: state.hasWarning ? "exclamationmark.triangle.fill" : "record.circle.fill")
                .foregroundStyle(state.hasWarning ? .yellow : .red)
                .symbolEffect(.pulse, isActive: !state.hasWarning)
        case .saving, .analyzing:
            Image(systemName: "progress.indicator")
                .symbolEffect(.variableColor.iterative, isActive: true)
        case .transcribing:
            if let progress = state.progress {
                ProgressView(value: progress)
                    .progressViewStyle(.circular)
            } else {
                Image(systemName: "progress.indicator")
            }
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
        }
    }
}

private struct CompactTrailing: View {
    let state: MeetingActivityContent

    var body: some View {
        switch state.stage {
        case .recording:
            if let start = state.startedAt {
                Text(start, style: .timer)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 44, alignment: .trailing)
            }
        case .transcribing:
            Text(state.detail)
                .monospacedDigit()
        case .prompt:
            Text(state.title)
                .lineLimit(1)
                .frame(maxWidth: 80)
        default:
            Text(state.title)
                .lineLimit(1)
                .frame(maxWidth: 96)
        }
    }
}

private struct DetailLine: View {
    let state: MeetingActivityContent

    var body: some View {
        if !state.detail.isEmpty {
            Text(state.detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .contentTransition(.numericText())
        }
    }
}

// The same two or three controls the camera overlay offers for each state.
private struct ActionRow: View {
    let state: MeetingActivityContent

    var body: some View {
        HStack(spacing: 8) {
            switch state.stage {
            case .prompt:
                button("Not a Meeting", "xmark", .notAMeeting)
                prominent("Record", "record.circle", .record)
            case .recording:
                button(
                    state.microphoneOn ? "Mute Microphone" : "Unmute Microphone",
                    state.microphoneOn ? "mic.fill" : "mic.slash.fill",
                    .toggleMicrophone
                )
                prominent("Stop", "stop.fill", .stop, tint: .red)
            case .completed:
                button("Copy Transcript", "doc.on.doc", .copyTranscript)
                button("Dismiss", "xmark", .dismiss)
            case .failed:
                if state.needsSettings {
                    prominent("Settings", "key.fill", .openSettings)
                } else if state.canRetry {
                    prominent("Retry", "arrow.clockwise", .retry)
                    button("Show Audio", "waveform", .revealAudio)
                }
                button("Dismiss", "xmark", .dismiss)
            case .preparing, .saving, .transcribing, .analyzing:
                if let progress = state.progress {
                    ProgressView(value: progress)
                        .tint(.accentColor)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func button(_ label: String, _ symbol: String, _ action: MeetingActivityAction) -> some View {
        Button(intent: MeetingActivityActionIntent(action)) {
            Label(label, systemImage: symbol)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .labelStyle(.iconOnly)
        .help(label)
    }

    private func prominent(
        _ label: String,
        _ symbol: String,
        _ action: MeetingActivityAction,
        tint: Color = .accentColor
    ) -> some View {
        Button(intent: MeetingActivityActionIntent(action)) {
            Label(label, systemImage: symbol)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .tint(tint)
    }
}

private struct MeetingActivityBanner: View {
    let state: MeetingActivityContent

    var body: some View {
        HStack(spacing: 10) {
            StageSymbol(state: state)
                .font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(state.title)
                        .font(.headline)
                        .lineLimit(1)
                    if state.stage == .recording, let start = state.startedAt {
                        Text(start, style: .timer)
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(.red)
                    }
                }
                DetailLine(state: state)
            }
            Spacer(minLength: 8)
            ActionRow(state: state)
                .fixedSize()
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }
}
