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
    // Everything on the surface is a system control, symbol or style: the
    // view is forced dark, so .primary/.secondary and the system colours
    // resolve to their dark variants the way Dynamic Island content does.
    // The black surface itself is the one custom piece: it has to match the
    // camera hardware, and AppKit has no material or API for that.
    private let primaryText = HierarchicalShapeStyle.primary
    private let secondaryText = HierarchicalShapeStyle.secondary
    private let recordingColor = Color.red
    private let warningColor = Color.yellow
    private let actionColor = Color.accentColor
    private let successColor = Color.green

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
        // The panel is never key (it must not steal focus from the call), so
        // AppKit would draw every system control in its inactive, greyed-out
        // look. The overlay is always the active surface while it shows.
        .environment(\.controlActiveState, .key)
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
            ? .spring(duration: 0.35, bounce: 0)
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
            // Content never runs ahead of its container, but an empty black
            // shape reads as lag: a short head start for the shape is enough.
            .animation(.spring(duration: 0.25, bounce: 0).delay(growing ? 0.08 : 0)),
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
    // On a floating capsule, controls nest concentric with its curve: the
    // side inset matches the ~7 pt vertical inset of a 26 pt control.
    private var wingInset: CGFloat { geometry.floats ? 8 : 10 }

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
                // Dynamic Island proportions: who on the left, the answer on
                // the right. The Record button asks the question itself.
                HStack(spacing: 7) {
                    sourceIcon(candidate)
                    Text(Self.serviceName(candidate.appName))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(primaryText)
                        .lineLimit(1)
                        .fixedSize()
                }
                .help("Record this meeting?")
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Record this meeting? \(candidate.appName)")
            } right: {
                HStack(spacing: 6) {
                    iconButton("Not a Meeting", systemImage: "xmark", action: model.dismissPrompt)
                    MeetingActivityButton(
                        title: "Record",
                        systemImage: "record.circle",
                        action: .record,
                        fallback: model.recordPromptedMeeting
                    )
                    .modifier(SystemButtonStyle(prominent: true, tint: actionColor))
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .help("Record")
                }
            }

        case let .preparing(candidate):
            processingLayout(title: "Starting", detail: candidate.appName, progress: nil)

        case let .recording(session):
            wingLayout {
                    // The whole left wing tucks the controls away: the
                    // dot and timer stay visible beside the camera.
                    Button(action: model.collapseOrDismissNotch) {
                        HStack(spacing: 6) {
                            RecordingDot(color: recordingColor)
                            elapsedText(since: session.startedAt, font: .body.weight(.semibold))
                            if let warning = model.recordingWarning {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(warningColor)
                                    .help(warning)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Tuck recording controls")
                    .accessibilityLabel("Recording, \(session.candidate.appName). Tuck controls")
                } right: {
                    HStack(spacing: 5) {
                        sourceToggle(
                            "Microphone",
                            systemImage: model.microphoneIncluded ? "mic.fill" : "mic.slash.fill",
                            isIncluded: model.microphoneIncluded,
                            action: model.toggleMicrophoneIncluded
                        )
                        // Call audio stays in the menu bar menu; the island
                        // keeps the two controls a call actually needs.
                        stopButton
                    }
            }

        case .saving:
            processingLayout(title: "Saving", detail: model.capturingSourceName ?? "audio", progress: nil)

        case .analyzing:
            processingLayout(title: "Writing notes", detail: runningJobDetail ?? "", progress: nil)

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
                    Text("Notes saved")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(primaryText)
                        .lineLimit(1)
                }
                .help(record.title)
            } right: {
                HStack(spacing: 5) {
                    iconButton("Copy Transcript", systemImage: "doc.on.doc") { model.copyTranscript(record) }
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
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(primaryText)
                        // One short line that never pushes the panel wider;
                        // the full error is in the tooltip and the library.
                        Text(summary.detail)
                            .font(.subheadline)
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
        wingLayout {
            RecordingDot(color: recordingColor)
        } right: {
            if case let .recording(session) = model.phase {
                elapsedText(since: session.startedAt, font: .callout.weight(.semibold))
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
                .fill(.tertiary)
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

    // "Google Meet in Arc" → "Google Meet": the app icon beside it already
    // names the browser.
    nonisolated static func serviceName(_ appName: String) -> String {
        guard let range = appName.range(of: " in ", options: .backwards) else { return appName }
        return String(appName[..<range.lowerBound])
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

    nonisolated static func isAPIKeyProblem(_ message: String) -> Bool {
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

    // The meeting app's own icon, from Launch Services, the way system
    // notifications and Dynamic Island identify an app.
    @ViewBuilder
    private func sourceIcon(_ candidate: MeetingCandidate) -> some View {
        if let icon = Self.appIcon(for: candidate) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: control, height: control)
                .accessibilityHidden(true)
        } else {
            Image(systemName: candidate.trigger == .browser ? "globe" : "video.fill")
                .font(.callout)
                .foregroundStyle(actionColor)
                .frame(width: control, height: control)
                .accessibilityHidden(true)
        }
    }

    private static func appIcon(for candidate: MeetingCandidate) -> NSImage? {
        guard let bundleID = candidate.bundleIdentifier,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    // Processing states balance around the camera: progress and what is
    // happening on the left, the one detail worth a glance on the right.
    private func processingLayout(title: String, detail: String, progress: Double?) -> some View {
        wingLayout {
            HStack(spacing: 7) {
                // NSProgressIndicator ignores tint and is near-invisible on
                // black, so progress uses the system Gauge (which honours
                // tint) and the SF Symbol activity indicator.
                Group {
                    if let progress {
                        Gauge(value: progress) { EmptyView() }
                            .gaugeStyle(.accessoryCircularCapacity)
                            .tint(actionColor)
                            .scaleEffect(0.3)
                            .frame(width: 16, height: 16)
                    } else {
                        Image(systemName: "progress.indicator")
                            .foregroundStyle(actionColor)
                            .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !reduceMotion)
                    }
                }
                .accessibilityHidden(true)
                Text(title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(primaryText)
                    .lineLimit(1)
                    .fixedSize()
            }
        } right: {
            Text(detail)
                .font(.subheadline.weight(.medium).monospacedDigit())
                .foregroundStyle(secondaryText)
                .lineLimit(1)
                .contentTransition(.numericText())
        }
        .accessibilityElement(children: .combine)
    }

    // The system's own live timer text: it ticks without a timeline and
    // reads "1:09", matching the menu bar item and the Clock app.
    private func elapsedText(since start: Date, font: Font) -> some View {
        Text(start, style: .timer)
            .font(font.monospacedDigit())
            .foregroundStyle(primaryText)
    }

    // All controls are system buttons: bordered (Liquid Glass on macOS 26)
    // in small and mini sizes, with system press, focus and accessibility
    // behaviour, instead of hand-drawn capsules.
    private func primaryButton(
        _ label: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(label, systemImage: systemImage, action: action)
            .modifier(SystemButtonStyle(prominent: true, tint: actionColor))
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .help(label)
    }

    private func actionButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .modifier(SystemButtonStyle(prominent: false))
            .buttonBorderShape(.capsule)
            .controlSize(.small)
    }

    private func iconButton(
        _ label: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(label, systemImage: systemImage, action: action)
            .labelStyle(.iconOnly)
            .modifier(SystemButtonStyle(prominent: false))
            .buttonBorderShape(.circle)
            .controlSize(.small)
            .help(label)
    }

    // A real toggle in button style: on and off states, and the accessibility
    // value, come from the system.
    private func sourceToggle(
        _ label: String,
        systemImage: String,
        isIncluded: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Toggle(isOn: Binding(get: { isIncluded }, set: { _ in action() })) {
            Label(label, systemImage: systemImage)
                .contentTransition(.symbolEffect(.replace))
        }
        .toggleStyle(.button)
        .labelStyle(.iconOnly)
        .modifier(SystemButtonStyle(prominent: false))
        .buttonBorderShape(.circle)
        .controlSize(.small)
        .help(isIncluded ? "\(label) is recorded" : "\(label) is not recorded")
    }

    private var stopButton: some View {
        Button(action: model.stopRecording) {
            Image(systemName: "stop.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(recordingColor, in: Circle())
                .contentShape(Circle())
        }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop Recording")
            .controlSize(.small)
            .help("Stop recording")
    }
}

// Secondary actions are Liquid Glass buttons where the SDK and OS have them,
// the standard bordered style before that. The one primary action per state
// (Record, Stop, Retry) is a solid system-colour fill, the way Dynamic Island
// and Control Center draw theirs: in a panel that is never key, AppKit greys
// out prominent and tinted-glass styles, and making the panel key would take
// keyboard focus away from the call.
private struct SystemButtonStyle: ViewModifier {
    let prominent: Bool
    var tint: Color? = nil

    func body(content: Content) -> some View {
        if prominent {
            content
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .font(.callout.weight(.semibold))
                .padding(.horizontal, 10)
                .frame(minWidth: 26, minHeight: 26)
                .background(tint ?? .accentColor, in: Capsule())
                .contentShape(Capsule())
        } else if #available(macOS 26.0, *) {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

// The recording dot is an SF Symbol with the system's breathe effect, the
// idiom macOS and iOS use for live capture. Reduce Motion stills it.
private struct RecordingDot: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "circle.fill")
            .font(.system(size: 8))
            .foregroundStyle(color)
            .symbolEffect(.breathe.plain, options: .repeating, isActive: !reduceMotion)
            .frame(width: 12, height: 12)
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
