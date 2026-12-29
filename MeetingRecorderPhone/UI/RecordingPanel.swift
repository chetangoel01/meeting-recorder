import SwiftUI

extension View {
    // The running recording, at the bottom of a screen. Where there is a red
    // button, it takes the place of the whole bar. Every screen of the stack
    // adds it itself: around the whole stack it would cover those bars.
    func recordingPanel(of model: PhoneModel, opensNotes: Bool = true, replacesButton: Bool = false) -> some View {
        modifier(RecordingPanelBar(model: model, opensNotes: opensNotes, replacesButton: replacesButton))
    }
}

extension Animation {
    // For what a recording moves. No bounce, because nothing was thrown.
    static func recording(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.2) : .smooth(duration: 0.35)
    }
}

// The panel is there a little longer than the recording, until it has gone
// back into the red button. The bar with the real button waits for that.
private struct RecordingPanelBar: ViewModifier {
    let model: PhoneModel
    let opensNotes: Bool
    let replacesButton: Bool
    // Nil until something changes on this screen.
    @State private var changed: RecorderState?
    @State private var opened: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Read here and not in an initializer, or the screen around it would be
    // drawn again with every change.
    private var shown: RecorderState { changed ?? model.recorderState }
    private var isOpen: Bool { opened ?? true }

    func body(content: Content) -> some View {
        content
            .safeAreaBar(edge: .bottom) {
                if shown != .idle {
                    RecordingPanel(
                        model: model,
                        state: shown,
                        opensNotes: opensNotes,
                        isRedButton: !isOpen && replacesButton && !reduceMotion
                    )
                    .opacity(isOpen || (replacesButton && !reduceMotion) ? 1 : 0)
                    .onAppear { withAnimation(.recording(reduceMotion: reduceMotion)) { opened = true } }
                }
            }
            .toolbar(shown == .idle ? .automatic : .hidden, for: .bottomBar)
            .onAppear {
                if changed == nil {
                    changed = model.recorderState
                    opened = model.recorderState != .idle
                }
            }
            .onChange(of: model.recorderState) { _, state in
                guard state == .idle else {
                    // A new panel opens when it appears. This one is still closing.
                    if shown != .idle, !isOpen {
                        withAnimation(.recording(reduceMotion: reduceMotion)) { opened = true }
                    }
                    changed = state
                    return
                }
                // Not when the spring rests, which takes another second.
                withAnimation(.recording(reduceMotion: reduceMotion), completionCriteria: .logicallyComplete) {
                    opened = false
                } completion: {
                    // Not animated: the list would lose its last rows for a
                    // moment, and the button looks the same.
                    if model.recorderState == .idle { changed = .idle }
                }
            }
    }
}

private struct RecordingPanel: View {
    let model: PhoneModel
    let state: RecorderState
    let opensNotes: Bool
    // Its glass has the size, place and looks of the red button.
    let isRedButton: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 14) {
                TimelineView(.periodic(from: recording?.clock.timerStart ?? .now, by: 1)) { context in
                    let elapsed = ElapsedTime.text(recording?.clock.elapsed(at: context.date) ?? 0)
                    Button { model.sheet = .recording } label: { status(elapsed) }
                        .buttonStyle(.plain)
                        .allowsHitTesting(opensNotes)
                        .accessibilityLabel(isRunning && pause == nil ? "Recording" : detail)
                        .accessibilityValue(elapsed)
                        .accessibilityHint(opensNotes ? "Opens your notes" : "")
                        .accessibilityIdentifier("elapsed")
                }
                RoundButton(title: pause == nil ? "Pause" : "Resume", symbol: pause == nil ? "pause.fill" : "record.circle") {
                    pause == nil ? await model.pauseRecording() : await model.resumeRecording()
                }
                .buttonStyle(.bordered)
                .tint(.primary)
                RoundButton(title: "Stop", symbol: "stop.fill", action: model.stopRecording)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
            }
            // Beside the buttons, large text would be cut off.
            if typeSize.isAccessibilitySize, !isSaidByTitle {
                detailLine
                    .accessibilityHidden(true)
                    .onTapGesture { if opensNotes { model.sheet = .recording } }
            }
        }
        // Starting and saving take a moment. Greyed out, the buttons would
        // only flicker.
        .allowsHitTesting(isRunning)
        .animation(.smooth(duration: 0.25), value: pause)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .opacity(isRedButton ? 0 : 1)
        .background(alignment: .bottomTrailing) {
            Color.clear
                .glassEffect(isRedButton ? .regular.tint(.red) : .regular, in: .rect(cornerRadius: 28))
                .overlay {
                    Image(systemName: "record.circle")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.white)
                        .opacity(isRedButton ? 1 : 0)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: isRedButton ? 48 : .infinity, maxHeight: isRedButton ? 48 : .infinity)
                // The bar keeps more distance from the sides, and less from
                // the bottom.
                .offset(x: isRedButton ? -16 : 0, y: isRedButton ? 10 : 0)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recording")
    }

    // Also when it is over and being saved.
    private var recording: ActiveRecording? {
        switch state {
        case let .recording(recording), let .saving(recording): recording
        case .idle, .starting: nil
        }
    }

    private var pause: ActiveRecording.Pause? { recording?.pause }

    private var isRunning: Bool {
        if case .recording = state { true } else { false }
    }

    private func status(_ elapsed: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // After an hour, large digits need all the room.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    digits(elapsed)
                    LevelMeter(level: model.recorder.level, isOn: isRunning && pause == nil)
                }
                digits(elapsed)
                    .minimumScaleFactor(0.6)
            }
            if !typeSize.isAccessibilitySize { detailLine }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    private func digits(_ elapsed: String) -> some View {
        Text(elapsed)
            .font(.title2.weight(.semibold).monospacedDigit())
            .foregroundStyle(isRunning && pause == nil ? .primary : .secondary)
            .lineLimit(1)
    }

    private var detailLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if pause == .interrupted {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
            }
            Text(detail)
                .foregroundStyle(pause == .interrupted ? .primary : .secondary)
                .lineLimit(2)
                .contentTransition(.opacity)
        }
        .font(.footnote)
    }

    // The page with the notes has the name above it.
    private var isSaidByTitle: Bool { !opensNotes && isRunning && pause == nil }

    private var detail: String {
        switch state {
        case .idle: ""
        case .starting: "Starting…"
        case .saving: "Saving…"
        case let .recording(recording):
            switch recording.pause {
            case .byUser: "Paused"
            case .interrupted: "The microphone is in use elsewhere"
            case nil where opensNotes: model.ownNotes.isEmpty ? "Tap to add notes" : "Edit notes"
            case nil: recording.name ?? "Recording"
            }
        }
    }
}

