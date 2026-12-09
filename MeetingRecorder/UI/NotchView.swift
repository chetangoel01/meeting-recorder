import AppKit
import SwiftUI

struct NotchView: View {
    @ObservedObject var model: AppModel
    let geometry: NotchGeometry
    @ObservedObject var hover: NotchHoverState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Released, the shape springs back with a little life in it.
    @GestureState(resetTransaction: Transaction(animation: .spring(duration: 0.35, bounce: 0.2)))
    private var dragOffset: CGFloat = 0
    // The size the shape last settled at, to tell growing from shrinking.
    @State private var settledArea: CGFloat = 0
    @State private var hasTuckedOnce = false

    // Pure black, so the panel and the camera housing read as one surface
    // instead of the housing showing through as a darker blob.
    private let surface = Color.black
    // System colours in their dark variants and white hierarchy levels, the
    // way Dynamic Island is drawn, instead of hand-picked RGB values.
    private let elevated = Color.white.opacity(0.14)
    private let primaryText = Color.white
    private let secondaryText = Color.white.opacity(0.65)
    private let recordingColor = Color(nsColor: .systemRed)
    private let warningColor = Color(nsColor: .systemYellow)
    // Follows the accent colour chosen in System Settings, like Apple's apps.
    private let actionColor = Color.accentColor
    private let successColor = Color(nsColor: .systemGreen)

    // A recording tucks down to the dot and timer once it has settled, and
    // opens again while the pointer rests on it.
    // The first tuck waits until the recording has settled; after a peek
    // the space is given back quickly.
    private static let autoTuckDelay: Duration = .seconds(5)
    private static let peekTuckDelay: Duration = .milliseconds(1500)
    private static let hoverExpandDelay: Duration = .milliseconds(150)

    var body: some View {
        let target = targetSize
        let shape = surfaceShape(for: target)

        ZStack {
            Group {
                if model.notchCollapsed, !displayedPhase.isIdle {
                    collapsedContent
                } else {
                    content
                }
            }
            // Each state keeps its own size while it leaves, so outgoing
            // content fades in place instead of being squeezed by the morph.
            .frame(width: target.width, height: target.height - topInset)
            .padding(.top, topInset)
            .id(contentKey)
            .transition(contentTransition(growing: isGrowing(to: target)))
        }
        .frame(width: target.width, height: target.height)
        .background(shape.fill(surface))
        .clipShape(shape)
        .contentShape(shape)
        // Only the shape's own size springs. The placement below stays
        // outside the animation, so a change in the canvas's size (the first
        // layout after the panel comes on screen) can never slide the shape
        // in from the side.
        .animation(morphAnimation(to: target), value: target)
        .offset(y: dragOffset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: target) { _, newValue in
            settledArea = newValue.width * newValue.height
        }
        .onAppear { settledArea = target.width * target.height }
        // Haptics confirm what actually happened, not the button press.
        .onChange(of: model.phase.isRecording) { _, isRecording in
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            if isRecording { hasTuckedOnce = false }
        }
        .task(id: TuckState(
            recording: model.phase.isRecording,
            collapsed: model.notchCollapsed,
            hovering: hover.isHovering,
            warning: model.recordingWarning != nil
        )) { await tuckRecordingIfSettled() }
        .simultaneousGesture(dismissGesture)
        .preferredColorScheme(.dark)
        .accessibilityHint(model.phase.isIdle ? "" : "Drag upward to tuck into the notch")
    }

    // While the panel comes back on screen the shape is held at rest on the
    // housing for a frame, so it grows out of the camera instead of being
    // laid out at full size from wherever the canvas first was.
    private var displayedPhase: RecorderPhase {
        hover.holdsAtRest ? .idle : model.phase
    }

    private var targetSize: CGSize {
        NotchLayout.size(for: displayedPhase, collapsed: model.notchCollapsed, geometry: geometry)
    }

