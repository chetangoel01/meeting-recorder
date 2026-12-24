import AppKit
import SwiftUI

// The overlay beside the camera. It shows what is going on live: a meeting to
// answer for, a running recording, and what stands in its way. Progress and
// results are in the menu bar, notifications and the library.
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
    // The time has hours in it, so the shape gives it more room.
    @State private var isPastFirstHour = false
    // The pointer has been on the overlay since something went missing.
    @State private var hasSeenProblem = false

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
                if isTucked {
                    tuckedContent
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
        .onChange(of: model.sides) { before, sides in
            if sides.hasNewProblem(since: before) { hasSeenProblem = false }
        }
        .onChange(of: hover.isHovering) { _, isHovering in
            if isHovering { hasSeenProblem = true }
        }
        .task(id: moment?.startedAt) { await watchForFirstHour() }
        .task(id: TuckState(
            canTuck: moment?.canTuck == true,
            tucked: model.notchCollapsed,
            hovering: hover.isHovering,
            unseenProblem: hasUnseenProblem
        )) { await tuckRecordingIfSettled() }
        .simultaneousGesture(dismissGesture)
        .preferredColorScheme(.dark)
        // The panel is never key (it must not steal focus from the call), so
        // AppKit would draw every system control in its inactive, greyed-out
        // look. The overlay is always the active surface while it shows.
        .environment(\.controlActiveState, .key)
    }

    // While the panel comes back on screen the shape is held at rest on the
    // housing for a frame, so it grows out of the camera instead of being
    // laid out at full size from wherever the canvas first was.
    private var moment: LiveMoment? {
        hover.holdsAtRest ? nil : model.liveMoment
    }

    private var isTucked: Bool {
        model.notchCollapsed && moment?.canTuck == true
    }

    private var hasUnseenProblem: Bool {
        model.sides.hasProblem && !hasSeenProblem
    }

    private var targetSize: CGSize {
        NotchLayout.size(
            for: moment,
            tucked: model.notchCollapsed,
            geometry: geometry,
            pastFirstHour: isPastFirstHour
        )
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
    // What changes inside one layout (the timer, the microphone) isn't part
    // of it, so it updates in place.
    private var contentKey: String {
        switch moment {
        case nil: "rest"
        case let .question(candidate): "question-\(candidate.id)"
        case .starting: "starting"
        case .recording: isTucked ? "recording-tucked" : "recording"
        case .callEnded: "call-ended"
        case .saving: "saving"
        case .saved: "saved"
        case .cannotRecord: "cannot-record"
        }
    }

    private var topInset: CGFloat {
        NotchLayout.topInset(for: moment, geometry: geometry)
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
        if moment == nil { return 10 }
        // Concentric with the 26 pt controls inset 7 pt from the edge.
        return isTucked ? 12 : 20
    }

    @ViewBuilder
    private var content: some View {
        switch moment {
        case nil:
            EmptyView()

        case let .question(candidate):
            wingLayout {
                // Who or what on the left, the answer on the right. The
                // Record button asks the question itself. The app's icon
                // says where the call is, so the name gets both lines.
                HStack(spacing: 7) {
                    sourceIcon(candidate)
                    Text(candidate.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(primaryText)
                        .lineLimit(geometry.inlineBar ? 1 : 2)
                        .multilineTextAlignment(.leading)
                }
                .help(candidate.name)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Record this meeting? \(candidate.name)")
            } right: {
                HStack(spacing: 6) {
                    iconButton("Don’t Record", systemImage: "xmark", action: model.dismissPrompt)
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
                .fixedSize()
            }

        case let .starting(candidate):
            workingLayout(title: "Starting", detail: candidate.name)

        case let .recording(session, sides):
            wingLayout {
                // The whole left wing tucks the controls away: the dot and
                // timer stay visible beside the camera.
                Button(action: model.collapseOrDismissNotch) {
                    HStack(spacing: 6) {
                        RecordingDot(color: recordingColor)
                        elapsedText(since: session.startedAt, font: .body.weight(.semibold))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Hide Controls")
                .accessibilityLabel("Recording, \(session.name). Hide controls")
            } right: {
                HStack(spacing: 5) {
                    // Switching off call audio stays in the menu and in the
                    // Live Activity, which has the room. Beside the camera are
                    // the two controls a call actually needs, and what's wrong.
                    if sides.callAudio.hasProblem {
                        callAudioProblem(sides.callAudio)
                    }
                    if sides.microphone.hasProblem {
                        problem("Microphone", "microphone.slash.fill", sides.microphone.note)
                    } else {
                        microphoneToggle(sides.microphone)
                    }
                    stopButton
                }
                .fixedSize()
            }

        case let .callEnded(session):
            wingLayout {
                HStack(spacing: 7) {
                    RecordingDot(color: recordingColor)
                    twoLines("Call ended", "Stop recording?")
                }
                .help(session.name)
                .accessibilityElement(children: .combine)
            } right: {
                HStack(spacing: 6) {
                    iconButton("Keep Recording", systemImage: "xmark", action: model.keepRecording)
                    primaryButton("Stop", systemImage: "stop.fill", tint: recordingColor, action: model.stopRecording)
                }
                .fixedSize()
            }

        case let .saving(session):
            workingLayout(title: "Saving", detail: session.name)

        case let .saved(next):
            wingLayout {
                HStack(spacing: 7) {
                    SavedCheck(color: successColor)
                    Text("Saved")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(primaryText)
                        .lineLimit(1)
                }
            } right: {
                // It goes on in the background, and a notification says
                // when it's done.
                Text(next)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(secondaryText)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)

        case let .cannotRecord(problem):
            wingLayout {
                HStack(spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(warningColor)
                        .accessibilityHidden(true)
                    twoLines(problem.shortTitle, problem.shortDetail)
                }
                .help(problem.explanation)
                .accessibilityElement(children: .combine)
                .accessibilityHint(problem.explanation)
            } right: {
                HStack(spacing: 5) {
                    iconButton("Dismiss", systemImage: "xmark", action: model.dismissStatus)
                    if let fix = problem.fix {
                        primaryButton("Allow…", systemImage: "lock.open.fill", tint: actionColor) {
                            model.fix(fix)
                        }
                        .accessibilityLabel(fix.title)
                    }
                }
                .fixedSize()
            }
        }
    }

    // The tucked recording keeps only proof of capture beside the camera: a
    // live dot on one side and the elapsed time on the other, plus the side
    // of the call that isn't part of it. Hovering or clicking brings back the
    // controls.
    @ViewBuilder
    private var tuckedContent: some View {
        if case let .recording(session, sides) = moment {
            wingLayout {
                HStack(spacing: 4) {
                    RecordingDot(color: recordingColor)
                    if let symbol = sides.missingSymbol {
                        Image(systemName: symbol)
                            .font(.caption)
                            .foregroundStyle(sides.hasProblem ? AnyShapeStyle(warningColor) : AnyShapeStyle(primaryText))
                    }
                }
            } right: {
                elapsedText(since: session.startedAt, font: .callout.weight(.semibold))
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: model.expandNotch)
            .help("Show Controls")
            .accessibilityElement(children: .combine)
            .accessibilityLabel(["Recording", sides.missing, "Show controls"].compactMap(\.self).joined(separator: ". "))
            .accessibilityAddTraits(.isButton)
        }
    }

    private struct TuckState: Equatable {
        var canTuck: Bool
        var tucked: Bool
        var hovering: Bool
        var unseenProblem: Bool
    }

    private func tuckRecordingIfSettled() async {
        guard moment?.canTuck == true else { return }
        if model.notchCollapsed {
            guard hover.isHovering else { return }
            try? await Task.sleep(for: Self.hoverExpandDelay)
            guard !Task.isCancelled, hover.isHovering else { return }
            model.expandNotch()
        } else {
            // What's missing stays in view until someone has looked.
            guard !hover.isHovering, !hasUnseenProblem else { return }
            try? await Task.sleep(for: hasTuckedOnce ? Self.peekTuckDelay : Self.autoTuckDelay)
            guard !Task.isCancelled, moment?.canTuck == true, !model.notchCollapsed else { return }
            hasTuckedOnce = true
            model.collapseOrDismissNotch()
        }
    }

    private func watchForFirstHour() async {
        isPastFirstHour = moment?.isPastFirstHour() ?? false
        guard !isPastFirstHour, let start = moment?.startedAt else { return }
        try? await Task.sleep(for: .seconds(start.timeIntervalSinceNow + 3_600))
        guard !Task.isCancelled else { return }
        isPastFirstHour = true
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
                .frame(width: geometry.centerGap(for: moment))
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

    // The two short states around a recording balance around the camera:
    // what is happening on the left, which meeting on the right.
    private func workingLayout(title: String, detail: String) -> some View {
        wingLayout {
            HStack(spacing: 7) {
                // NSProgressIndicator ignores tint and is near-invisible on
                // black, so this is the SF Symbol activity indicator.
                Image(systemName: "progress.indicator")
                    .foregroundStyle(actionColor)
                    .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !reduceMotion)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(primaryText)
                    .lineLimit(1)
                    .fixedSize()
            }
        } right: {
            Text(detail)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(secondaryText)
                .lineLimit(geometry.inlineBar ? 1 : 2)
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private func twoLines(_ title: String, _ detail: String) -> some View {
        TextStack(oneLine: geometry.inlineBar) {
            Text(title)
                .font(.callout.weight(.semibold))
                .foregroundStyle(primaryText)
            Text(detail)
                .font(.caption)
                .foregroundStyle(secondaryText)
        }
        .lineLimit(1)
        .truncationMode(.tail)
    }

    // The system's own live timer text: it ticks without a timeline and
    // reads "1:09", matching the menu bar item and the Clock app.
    private func elapsedText(since start: Date, font: Font) -> some View {
        Text(start, style: .timer)
            .font(font.monospacedDigit())
            .foregroundStyle(primaryText)
            // On its own line whatever its length: the wing grows after an
            // hour instead.
            .lineLimit(1)
            .fixedSize()
    }

    // All controls are system buttons: bordered (Liquid Glass on macOS 26)
    // in small and mini sizes, with system press, focus and accessibility
    // behaviour, instead of hand-drawn capsules.
    private func primaryButton(
        _ label: String,
        systemImage: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(label, systemImage: systemImage, action: action)
            .modifier(SystemButtonStyle(prominent: true, tint: tint))
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .help(label)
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
    private func microphoneToggle(_ microphone: MicrophoneState) -> some View {
        Toggle(isOn: Binding(
            get: { microphone != .off },
            set: { _ in model.toggleMicrophoneIncluded() }
        )) {
            Label("Microphone", systemImage: microphone == .off ? "microphone.slash.fill" : "microphone.fill")
                .contentTransition(.symbolEffect(.replace))
        }
        .toggleStyle(.button)
        .labelStyle(.iconOnly)
        .modifier(SystemButtonStyle(prominent: false))
        .buttonBorderShape(.circle)
        .controlSize(.small)
        .help(microphone.note ?? "Your voice is being recorded")
    }

    // The problem shows where the microphone is, in place of a button that
    // would still claim to be on.
    private func problem(_ name: String, _ symbol: String, _ note: String?) -> some View {
        Image(systemName: symbol)
            .font(.caption.weight(.bold))
            .foregroundStyle(.black)
            .frame(width: control, height: control)
            .background(warningColor, in: Circle())
            .contentShape(Circle())
            .help(note ?? "")
            .accessibilityLabel(name)
            .accessibilityValue(note ?? "")
    }

    // It leads to where macOS can be told to let the call through.
    @ViewBuilder
    private func callAudioProblem(_ callAudio: CallAudioState) -> some View {
        let symbol = problem("Call Audio", "speaker.slash.fill", callAudio.note)
        if let fix = callAudio.fix {
            Button { model.fix(fix) } label: { symbol }
                .buttonStyle(.plain)
                .accessibilityHint(fix.title)
        } else {
            symbol
        }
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
            .help("Stop Recording")
    }
}

// Secondary actions are Liquid Glass buttons where the SDK and OS have them,
// the standard bordered style before that. The one primary action per state
// (Record, Stop, Allow) is a solid system-colour fill, the way Dynamic Island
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
