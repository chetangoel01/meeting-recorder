import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

// The system draws this: in the Dynamic Island on MacBook Pros that have
// one, and in the menu bar on every other Mac running macOS 27.3 or later.
// It shows the same moments as the camera overlay, in the same words.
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
                    IslandMark(state: state)
                        .frame(width: Island.side, height: Island.top, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    // Without a time it still keeps its room.
                    Color.clear
                        .frame(width: Island.side, height: Island.top)
                        .overlay(alignment: .trailing) {
                            if let start = state.startedAt {
                                RecordingTimer(start: start, width: Island.side)
                                    .font(.title3)
                            }
                        }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    IslandContent(state: state)
                        .frame(minWidth: Island.content, maxWidth: .infinity)
                }
            } compactLeading: {
                StageSymbol(state: state)
            } compactTrailing: {
                CompactTrailing(state: state)
            } minimal: {
                StageSymbol(state: state)
            }
            .contentMargins(.horizontal, 18, for: .expanded)
            .contentMargins(.vertical, 10, for: .expanded)
            .keylineTint(state.isRecording ? .red : .accentColor)
        }
    }
}

// MARK: - The opened Dynamic Island

// Sizes before macOS scales the island down to four fifths. Both sides of the
// camera always take the same room and the content below is never narrower, so
// the island is as wide in every moment and everything in it sits centered.
private enum Island {
    static let side: CGFloat = 116
    static let top: CGFloat = 34
    static let content: CGFloat = 316
}

// Left of the camera: a waveform while it records, else the moment's symbol.
private struct IslandMark: View {
    let state: MeetingActivityContent

    var body: some View {
        if state.isRecording {
            Waveform()
                .accessibilityElement()
                .accessibilityLabel("Recording")
        } else {
            StageSymbol(state: state)
                .font(.title)
        }
    }
}

private struct Waveform: View {
    private static let bars: [CGFloat] = [6, 11, 18, 9, 14, 23, 14, 7, 17, 10, 5]

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(Self.bars.indices, id: \.self) { index in
                Capsule()
                    .frame(width: 3, height: Self.bars[index])
            }
        }
        .foregroundStyle(.red)
    }
}

// Below the camera: what this is about and what can be done.
private struct IslandContent: View {
    let state: MeetingActivityContent

