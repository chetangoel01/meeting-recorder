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
        RecordMeetingControl()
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
                    if let start = state.startedAt {
                        RecordingTimer(start: start, width: 72)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.red)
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
            .keylineTint(state.isRecording ? .red : .accentColor)
        }
    }
}

// MARK: - Pieces

private extension MeetingActivityContent {
    // A recording whose call has ended goes on until it is stopped.
    var isRecording: Bool { stage == .recording || stage == .callEnded }
}

private struct StageSymbol: View {
    let state: MeetingActivityContent

    var body: some View {
        switch state.stage {
        case .question:
            Image(systemName: state.fromBrowser ? "globe" : "video.fill")
                .foregroundStyle(.tint)
        case .starting:
            Image(systemName: "record.circle")
                .foregroundStyle(.red)
        case .recording, .callEnded:
            Image(systemName: "record.circle.fill")
                .foregroundStyle(.red)
                .symbolEffect(.pulse, isActive: true)
        case .saving:
            Image(systemName: "progress.indicator")
                .symbolEffect(.variableColor.iterative, isActive: true)
        case .saved:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .cannotRecord:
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
            HStack(spacing: 4) {
                MicrophoneMark(microphone: state.microphone)
                if let start = state.startedAt {
                    RecordingTimer(start: start, width: 44)
                }
            }
        case .question:
            Text(state.title)
                .lineLimit(1)
                .frame(maxWidth: 80)
        case .starting, .callEnded, .saving, .saved, .cannotRecord:
            Text(state.title)
                .lineLimit(1)
                .frame(maxWidth: 96)
        }
    }
}

// The system runs this timer. Its Text claims all the width it is offered, so
// it needs a fixed frame to stay visible; after an hour it shrinks to fit.
private struct RecordingTimer: View {
    let start: Date
    let width: CGFloat
    var alignment = Alignment.trailing

    var body: some View {
        Text(start, style: .timer)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .multilineTextAlignment(alignment == .leading ? .leading : .trailing)
            .frame(width: width, alignment: alignment)
    }
}

// Only there when the microphone isn't part of the recording.
private struct MicrophoneMark: View {
    let microphone: MeetingActivityContent.Microphone

    var body: some View {
        if microphone != .on {
            Image(systemName: "microphone.slash.fill")
                .foregroundStyle(microphone == .problem ? .yellow : .white)
                .accessibilityLabel("Microphone off")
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

// The same controls the camera overlay offers for each moment.
private struct ActionRow: View {
    let state: MeetingActivityContent

    var body: some View {
        HStack(spacing: 8) {
            switch state.stage {
            case .question:
                button("Don’t Record", "xmark", .dontRecord)
                prominent("Record", "record.circle", .record)
            case .recording:
                // A missing microphone can't be switched on from here; the
                // line under the name says what is wrong with it.
                if state.microphone != .problem {
                    button(
                        state.microphone == .on ? "Turn Microphone Off" : "Turn Microphone On",
                        state.microphone == .on ? "microphone.fill" : "microphone.slash.fill",
                        .toggleMicrophone
                    )
                }
                prominent("Stop", "stop.fill", .stop, tint: .red)
            case .callEnded:
                button("Keep Recording", "xmark", .keepRecording)
                prominent("Stop", "stop.fill", .stop, tint: .red)
            case .cannotRecord:
                button("Dismiss", "xmark", .dismiss)
                if state.offersSystemAudio {
                    prominent("Allow…", "lock.open.fill", .allowSystemAudio)
                }
            case .starting, .saving, .saved:
                EmptyView()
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
                    if let start = state.startedAt {
                        RecordingTimer(start: start, width: 60, alignment: .leading)
                            .font(.headline)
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
