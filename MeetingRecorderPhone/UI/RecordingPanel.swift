import SwiftUI

extension View {
    // The running recording, at the bottom of a screen. Every screen of the
    // stack adds it itself: around the whole stack it would cover their bars.
    func recordingPanel(of model: PhoneModel, opensNotes: Bool = true) -> some View {
        modifier(RecordingPanelBar(model: model, opensNotes: opensNotes, search: nil))
    }

    // On the list, the red button and search are there until something is
    // recorded. The search field takes their place while someone searches.
    func recordingPanel(of model: PhoneModel, search: ListSearch) -> some View {
        modifier(RecordingPanelBar(model: model, opensNotes: true, search: search))
    }
}

struct ListSearch {
    @Binding var text: String
    @Binding var isOpen: Bool

    func close(reduceMotion: Bool) {
        // Not animated: the rows it left out are just there again.
        text = ""
        withAnimation(.recording(reduceMotion: reduceMotion)) { isOpen = false }
    }
}

extension Animation {
    // For what a recording moves. No bounce, because nothing was thrown.
    static func recording(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.2) : .smooth(duration: 0.35)
    }
}

// The panel is there a little longer than the recording, until it has gone
// back into the red button. The real button waits for that.
private struct RecordingPanelBar: ViewModifier {
    let model: PhoneModel
    let opensNotes: Bool
    let search: ListSearch?
    // Nil until something changes on this screen.
    @State private var changed: RecorderState?
    @State private var opened: Bool?
    // Started from outside the app, while someone searched here.
    @State private var replacesSearch = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Read here and not in an initializer, or the screen around it would be
    // drawn again with every change.
    private var shown: RecorderState { changed ?? model.recorderState }
    private var isOpen: Bool { opened ?? (shown != .idle) }
    // Whether the panel grows out of the button. It fades in otherwise.
    private var grows: Bool { search != nil && !reduceMotion && !replacesSearch }

    func body(content: Content) -> some View {
        let isSearching = search?.isOpen == true

        content
            .safeAreaBar(edge: .bottom) {
                if shown != .idle || search != nil {
                    ZStack(alignment: .bottom) {
                        if let search {
                            // Always there. A field that is taken away takes
                            // its keyboard with it in one frame.
                            SearchBar(search: search, isOpen: isSearching)
                                .modifier(Fade(amount: isOpen ? 0 : 1))
                                .allowsHitTesting(shown == .idle)
                                .accessibilityHidden(shown != .idle)
                            if !isSearching {
                                startButton
                                    .transition(.opacity)
                            }
                        }
                        if shown != .idle { panel }
                    }
                }
            }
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
                    if shown == .idle { replacesSearch = isSearching }
                    changed = state
                    return
                }
                replacesSearch = false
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

    private var startButton: some View {
        Button(action: model.recordTapped) {
            RecordCircle()
                .frame(width: RecordCircle.side, height: RecordCircle.side)
                .background { RecordCircle.glass }
                .contentShape(.circle)
        }
        .buttonStyle(PressedStyle())
        .accessibilityLabel("Start Recording")
        .accessibilityShowsLargeContentViewer { Label("Record", systemImage: "record.circle") }
        // The panel looks the same from its first moment on.
        .opacity(shown == .idle || (reduceMotion && !isOpen) ? 1 : 0)
        .offset(y: RecordCircle.drop)
        .padding(.bottom, 4)
        .allowsHitTesting(shown == .idle)
        .accessibilityHidden(shown != .idle)
    }

    private var panel: some View {
        RecordingPanel(
            model: model,
            state: shown,
            opensNotes: opensNotes,
            isRedButton: !isOpen && grows
        )
        .opacity(isOpen || grows ? 1 : 0)
        .onAppear { withAnimation(.recording(reduceMotion: reduceMotion)) { opened = true } }
    }
}

// Works its opacity out in every frame. Handed over to Core Animation, the
// field's glass and the red button's mixed up which one comes and which goes.
private struct Fade: ViewModifier, Animatable {
    nonisolated var amount: Double

    nonisolated var animatableData: Double {
        get { amount }
        set { amount = newValue }
    }

    func body(content: Content) -> some View {
        content.opacity(amount)
    }
}

