import SwiftUI

extension View {
    // The record button has the bottom of the screen for itself: the list ends
    // where it begins, so nothing floats and nothing is covered. While
    // something is recorded, the time and Pause are beside it.
    func recordArea(of model: PhoneModel, isHidden: Bool = false) -> some View {
        modifier(BottomArea(model: model, isAlwaysThere: !isHidden, hasOther: false) { EmptyView() })
    }

    // A meeting has its player there, until something is recorded.
    func recordArea(of model: PhoneModel, hasOther: Bool, @ViewBuilder otherwise: () -> some View) -> some View {
        modifier(BottomArea(model: model, isAlwaysThere: false, hasOther: hasOther, otherwise: otherwise))
    }
}

extension Animation {
    // For what a recording moves. No bounce, because nothing was thrown.
    static func recording(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.2) : .smooth(duration: 0.3)
    }
}

// Every screen of the stack has its own, and it slides away with the screen.
private struct BottomArea<Otherwise: View>: ViewModifier {
    let model: PhoneModel
    let isAlwaysThere: Bool
    let hasOther: Bool
    @ViewBuilder let otherwise: Otherwise
    // The list goes on below the edge.
    @State private var hasMore = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let records = isAlwaysThere || model.recorderState != .idle

        content
            .scrollEdgeEffectHidden(true, for: .bottom)
            .onScrollGeometryChange(for: Bool.self) {
                $0.contentSize.height - $0.contentOffset.y - $0.containerSize.height + $0.contentInsets.bottom > 4
            } action: { hasMore = $1 }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ZStack(alignment: .bottom) {
                    if records {
                        RecordArea(face: RecordingFace(model: model, state: model.recorderState)) { model.sheet = .recording }
                            .transition(.opacity)
                    } else if hasOther {
                        otherwise
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity)
                .background { Color.page.opacity(records || hasOther ? 1 : 0).ignoresSafeArea(edges: .bottom) }
                .overlay(alignment: .top) {
                    Color(.separator)
                        .frame(height: 0.5)
                        .opacity(hasMore && (records || hasOther) ? 1 : 0)
                        .animation(.easeOut(duration: 0.15), value: hasMore)
                }
                .animation(.recording(reduceMotion: reduceMotion), value: records)
                .animation(.easeOut(duration: 0.2), value: hasOther)
            }
    }
}

// What the screens show of a recording. The page with the notes keeps the last
// state while it slides away, so it isn't always the recorder's.
struct RecordingFace {
    let model: PhoneModel
    let state: RecorderState

    // Also when it is over and being saved.
    var recording: ActiveRecording? {
        switch state {
        case let .recording(recording), let .saving(recording): recording
        case .idle, .starting: nil
        }
    }

    var pause: ActiveRecording.Pause? { recording?.pause }
    var isOn: Bool { isRunning && pause == nil }
    var isRunning: Bool {
        if case .recording = state { true } else { false }
    }

    var detail: String {
        switch state {
        case .idle: ""
        case .starting: "Starting…"
        case .saving: "Saving…"
        case .recording:
            switch pause {
            case .byUser: "Paused"
            case .interrupted: "The microphone is in use elsewhere"
            case nil: "Recording"
            }
        }
    }
}

// Record, and Stop in the very same place. Left of it how long it has been,
// right of it Pause.
struct RecordArea: View {
    let face: RecordingFace
    // The page itself has the time above its notes.
    var showsTime = true
    var open: (() -> Void)?
    // What fades away after Stop is still the recording's time.
    @State private var last = RecorderState.starting
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shown: RecordingFace { face.state == .idle ? RecordingFace(model: face.model, state: last) : face }