    // Growing gets a spring with a little overshoot, like Dynamic Island;
    // shrinking is quicker and settles without bounce, because exits should
    // get out of the way. Springs retarget from their current velocity, so
    // hovering in and out mid-morph never stutters.
    private func isGrowing(to target: CGSize) -> Bool {
        target.width * target.height >= settledArea
    }

    private func morphAnimation(to target: CGSize) -> Animation? {
        if settledArea == 0 { return nil }
        // Reduced motion is gentler, not absent.
        if reduceMotion { return .easeOut(duration: 0.15) }
        // Only a hint of overshoot: nothing the user flicked carries
        // momentum into these changes.
        return isGrowing(to: target)
            ? .spring(duration: 0.38, bounce: 0.1)
            : .spring(duration: 0.28, bounce: 0)
    }

    // Outgoing content leaves fast with a light blur that hides the overlap;
    // incoming content waits a beat for the shape, then settles in from just
    // below full size. Nothing scales from zero. Reduce Motion crossfades.
    private func contentTransition(growing: Bool) -> AnyTransition {
        if reduceMotion {
            return .opacity.animation(.easeOut(duration: 0.15))
        }
        return .asymmetric(
            insertion: .modifier(
                active: ContentEffect(opacity: 0, scale: 0.96, blur: 2),
                identity: ContentEffect(opacity: 1, scale: 1, blur: 0)
            )
            // Content never runs ahead of its container: when the shape
            // grows, it waits until the shape is most of the way there.
            .animation(.spring(duration: 0.25, bounce: 0).delay(growing ? 0.2 : 0)),
            removal: .modifier(
                active: ContentEffect(opacity: 0, scale: 0.98, blur: 2),
                identity: ContentEffect(opacity: 1, scale: 1, blur: 0)
            )
            .animation(.easeOut(duration: 0.12))
        )
    }

    // Which layout is on screen; a change swaps content with a transition.
    // Values that tick inside one layout (the timer, progress) are not part
    // of it, so they update in place.
    private var contentKey: String {
        let collapsed = model.notchCollapsed && !displayedPhase.isIdle
        switch displayedPhase {
        case .idle: return "idle"
        case let .prompt(candidate): return "prompt-\(candidate.id)"
        case .preparing: return "preparing"
        case .recording: return collapsed ? "recording-tucked" : "recording"
        case .saving: return collapsed ? "handle" : "saving"
        case .transcribing: return collapsed ? "handle" : "transcribing"
        case .analyzing: return collapsed ? "handle" : "analyzing"
        case let .completed(record): return "completed-\(record.id)"
        case .failed: return "failed"
        }
    }

    private var topInset: CGFloat {
        NotchLayout.topInset(for: displayedPhase, geometry: geometry)
    }

    // On the camera-pill Macs and on screens without a housing every state
    // is a floating capsule; only a classic notch hangs from the top edge.
    // The radii and inset animate, so the shape morphs between forms.
    private func surfaceShape(for target: CGSize) -> NotchShape {
        if geometry.floats {
            let height = target.height - topInset
            return NotchShape(topInset: topInset, topRadius: height / 2, bottomRadius: height / 2)
        }
        return NotchShape(topInset: 0, topRadius: 0, bottomRadius: cornerRadius)
    }

    // Controls shrink to fit inside a menu bar.
    private var control: CGFloat { geometry.inlineBar ? 20 : 26 }

    // Content keeps clear of a capsule's rounded ends.
    private var wingInset: CGFloat { geometry.floats ? 14 : 10 }

    private var cornerRadius: CGFloat {
        if displayedPhase.isIdle { return 10 }
        // Concentric with the 26 pt controls inset 7 pt from the edge.
        return model.notchCollapsed ? 12 : 20
    }