// Ours and not the system's field: that one needs a bar of its own at the
// bottom, or it moves up under the title while it isn't used. Closed, it is the
// round search button.
private struct SearchBar: View {
    let search: ListSearch
    let isOpen: Bool
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .leading) {
            Group {
                if reduceMotion {
                    FieldGlass(width: 0).modifier(Fade(amount: isOpen ? 0 : 1))
                    FieldGlass(width: 1).modifier(Fade(amount: isOpen ? 1 : 0))
                } else {
                    FieldGlass(width: isOpen ? 1 : 0)
                }
            }
            .padding(.trailing, 58)
            // One flat piece, apart from the glass that grows, and never quite
            // gone. Or the text and the button slide in from the side when
            // the field closes, or opens again soon after.
            fieldAndClose
                .compositingGroup()
                .modifier(Fade(amount: isOpen ? 1 : 0.002))
                .allowsHitTesting(isOpen)
                .accessibilityHidden(!isOpen)
            magnifier
        }
        .frame(height: 48)
        // As high as the red button's bar, so the list stays where it is.
        .frame(minHeight: RecordCircle.side)
        .padding(.horizontal, 20)
        .offset(y: RecordCircle.drop)
        .padding(.bottom, 4)
        // The keyboard comes and goes with the field, and carries the bar.
        .onChange(of: isOpen) { isFocused = isOpen }
    }

    private var fieldAndClose: some View {
        HStack(spacing: 10) {
            field
            GlassButton(title: "Close", symbol: "xmark") {
                search.close(reduceMotion: reduceMotion)
            }
        }
    }

    private var field: some View {
        TextField("Search", text: search.$text)
            .focused($isFocused)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .accessibilityAddTraits(.isSearchField)
            .accessibilityIdentifier("searchField")
            .padding(.leading, 48)
            .padding(.trailing, 16)
            .frame(minHeight: 48)
            .contentShape(.rect)
            .onTapGesture { isFocused = true }
    }

    private var magnifier: some View {
        Button { isOpen ? isFocused = true : open() } label: {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(isOpen ? .secondary : .primary)
                .scaleEffect(isOpen && !reduceMotion ? 0.85 : 1)
                .frame(width: 48, height: 48)
                .contentShape(.circle)
        }
        .buttonStyle(PressedStyle())
        .accessibilityLabel("Search")
        .accessibilityShowsLargeContentViewer { Label("Search", systemImage: "magnifyingglass") }
        .accessibilityHidden(isOpen)
    }

    private func open() {
        withAnimation(.recording(reduceMotion: reduceMotion)) { search.isOpen = true }
    }
}

// Round behind the symbol, and as wide as the field while it's open. Its size
// is worked out in every frame, so it keeps up with what fades above it.
private struct FieldGlass: View, Animatable {
    // From the round button, 0, to the whole field, 1.
    nonisolated var width: Double

    nonisolated var animatableData: Double {
        get { width }
        set { width = newValue }
    }

    var body: some View {
        GeometryReader { field in
            Color.clear
                .glassEffect(.regular, in: .rect(cornerRadius: 24))
                .frame(width: size(field.size.width), height: size(field.size.height))
                .frame(maxHeight: .infinity)
        }
    }

    private func size(_ whole: CGFloat) -> CGFloat { 48 + (whole - 48) * width }
}

private struct GlassButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .medium))
                .frame(width: 48, height: 48)
                .glassEffect(.regular.interactive(), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityShowsLargeContentViewer { Label(title, systemImage: symbol) }
    }
}

// The red button: the camera's, because everybody knows what that one does.
private struct RecordCircle: View {
    static let side: CGFloat = 76
    // A little lower than the panel, so it covers less of the list.
    static let drop: CGFloat = 6

    // Behind the red, because on glass red turns pink in the dark.
    static var glass: some View {
        Color.clear.glassEffect(.regular, in: .rect(cornerRadius: side / 2))
    }