    var body: some View {
        let isIdle = face.state == .idle

        ZStack {
            HStack(spacing: 0) {
                time
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(isIdle || !showsTime ? 0 : 1)
                    .allowsHitTesting(showsTime && open != nil && !isIdle)
                    .accessibilityHidden(isIdle || !showsTime)
                Color.clear.frame(width: RecordCircle.side + 16, height: 1)
                pauseButton
                    .frame(maxWidth: .infinity)
                    .opacity(isIdle ? 0 : 1)
                    .allowsHitTesting(face.isRunning)
                    .accessibilityHidden(isIdle)
            }
            Button { press() } label: { RecordCircle(isStop: !isIdle) }
                .buttonStyle(PressedStyle())
                // Starting and saving take a moment. Greyed out, the button
                // would only flicker.
                .allowsHitTesting(isIdle || face.isRunning)
                .accessibilityLabel(isIdle ? "Start Recording" : "Stop")
                .accessibilityShowsLargeContentViewer {
                    Label(isIdle ? "Record" : "Stop", systemImage: isIdle ? "record.circle" : "stop.fill")
                }
        }
        .padding(.top, 18)
        .padding(.bottom, 14)
        .padding(.horizontal, 12)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .animation(.recording(reduceMotion: reduceMotion), value: isIdle)
        .animation(.recording(reduceMotion: reduceMotion), value: showsTime)
        .animation(.easeOut(duration: 0.2), value: face.pause)
        .onChange(of: face.state, initial: true) { _, state in
            if state != .idle { last = state }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recording")
    }

    private func press() {
        if face.state == .idle {
            face.model.recordTapped()
        } else {
            Task { await face.model.stopRecording() }
        }
    }

    private var time: some View {
        TimelineView(.periodic(from: shown.recording?.clock.timerStart ?? .now, by: 1)) { context in
            let elapsed = ElapsedTime.text(shown.recording?.clock.elapsed(at: context.date) ?? 0)
            Button { open?() } label: {
                HStack(spacing: 8) {
                    if shown.isOn {
                        Circle()
                            .fill(.red)
                            .frame(width: 9, height: 9)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        if let word {
                            word
                                .font(.subheadline)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        Text(elapsed)
                            .font(.headline)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    if open != nil {
                        Image(systemName: "chevron.up")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(shown.isOn ? .primary : .secondary)
                .padding(.leading, 10)
                .frame(minHeight: 60)
                .contentShape(.rect)
            }
            .buttonStyle(PressedStyle())
            .accessibilityLabel(shown.detail)
            .accessibilityValue(elapsed)
            .accessibilityHint(open == nil ? "" : "Opens your notes")
            .accessibilityIdentifier("elapsed")
            .accessibilityShowsLargeContentViewer { Text("\(shown.detail), \(elapsed)") }
        }
        // Beside the button there is no room for larger digits. They are on
        // the page.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    // Only when it isn't simply recording.
    private var word: Text? {
        switch shown.pause {
        case .byUser: Text("Paused")
        case .interrupted: Text("\(Text(Image(systemName: "exclamationmark.triangle.fill")).foregroundStyle(.orange)) Mic in Use")
        case nil: nil
        }
    }

    private var pauseButton: some View {
        let isPaused = shown.pause != nil
        let title = isPaused ? "Resume" : "Pause"
        // Not a triangle: a meeting plays its own sound with that one.
        let symbol = isPaused ? "record.circle" : "pause.fill"
        return Button {
            Task { isPaused ? await face.model.resumeRecording() : await face.model.pauseRecording() }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 21, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 56, height: 56)
                .background(.fill.tertiary, in: .circle)
                // Easy to hit, like Stop.
                .frame(width: RecordCircle.side, height: RecordCircle.side)
                .contentShape(.circle)
        }
        .buttonStyle(PressedStyle())
        .accessibilityLabel(title)
        .accessibilityShowsLargeContentViewer { Label(title, systemImage: symbol) }
    }
}

// The camera's, because everybody knows what that one does. Its red becomes a
// square while it runs, as there.
private struct RecordCircle: View {
    static let side: CGFloat = 72

    let isStop: Bool

    var body: some View {
        Circle()
            .strokeBorder(Color(.systemGray2), lineWidth: 3)
            .overlay {
                RoundedRectangle(cornerRadius: isStop ? 7 : 29, style: .continuous)
                    .fill(.red)
                    .frame(width: isStop ? 28 : 58, height: isStop ? 28 : 58)
            }
            .frame(width: Self.side, height: Self.side)
            .contentShape(.circle)
    }
}

// The time as large as it goes, and below it what the microphone hears.
struct RecordingStage: View {
    let face: RecordingFace
    @ScaledMetric(relativeTo: .largeTitle) private var digits = 72

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if face.pause == .interrupted {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } else if face.isOn {
                    Circle()
                        .fill(.red)
                        .frame(width: 9, height: 9)
                }
                Text(face.detail)
                    .foregroundStyle(face.pause == .interrupted ? .primary : .secondary)
                    .contentTransition(.opacity)
            }
            .font(.subheadline)
            TimelineView(.periodic(from: face.recording?.clock.timerStart ?? .now, by: 1)) { context in
                Text(ElapsedTime.text(face.recording?.clock.elapsed(at: context.date) ?? 0))
                    .font(.system(size: min(digits, 88), weight: .semibold).monospacedDigit())
                    .tracking(-3)
                    .foregroundStyle(face.isOn ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            LevelMeter(level: face.model.recorder.level, isOn: face.isOn)
                .padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .animation(.easeOut(duration: 0.2), value: face.pause)
        .accessibilityElement(children: .combine)
    }
}

// The last moments of sound, so it shows that the microphone hears something.
// When nothing is recorded it is a flat, grey line.
private struct LevelMeter: View {
    let level: @MainActor () async -> Float
    let isOn: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var levels = Self.silence

    private static let bars = 56
    private static let silence = Levels(values: .init(repeating: 0, count: bars))

    var body: some View {
        LevelBars(levels: levels)
            .fill(isOn ? AnyShapeStyle(.red) : AnyShapeStyle(.tertiary))
            .frame(width: CGFloat(Self.bars) * LevelBars.step - 3, height: 54)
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
// the page would be laid out again in every frame.
private struct LevelBars: Shape {
    var levels: Levels

    static let step: CGFloat = 6

    var animatableData: Levels {
        get { levels }
        set { levels = newValue }
    }

    nonisolated func path(in rect: CGRect) -> Path {
        var path = Path()
        for (index, level) in levels.values.enumerated() {
            let height = 3 + CGFloat(level) * (rect.height - 3)
            let bar = CGRect(x: CGFloat(index) * Self.step, y: rect.midY - height / 2, width: 3, height: height)
            path.addRoundedRect(in: bar, cornerSize: CGSize(width: 1.5, height: 1.5))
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