// Every symbol gets the same room, so the button keeps its size when its
// symbol changes.
private struct RoundButton: View {
    let title: String
    let symbol: String
    let action: () async -> Void
    @ScaledMetric(relativeTo: .title3) private var side = 18

    var body: some View {
        Button { Task { await action() } } label: {
            Image(systemName: symbol)
                .contentTransition(.symbolEffect(.replace))
                // Larger ones would leave no room for the time.
                .frame(width: min(side, 32), height: min(side, 32))
        }
        .accessibilityLabel(title)
        .buttonBorderShape(.circle)
        .controlSize(.large)
    }
}

// The last moments of sound, so it shows that the microphone hears something.
// When nothing is recorded it is a flat, grey line.
private struct LevelMeter: View {
    let level: @MainActor () async -> Float
    let isOn: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .title2) private var unit = 1
    @State private var levels = Self.silence

    private static let silence = Levels(values: .init(repeating: 0, count: 14))

    // Beside large digits there is only room for the latest half.
    private var count: Int { typeSize.isAccessibilitySize ? 7 : 14 }

    var body: some View {
        LevelBars(levels: levels, count: count, unit: unit)
            .fill(isOn ? AnyShapeStyle(.red) : AnyShapeStyle(.tertiary))
            .frame(width: (CGFloat(count) * 5.5 - 2.5) * unit, height: 24 * unit)
            .animation(isOn ? .linear(duration: 0.1) : .smooth(duration: 0.3), value: levels)
            .accessibilityHidden(true)
            .task(id: isOn && scenePhase == .active) {
                guard isOn else { return levels = Self.silence }
                // A long recording mostly runs with the screen off.
                while scenePhase == .active, !Task.isCancelled {
                    let latest = await level()
                    levels.values = Array(levels.values.dropFirst()) + [latest]
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
    }
}

// One shape for all bars. It moves the whole time, and as a view for each bar
// the panel would be laid out again in every frame.
private struct LevelBars: Shape {
    var levels: Levels
    let count: Int
    let unit: CGFloat

    var animatableData: Levels {
        get { levels }
        set { levels = newValue }
    }

    nonisolated func path(in rect: CGRect) -> Path {
        var path = Path()
        for (index, level) in levels.values.suffix(count).enumerated() {
            let height = (3 + CGFloat(level) * 21) * unit
            let bar = CGRect(x: CGFloat(index) * 5.5 * unit, y: rect.midY - height / 2, width: 3 * unit, height: height)
            path.addRoundedRect(in: bar, cornerSize: CGSize(width: 1.5 * unit, height: 1.5 * unit))
        }
        return path
    }
}

private struct Levels: VectorArithmetic {
    var values: [Float]

    static let zero = Levels(values: [])

    // Zero has no bars, so the longer one decides.
    private static func combine(_ a: Levels, _ b: Levels, _ operation: (Float, Float) -> Float) -> Levels {
        Levels(values: (0..<max(a.values.count, b.values.count)).map { index in
            operation(
                index < a.values.count ? a.values[index] : 0,
                index < b.values.count ? b.values[index] : 0
            )
        })
    }

    static func + (a: Levels, b: Levels) -> Levels { combine(a, b, +) }
    static func - (a: Levels, b: Levels) -> Levels { combine(a, b, -) }

    mutating func scale(by factor: Double) {
        values = values.map { $0 * Float(factor) }
    }

    var magnitudeSquared: Double {
        values.reduce(0) { $0 + Double($1 * $1) }
    }
}