    @ViewBuilder
    private var content: some View {
        switch displayedPhase {
        case .idle:
            EmptyView()

        case let .prompt(candidate):
            wingLayout {
                HStack(spacing: 8) {
                    sourceIcon(candidate)
                    TextStack(oneLine: geometry.inlineBar) {
                        Text("Record this meeting?")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(primaryText)
                        Text(candidate.appName)
                            .font(.system(size: 11))
                            .foregroundStyle(secondaryText)
                            .lineLimit(1)
                    }
                }
            } right: {
                HStack(spacing: 6) {
                    actionButton("Not a meeting", action: model.dismissPrompt)
                    primaryButton(
                        "Record",
                        systemImage: "record.circle",
                        action: model.recordPromptedMeeting
                    )
                }
            }

        case let .preparing(candidate):
            processingLayout(title: "Starting", detail: candidate.appName, progress: nil)

        case let .recording(session):
            TimelineView(.periodic(from: .now, by: 1)) { context in
                wingLayout {
                    // The whole left wing tucks the controls away: the
                    // dot and timer stay visible beside the camera.
                    Button(action: model.collapseOrDismissNotch) {
                        HStack(spacing: 6) {
                            RecordingDot(color: recordingColor, size: 8, hitSize: 12, level: model.microphoneLevel)
                            TextStack(oneLine: geometry.inlineBar) {
                                elapsedText(since: session.startedAt, at: context.date, size: 13)
                                if let warning = model.recordingWarning {
                                    Text(warning)
                                        .font(.system(size: 11))
                                        .foregroundStyle(warningColor)
                                        .lineLimit(1)
                                } else {
                                    Text(session.candidate.appName)
                                        .font(.system(size: 11))
                                        .foregroundStyle(secondaryText)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .help("Tuck recording controls")
                    .accessibilityLabel("Recording, \(session.candidate.appName). Tuck controls")
                } right: {
                    HStack(spacing: 5) {
                        sourceToggle(
                            label: model.microphoneIncluded
                                ? "Exclude microphone from recording"
                                : "Include microphone in recording",
                            systemImage: model.microphoneIncluded ? "mic.fill" : "mic.slash.fill",
                            isIncluded: model.microphoneIncluded,
                            action: model.toggleMicrophoneIncluded
                        )
                        sourceToggle(
                            label: model.systemAudioIncluded
                                ? "Exclude call audio from recording"
                                : "Include call audio in recording",
                            systemImage: model.systemAudioIncluded
                                ? "speaker.wave.2.fill"
                                : "speaker.slash.fill",
                            isIncluded: model.systemAudioIncluded,
                            action: model.toggleSystemAudioIncluded
                        )
                        stopButton
                    }
                }
            }

        case .saving:
            processingLayout(title: "Saving", detail: model.capturingSourceName ?? "audio", progress: nil)

        case .analyzing:
            processingLayout(title: "Writing notes", detail: runningJobDetail ?? "summary", progress: nil)

        case let .transcribing(progress):
            processingLayout(
                title: "Transcribing",
                detail: "\(Int(progress * 100))%",
                progress: progress
            )

        case let .completed(record):
            wingLayout {
                HStack(spacing: 7) {
                    SavedCheck(color: successColor)
                    TextStack(oneLine: geometry.inlineBar) {
                        Text("Transcript saved")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(primaryText)
                        Text(record.title)
                            .font(.system(size: 11))
                            .foregroundStyle(secondaryText)
                            .lineLimit(1)
                    }
                }
            } right: {
                HStack(spacing: 5) {
                    actionButton("Copy") { model.copyTranscript(record) }
                    iconButton("Dismiss", systemImage: "xmark", action: model.dismissStatus)
                }
            }

        case let .failed(message, audioURL):
            wingLayout {
                HStack(spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(warningColor)
                    let summary = Self.failureSummary(message)
                    TextStack(oneLine: geometry.inlineBar) {
                        Text(summary.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(primaryText)
                        // One short line that never pushes the panel wider;
                        // the full error is in the tooltip and the library.
                        Text(summary.detail)
                            .font(.system(size: 11))
                            .foregroundStyle(secondaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .help(message)
            } right: {
                HStack(spacing: 5) {
                    if Self.isAPIKeyProblem(message) {
                        primaryButton("Settings", systemImage: "key.fill") {
                            model.openSettings()
                        }
                    } else if audioURL != nil {
                        primaryButton(
                            "Retry",
                            systemImage: "arrow.clockwise",
                            action: model.retryTranscription
                        )
                    }
                    if let audioURL {
                        iconButton("Show audio", systemImage: "waveform") {
                            model.revealAudio(audioURL)
                        }
                    }
                    iconButton("Dismiss", systemImage: "xmark", action: model.dismissStatus)
                }
            }
        }
    }

    @ViewBuilder
    private var collapsedContent: some View {
        if model.phase.isRecording {
            compactRecordingContent
        } else {
            collapsedHandle
        }
    }

    // The tucked recording keeps only proof of capture beside the camera:
    // a live dot on one side and the elapsed time on the other. Hovering
    // or clicking brings back mic, call audio and stop.
    private var compactRecordingContent: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            wingLayout {
                RecordingDot(color: recordingColor, size: 8, level: model.microphoneLevel)
            } right: {
                if case let .recording(session) = model.phase {
                    elapsedText(since: session.startedAt, at: context.date, size: 12)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: model.expandNotch)
        .help("Show recording controls")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Recording. Show controls")
        .accessibilityAddTraits(.isButton)
    }

    private var collapsedHandle: some View {
        VStack(spacing: 0) {
            Spacer()
            Capsule()
                .fill(actionColor)
                .frame(width: 34, height: 3)
                .padding(.bottom, 2)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: model.expandNotch)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Show Meeting Recorder")
        .accessibilityAddTraits(.isButton)
    }

    private struct TuckState: Equatable {
        var recording: Bool
        var collapsed: Bool
        var hovering: Bool
        var warning: Bool
    }

    private func tuckRecordingIfSettled() async {
        guard model.phase.isRecording else { return }
        if model.notchCollapsed {
            guard hover.isHovering else { return }
            try? await Task.sleep(for: Self.hoverExpandDelay)
            guard !Task.isCancelled, hover.isHovering else { return }
            model.expandNotch()
        } else {
            // A warning stays open until it is read and the pointer leaves.
            guard !hover.isHovering, model.recordingWarning == nil else { return }
            try? await Task.sleep(for: hasTuckedOnce ? Self.peekTuckDelay : Self.autoTuckDelay)
            guard !Task.isCancelled, model.phase.isRecording, !model.notchCollapsed else { return }
            hasTuckedOnce = true
            model.collapseOrDismissNotch()
        }
    }

    private var runningJobDetail: String? {
        model.processingQueue.running?.title
    }

    // Raw errors are long and technical; the notch has room for a few words.
    nonisolated static func failureSummary(_ message: String) -> (title: String, detail: String) {
        let lowered = message.lowercased()
        if lowered.contains("401") || lowered.contains("unauthorized") {
            return ("API key rejected", "Update it in Settings")
        }
        if lowered.contains("api key") {
            return ("No API key", "Add one in Settings")
        }
        let firstSentence = message
            .split(whereSeparator: { ".\n".contains($0) })
            .first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? message
        return ("Needs attention", firstSentence)
    }

    private static func isAPIKeyProblem(_ message: String) -> Bool {
        let lowered = message.lowercased()
        return lowered.contains("api key") || lowered.contains("401")
    }

    // The shape follows the pointer one to one upward and resists downward,
    // and a quick flick tucks it even before the distance threshold.
    private var dismissGesture: some Gesture {
        DragGesture(minimumDistance: 6)
            .updating($dragOffset) { value, offset, _ in
                let height = value.translation.height
                guard abs(height) > abs(value.translation.width) else { return }
                offset = height < 0 ? height : min(8, height * 0.2)
            }
            .onEnded { value in
                guard abs(value.translation.height) > abs(value.translation.width) else { return }
                let flicked = value.velocity.height < -150
                if value.translation.height < -16 || flicked {
                    model.collapseOrDismissNotch()
                }
            }
    }

    private func wingLayout<Left: View, Right: View>(
        @ViewBuilder left: () -> Left,
        @ViewBuilder right: () -> Right
    ) -> some View {
        HStack(spacing: 0) {
            left()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, wingInset)

            Color.clear
                .frame(width: geometry.centerGap(for: displayedPhase))
                .accessibilityHidden(true)

            right()
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, wingInset)
        }
    }

    private func sourceIcon(_ candidate: MeetingCandidate) -> some View {
        Image(systemName: candidate.trigger == .browser ? "globe" : "video.fill")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(actionColor)
            .frame(width: control, height: control)
            .background(elevated, in: Circle())
            .accessibilityHidden(true)
    }

    // Processing states balance around the camera: progress and what is
    // happening on the left, the one detail worth a glance on the right.
    private func processingLayout(title: String, detail: String, progress: Double?) -> some View {
        wingLayout {
            HStack(spacing: 7) {
                ProgressRing(progress: progress, color: actionColor, track: elevated)
                    .frame(width: 13, height: 13)
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(primaryText)
                    .lineLimit(1)
            }
        } right: {
            Text(detail)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(secondaryText)
                .lineLimit(1)
                .contentTransition(.numericText())
        }
        .accessibilityElement(children: .combine)
    }

    private func elapsedText(since start: Date, at date: Date, size: CGFloat) -> some View {
        let seconds = max(0, Int(date.timeIntervalSince(start)))
        // System font with tabular digits that change in place, the way the
        // Clock and Dynamic Island timers do: a roll every second is noise.
        return Text(Self.elapsedString(TimeInterval(seconds)))
            .font(.system(size: size, weight: .semibold).monospacedDigit())
            .foregroundStyle(primaryText)
            .contentTransition(.identity)
    }

    private func primaryButton(
        _ label: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(label, systemImage: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(primaryText)
                .padding(.horizontal, 9)
                .frame(height: control)
                .background(actionColor, in: Capsule())
        }
        .buttonStyle(PressableButtonStyle())
        .help(label)
        .accessibilityLabel(label)
    }

    private func actionButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(primaryText)
                .padding(.horizontal, 8)
                .frame(height: control)
                .background(elevated, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PressableButtonStyle())
    }

    private func iconButton(
        _ label: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(primaryText)
                .frame(width: control, height: control)
                .background(elevated, in: Circle())
        }
        .buttonStyle(PressableButtonStyle())
        .help(label)
        .accessibilityLabel(label)
    }

    private func sourceToggle(
        label: String,
        systemImage: String,
        isIncluded: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isIncluded ? primaryText : secondaryText)
                .contentTransition(.symbolEffect(.replace))
                .animation(.snappy(duration: 0.2), value: isIncluded)
                .frame(width: control, height: control)
                .background(elevated, in: Circle())
                .overlay {
                    if !isIncluded {
                        Circle().stroke(Color.white.opacity(0.08), lineWidth: 1)
                    }
                }
        }
        .buttonStyle(PressableButtonStyle())
        .help(label)
        .accessibilityLabel(label)
    }

    private var stopButton: some View {
        Button(action: model.stopRecording) {
            Image(systemName: "stop.fill")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(primaryText)
                .frame(width: control, height: control)
                .background(recordingColor, in: Circle())
        }
        .buttonStyle(PressableButtonStyle())
        .help("Stop recording")
        .accessibilityLabel("Stop recording")
    }

    private static func elapsedString(_ duration: TimeInterval) -> String {
        let seconds = max(0, Int(duration))
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let remainingSeconds = seconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainingSeconds)
        }
        return String(format: "%02d:%02d", minutes, remainingSeconds)
    }
}