    var body: some View {
        if state.stage == .recording {
            // The waveform and the time say enough. Words come only for what
            // the switches can't say, and below them, so that nothing moves
            // away under the pointer.
            VStack(spacing: 8) {
                RecordingControls(state: state, diameter: 46, spacing: 14, hasCallAudio: true)
                if state.needsWords {
                    Text(state.detail)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 11)
        } else {
            VStack(spacing: 10) {
                VStack(spacing: 2) {
                    Text(state.title)
                        .font(.title2.weight(.semibold))
                    if !state.detail.isEmpty {
                        Text(state.detail)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                AnswerRow(state: state, height: 36, fillsWidth: true)
            }
            .padding(.bottom, 4)
        }
    }
}

// MARK: - Pieces

private extension MeetingActivityContent {
    // A recording whose call has ended goes on until it is stopped.
    var isRecording: Bool { stage == .recording || stage == .callEnded }

    var hasProblem: Bool { microphone == .problem || callAudio == .problem }

    // The side of the call that isn't recorded, which the small forms show in
    // place of the waveform. What should be recorded comes before what was
    // switched off.
    var missingSide: String? {
        if microphone == .problem { return "microphone.slash.fill" }
        if callAudio == .problem { return "speaker.slash.fill" }
        if microphone == .off { return "microphone.slash.fill" }
        return callAudio == .off ? "speaker.slash.fill" : nil
    }

    // A switch that is off says so itself. A side that doesn't work, a
    // recording of nothing at all and a reconnect need words.
    var needsWords: Bool {
        switch (microphone, callAudio) {
        case (.off, .on), (.on, .off): false
        default: !detail.isEmpty
        }
    }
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
            Image(systemName: state.missingSide ?? "waveform")
                .foregroundStyle(state.hasProblem ? .yellow : .red)
                .accessibilityLabel(state.missingSide == nil ? "Recording" : "Recording. \(state.detail)")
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
            if let start = state.startedAt {
                RecordingTimer(start: start, width: 44)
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

// MARK: - Controls

// The round buttons of a call: one switch for each side, and Stop.
private struct RecordingControls: View {
    let state: MeetingActivityContent
    let diameter: CGFloat
    let spacing: CGFloat
    var hasCallAudio = false

    var body: some View {
        HStack(spacing: spacing) {
            if state.microphone == .problem {
                // It can't be switched on from here.
                problem("microphone.slash.fill")
            } else {
                toggle(
                    "Microphone",
                    isOn: state.microphone == .on,
                    symbols: ("microphone.fill", "microphone.slash.fill"),
                    .toggleMicrophone
                )
            }
            if state.callAudio == .problem {
                if state.offersSystemAudio {
                    Button(intent: MeetingActivityActionIntent(.allowSystemAudio)) {
                        problem("speaker.slash.fill")
                    }
                    .buttonStyle(.plain)
                    .help("Allow System Audio…")
                } else {
                    problem("speaker.slash.fill")
                }
            } else if hasCallAudio {
                toggle(
                    "Call Audio",
                    isOn: state.callAudio == .on,
                    symbols: ("speaker.wave.2.fill", "speaker.slash.fill"),
                    .toggleCallAudio
                )
            }
            Button(intent: MeetingActivityActionIntent(.stop)) {
                Label("Stop", systemImage: "stop.fill")
                    .labelStyle(.iconOnly)
                    .modifier(RoundFace(symbol: .red, fill: .red.opacity(0.2), diameter: diameter))
            }
            .buttonStyle(.plain)
            .help("Stop")
        }
    }

    private func problem(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .modifier(RoundFace(symbol: .yellow, diameter: diameter))
            .accessibilityLabel(state.detail)
    }

    // Whatever is on or off is a toggle, because macOS flips one the moment
    // it's pressed. A button changes only when the app has answered and the
    // activity is drawn again, a third of a second later.
    private func toggle(
        _ label: String,
        isOn: Bool,
        symbols: (on: String, off: String),
        _ action: MeetingActivityAction
    ) -> some View {
        Toggle(isOn: isOn, intent: MeetingActivityActionIntent(action)) {
            Text(label)
        }
        .toggleStyle(SourceToggleStyle(on: symbols.on, off: symbols.off, diameter: diameter))
        .help(label)
    }
}

// Dark while its side is recorded, white when it's switched off, like the mute
// button of a phone call. macOS draws both ahead of time, so everything that
// tells them apart has to come from the switch and not from the activity's
// state.
private struct SourceToggleStyle: ToggleStyle {
    let on: String
    let off: String
    let diameter: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            Label {
                configuration.label
            } icon: {
                Image(systemName: configuration.isOn ? on : off)
            }
            .labelStyle(.iconOnly)
            .modifier(RoundFace(
                symbol: configuration.isOn ? .white : .black,
                fill: configuration.isOn ? RoundFace.quiet : .white,
                diameter: diameter
            ))
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

private struct RoundFace: ViewModifier {
    static let quiet = Color.white.opacity(0.15)

    let symbol: Color
    var fill = Self.quiet
    let diameter: CGFloat

    func body(content: Content) -> some View {
        content
            .font(.system(size: diameter * 0.35, weight: .medium))
            .foregroundStyle(symbol)
            .frame(width: diameter, height: diameter)
            .background(fill, in: .circle)
            .contentShape(.circle)
    }
}

// The answers to a question, "no" first. The opened island has room for the
// words; the banner says "no" with a cross.
private struct AnswerRow: View {
    let state: MeetingActivityContent
    let height: CGFloat
    var fillsWidth = false

    var body: some View {
        HStack(spacing: fillsWidth ? 12 : 8) {
            switch state.stage {
            case .question:
                no("Don’t Record", .dontRecord)
                yes("Record", .record)
            case .callEnded:
                no("Keep Recording", .keepRecording)
                yes("Stop", .stop, fill: .red)
            case .cannotRecord:
                no("Dismiss", .dismiss)
                if state.offersSystemAudio {
                    yes("Allow…", .allowSystemAudio)
                }
            case .starting, .recording, .saving, .saved:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private func no(_ title: String, _ action: MeetingActivityAction) -> some View {
        if fillsWidth {
            capsule(title, action, fill: RoundFace.quiet)
        } else {
            Button(intent: MeetingActivityActionIntent(action)) {
                Label(title, systemImage: "xmark")
                    .labelStyle(.iconOnly)
                    .modifier(RoundFace(symbol: .white, diameter: height))
            }
            .buttonStyle(.plain)
            .help(title)
        }
    }

    private func yes(_ title: String, _ action: MeetingActivityAction, fill: Color = .accentColor) -> some View {
        capsule(title, action, fill: fill)
    }

    private func capsule(_ title: String, _ action: MeetingActivityAction, fill: Color) -> some View {
        Button(intent: MeetingActivityActionIntent(action)) {
            Text(title)
                .font(.title3.weight(.medium))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 14)
                .frame(maxWidth: fillsWidth ? .infinity : nil)
                .frame(height: height)
                .background(fill, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - The banner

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
                    }
                }
                if !state.detail.isEmpty {
                    Text(state.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if state.stage == .recording {
                RecordingControls(state: state, diameter: 34, spacing: 8)
            } else {
                AnswerRow(state: state, height: 34)
                    .fixedSize()
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }
}
