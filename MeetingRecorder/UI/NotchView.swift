import SwiftUI

struct NotchView: View {
    @ObservedObject var model: AppModel
    let geometry: NotchGeometry
    @ObservedObject var hover: NotchHoverState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var dragOffset: CGFloat = 0

    // Pure black, so the panel and the camera housing read as one surface
    // instead of the housing showing through as a darker blob.
    private let surface = Color.black
    private let elevated = Color(red: 0.13, green: 0.135, blue: 0.15)
    private let primaryText = Color(red: 0.94, green: 0.94, blue: 0.96)
    private let secondaryText = Color(red: 0.76, green: 0.77, blue: 0.81)
    private let recordingColor = Color(red: 0.92, green: 0.20, blue: 0.22)
    private let warningColor = Color(red: 0.98, green: 0.70, blue: 0.22)
    private let actionColor = Color(red: 0.18, green: 0.58, blue: 0.88)

    // A recording tucks down to the dot and timer once it has settled, and
    // opens again while the pointer rests on it.
    private static let autoTuckDelay: Duration = .seconds(5)
    private static let hoverExpandDelay: Duration = .milliseconds(250)

    var body: some View {
        ZStack {
            if wrapsCameraPill {
                Capsule(style: .continuous)
                    .fill(surface)
                    .padding(.top, Self.pillInset)
            } else {
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: cornerRadius,
                    bottomTrailingRadius: cornerRadius,
                    topTrailingRadius: 0,
                    style: .continuous
                )
                .fill(surface)
            }

            if model.notchCollapsed, !model.phase.isIdle {
                collapsedContent
            } else {
                content
            }
        }
        .contentShape(Rectangle())
        .task(id: TuckState(
            recording: model.phase.isRecording,
            collapsed: model.notchCollapsed,
            hovering: hover.isHovering,
            warning: model.recordingWarning != nil
        )) { await tuckRecordingIfSettled() }
        .offset(y: dragOffset)
        .simultaneousGesture(dismissGesture)
        .animation(
            reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.3, dampingFraction: 1),
            value: model.phase
        )
        .animation(
            reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.3, dampingFraction: 1),
            value: model.notchCollapsed
        )
        .preferredColorScheme(.dark)
        .accessibilityHint(model.phase.isIdle ? "" : "Drag upward to tuck into the notch")
    }

    // On a camera-pill Mac the tucked recording floats around the pill like
    // a second, wider capsule instead of hanging from the top edge.
    private var wrapsCameraPill: Bool {
        geometry.isCameraPill && model.notchCollapsed && model.phase.isRecording
    }

    private static let pillInset: CGFloat = 4

    private var cornerRadius: CGFloat {
        model.notchCollapsed || model.phase.isIdle ? 10 : 14
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle:
            EmptyView()

        case let .prompt(candidate):
            wingLayout {
                HStack(spacing: 8) {
                    sourceIcon(candidate)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Record this meeting?")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(primaryText)
                        Text(candidate.appName)
                            .font(.system(size: 10))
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
                            RecordingDot(color: recordingColor, size: 8, hitSize: 12)
                            VStack(alignment: .leading, spacing: 0) {
                                elapsedText(since: session.startedAt, at: context.date, size: 12)
                                if let warning = model.recordingWarning {
                                    Text(warning)
                                        .font(.system(size: 10))
                                        .foregroundStyle(warningColor)
                                        .lineLimit(1)
                                } else {
                                    Text(session.candidate.appName)
                                        .font(.system(size: 10))
                                        .foregroundStyle(secondaryText)
                                        .lineLimit(1)
                                }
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
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color(red: 0.34, green: 0.78, blue: 0.52))
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Transcript saved")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(primaryText)
                        Text(record.title)
                            .font(.system(size: 10))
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
                    VStack(alignment: .leading, spacing: 0) {
                        Text(summary.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(primaryText)
                        // One short line that never pushes the panel wider;
                        // the full error is in the tooltip and the library.
                        Text(summary.detail)
                            .font(.system(size: 10))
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
                RecordingDot(color: recordingColor, size: 8)
            } right: {
                if case let .recording(session) = model.phase {
                    elapsedText(since: session.startedAt, at: context.date, size: 11)
                }
            }
            .padding(.top, wrapsCameraPill ? Self.pillInset : 0)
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
            try? await Task.sleep(for: Self.autoTuckDelay)
            guard !Task.isCancelled, model.phase.isRecording, !model.notchCollapsed else { return }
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

    private var dismissGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .updating($dragOffset) { value, offset, _ in
                guard abs(value.translation.height) > abs(value.translation.width),
                      value.translation.height < 0
                else { return }
                offset = value.translation.height
            }
            .onEnded { value in
                guard abs(value.translation.height) > abs(value.translation.width) else { return }
                let projected = value.predictedEndTranslation.height
                if value.translation.height < -16 || projected < -34 {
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
                .padding(.leading, 10)

            Color.clear
                .frame(width: geometry.centerGap)
                .accessibilityHidden(true)

            right()
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 10)
        }
    }

    private func sourceIcon(_ candidate: MeetingCandidate) -> some View {
        Image(systemName: candidate.trigger == .browser ? "globe" : "video.fill")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(actionColor)
            .frame(width: 24, height: 24)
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
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(primaryText)
                    .lineLimit(1)
            }
        } right: {
            Text(detail)
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(secondaryText)
                .lineLimit(1)
                .contentTransition(.numericText())
        }
        .accessibilityElement(children: .combine)
    }

    private func elapsedText(since start: Date, at date: Date, size: CGFloat) -> some View {
        Text(Self.elapsedString(date.timeIntervalSince(start)))
            .font(.system(size: size, weight: .semibold, design: .monospaced))
            .foregroundStyle(primaryText)
            .contentTransition(.numericText())
    }

    private func primaryButton(
        _ label: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(label, systemImage: systemImage)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(primaryText)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(actionColor, in: Capsule())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    private func actionButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(primaryText)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(elevated, in: Capsule())
    }

    private func iconButton(
        _ label: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(primaryText)
                .frame(width: 24, height: 24)
                .background(elevated, in: Circle())
        }
        .buttonStyle(.plain)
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
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isIncluded ? primaryText : secondaryText)
                .frame(width: 24, height: 24)
                .background(elevated, in: Circle())
                .overlay {
                    if !isIncluded {
                        Circle().stroke(Color.white.opacity(0.08), lineWidth: 1)
                    }
                }
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    private var stopButton: some View {
        Button(action: model.stopRecording) {
            Image(systemName: "stop.fill")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(primaryText)
                .frame(width: 24, height: 24)
                .background(recordingColor, in: Circle())
        }
        .buttonStyle(.plain)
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

// The recording dot breathes slowly so the notch shows capture is live at a
// glance; with Reduce Motion it stays solid.
private struct RecordingDot: View {
    let color: Color
    let size: CGFloat
    var hitSize: CGFloat = 24
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dimmed = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .opacity(dimmed ? 0.4 : 1)
            .shadow(color: color.opacity(dimmed ? 0 : 0.6), radius: dimmed ? 0 : 3)
            .frame(width: hitSize, height: hitSize)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                    dimmed = true
                }
            }
            .accessibilityHidden(true)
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