// The recording dot swells slightly with the microphone level, so the notch
// shows that audio is coming in. It is solid otherwise: slow looping pulses
// and glows are not a native idiom.
private struct RecordingDot: View {
    let color: Color
    let size: CGFloat
    var hitSize: CGFloat = 26
    var level: @MainActor () -> Float = { 0 }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion)) { _ in
            let swell = reduceMotion ? 0 : Self.normalized(level())
            Circle()
                .fill(color)
                .frame(width: size, height: size)
                .scaleEffect((appeared || reduceMotion ? 1 : 0.8) * (1 + 0.15 * swell))
                .opacity(appeared || reduceMotion ? 1 : 0)
                .animation(.spring(duration: 0.15, bounce: 0), value: swell)
        }
        .frame(width: hitSize, height: hitSize)
        .onAppear {
            withAnimation(.spring(duration: 0.3, bounce: 0.15)) {
                appeared = true
            }
        }
        .accessibilityHidden(true)
    }

    // Speech RMS spans roughly −50 to −10 dBFS; quantised so the spring
    // only retargets on visible changes.
    private static func normalized(_ rms: Float) -> CGFloat {
        let decibels = 20 * log10(max(rms, 0.000_01))
        let value = min(1, max(0, (decibels + 50) / 40))
        return (CGFloat(value) * 10).rounded() / 10
    }
}