    var body: some View {
        // The panel's glass is the same shape, only wider.
        let shape = RoundedRectangle(cornerRadius: Self.side / 2)
        shape.strokeBorder(.red, lineWidth: 3)
            .overlay { shape.inset(by: 7).fill(.red) }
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
        .background(alignment: .bottom) {
            RecordCircle()
                .opacity(isRedButton ? 1 : 0)
                .background { RecordCircle.glass }
                // The button is a little higher than most panels.
                .frame(
                    maxWidth: isRedButton ? RecordCircle.side : .infinity,
                    minHeight: isRedButton ? RecordCircle.side : 0,
                    maxHeight: isRedButton ? RecordCircle.side : .infinity
                )
                .offset(y: isRedButton ? RecordCircle.drop : 0)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recording")
    }

    private var recording: ActiveRecording? { state.shownRecording }
    private var pause: ActiveRecording.Pause? { recording?.pause }
    private var isRunning: Bool { state.isRunning }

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

private extension RecorderState {
    // Also when it is over and being saved.
    var shownRecording: ActiveRecording? {
        switch self {
        case let .recording(recording), let .saving(recording): recording
        case .idle, .starting: nil
        }
    }

    var isRunning: Bool {
        if case .recording = self { true } else { false }
    }
}

// Below the page with the notes: the same recording with room for words. The
// keyboard takes that room, and the buttons move beside the time.
struct RecordingDrawer: View {
    let model: PhoneModel
    let isCompact: Bool
    // The page slides away with what it showed last.
    @State private var last = RecorderState.starting
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var state: RecorderState { model.recorderState == .idle ? last : model.recorderState }
    private var recording: ActiveRecording? { state.shownRecording }
    private var isOn: Bool { state.isRunning && recording?.pause == nil }

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 14) {
                time
                Spacer(minLength: 0)
                LevelMeter(level: model.recorder.level, isOn: isOn, bars: 24)
                    .frame(width: isCompact ? 74.5 : 129.5, alignment: .trailing)
                    .clipped()
                if isCompact {
                    HStack(spacing: 10) {
                        RoundButton(title: pauseTitle, symbol: pauseSymbol, action: pauseOrResume)
                            .buttonStyle(.bordered)
                            .tint(.primary)
                        RoundButton(title: "Stop", symbol: "stop.fill", action: model.stopRecording)
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                    }
                    .transition(.opacity)
                }
            }
            if !isCompact {
                HStack(spacing: 10) {
                    Button { Task { await pauseOrResume() } } label: {
                        Label(pauseTitle, systemImage: pauseSymbol)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(PillStyle(kind: .quiet, fillsWidth: true))
                    Button { Task { await model.stopRecording() } } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .buttonStyle(PillStyle(kind: .stop, fillsWidth: true))
                }
                .transition(.opacity)
            }
        }
        // Starting and saving take a moment. Greyed out, the buttons would
        // only flicker.
        .allowsHitTesting(state.isRunning)
        .animation(.smooth(duration: 0.25), value: recording?.pause)
        .animation(.recording(reduceMotion: reduceMotion), value: isCompact)
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, isCompact ? 12 : 8)
        .background {
            RaisedSurface(outline: .rect(topLeadingRadius: 28, topTrailingRadius: 28, style: .continuous))
                // Its lower edge is never seen, also not above the keyboard.
                .padding(.horizontal, -1)
                .padding(.bottom, -2)
                .ignoresSafeArea(edges: .bottom)
        }
        .onChange(of: model.recorderState, initial: true) { _, state in
            if state != .idle { last = state }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recording")
    }

    private var time: some View {
        TimelineView(.periodic(from: recording?.clock.timerStart ?? .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: 2) {
                Text(ElapsedTime.text(recording?.clock.elapsed(at: context.date) ?? 0))
                    .font(.largeTitle.bold().monospacedDigit())
                    .tracking(-0.9)
                    .foregroundStyle(isOn ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if recording?.pause == .interrupted {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                    }
                    Text(detail)
                        .foregroundStyle(recording?.pause == .interrupted ? .primary : .secondary)
                        .lineLimit(2)
                        .contentTransition(.opacity)
                }
                .font(.subheadline)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        switch state {
        case .idle: ""
        case .starting: "Starting…"
        case .saving: "Saving…"
        case let .recording(recording):
            switch recording.pause {
            case .byUser: "Paused"
            case .interrupted: "The microphone is in use elsewhere"
            case nil: "Recording"
            }
        }
    }

    private var pauseTitle: String { recording?.pause == nil ? "Pause" : "Resume" }
    private var pauseSymbol: String { recording?.pause == nil ? "pause.fill" : "record.circle" }

    private func pauseOrResume() async {
        recording?.pause == nil ? await model.pauseRecording() : await model.resumeRecording()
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
    var bars = 14
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .title2) private var unit = 1
    @State private var levels = Self.silence

    private static let silence = Levels(values: .init(repeating: 0, count: 24))

    // Beside large digits there is only room for the latest half.
    private var count: Int { typeSize.isAccessibilitySize ? 7 : bars }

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