// A thin ring that fills with progress, or spins as an open arc while the
// amount of work is unknown. Drawn by hand because the system spinner
// ignores tint and is nearly invisible on black.
private struct ProgressRing: View {
    let progress: Double?
    let color: Color
    let track: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spinning = false

    var body: some View {
        ZStack {
            Circle().stroke(track, lineWidth: 2)
            Circle()
                .trim(from: 0, to: progress.map { max(0.04, min(1, $0)) } ?? 0.28)
                .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .rotationEffect(.degrees(progress == nil && spinning ? 360 : 0))
                .animation(.easeOut(duration: 0.3), value: progress)
        }
        .onAppear {
            guard progress == nil, !reduceMotion else { return }
            withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) {
                spinning = true
            }
        }
        .accessibilityHidden(true)
    }
}

// The surface: square top corners joined to the screen edge, continuous
// rounded bottom corners. With a top inset and matching radii it becomes a
// floating capsule; the radii animate, so the two forms morph into each other.
struct NotchShape: Shape {
    var topInset: CGFloat
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(topInset, AnimatablePair(topRadius, bottomRadius)) }
        set {
            topInset = newValue.first
            topRadius = newValue.second.first
            bottomRadius = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        var body = rect
        body.origin.y += topInset
        body.size.height = max(0, body.height - topInset)
        let limit = min(body.width, body.height) / 2
        return UnevenRoundedRectangle(
            topLeadingRadius: min(topRadius, limit),
            bottomLeadingRadius: min(bottomRadius, limit),
            bottomTrailingRadius: min(bottomRadius, limit),
            topTrailingRadius: min(topRadius, limit),
            style: .continuous
        )
        .path(in: body)
    }
}

private struct ContentEffect: ViewModifier {
    let opacity: Double
    let scale: CGFloat
    let blur: CGFloat

    func body(content: Content) -> some View {
        content
            .opacity(opacity)
            .scaleEffect(scale, anchor: .top)
            .blur(radius: blur)
    }
}

// Press feedback: a quick, slight shrink while held, released with a spring.
private struct PressableButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .brightness(configuration.isPressed ? -0.06 : 0)
            .animation(
                configuration.isPressed
                    ? .easeOut(duration: 0.1)
                    : .spring(duration: 0.2, bounce: 0),
                value: configuration.isPressed
            )
    }
}

// The saved check gives one small bounce when it arrives.
private struct SavedCheck: View {
    let color: Color
    @State private var arrived = 0

    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(color)
            .symbolEffect(.bounce, value: arrived)
            .onAppear { arrived += 1 }
            .accessibilityHidden(true)
    }
}

// Title and detail stacked in two lines, or side by side when the capsule
// has to fit inside the menu bar.
private struct TextStack<Content: View>: View {
    let oneLine: Bool
    let content: Content

    init(oneLine: Bool, @ViewBuilder content: () -> Content) {
        self.oneLine = oneLine
        self.content = content()
    }

    var body: some View {
        if oneLine {
            HStack(alignment: .firstTextBaseline, spacing: 6) { content }
        } else {
            VStack(alignment: .leading, spacing: 0) { content }
        }
    }
}
