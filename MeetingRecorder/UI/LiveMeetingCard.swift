import SwiftUI

// What is going on right now, on top of the feed, with the same choices as
// beside the camera and in the menu.
struct LiveMeetingCard: View {
    @ObservedObject var model: AppModel

    var body: some View {
        switch model.liveMoment {
        case nil, .saved:
            // What was saved is already on its way below.
            EmptyView()
        case let .question(candidate):
            card("Record this meeting?", detail: candidate.name) {
                Button("Don’t Record", action: model.dismissPrompt)
                Button("Record", action: model.recordPromptedMeeting)
                    .buttonStyle(.borderedProminent)
            }
        case .starting:
            busy("Starting Recording…")
        case let .recording(session, _), let .callEnded(session):
            // One view for both: the end of the call must not take the cursor
            // out of a note.
            RecordingCard(
                model: model,
                notebook: model.notebook,
                session: session,
                sides: model.sides,
                hasEnded: model.callHasEnded
            )
        case .saving:
            busy("Saving Recording…")
        case let .cannotRecord(problem):
            card(problem.title, detail: problem.explanation) {
                Button("OK", action: model.dismissStatus)
                if let fix = problem.fix {
                    Button(fix.title) { model.fix(fix) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func card(_ title: String, detail: String, @ViewBuilder buttons: () -> some View) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                Text(detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) { buttons() }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .card()
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }

    private func busy(_ title: String) -> some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text(title)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .padding(.vertical, 4)
    }
}

private struct RecordingCard: View {
    let model: AppModel
    @Bindable var notebook: LiveNotebook
    let session: RecordingSession
    let sides: CallSides
    let hasEnded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.name)
                        .meetingTitle(20)
                        .lineLimit(1)
                    Group {
                        if sides.hasProblem, let missing = sides.missing {
                            Warning(text: missing)
                        } else {
                            Text(detail)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                }
                .layoutPriority(1)
                SoundWave(model: model)
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                Text(session.startedAt, style: .timer)
                    .font(.system(size: 30, weight: .semibold))
                    .monospacedDigit()
                    .tracking(-0.6)
                    .fixedSize()
                    .accessibilityLabel("Recording time")
                sideButtons
            }
            if hasEnded { question }
            Divider()
            NoteLines(model: model, notebook: notebook)
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .card()
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recording in progress")
    }

    private var detail: String {
        let app = session.candidate.isCall ? session.candidate.appName : nil
        return ["Recording since \(session.startedAt.formatted(date: .omitted, time: .shortened))", app]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private var question: some View {
        HStack(spacing: 8) {
            Text("The call has ended. Stop recording?")
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Keep Recording", action: model.keepRecording)
            Button("Stop", action: model.stopRecording)
                .buttonStyle(.borderedProminent)
                .tint(.red)
        }
    }

    // Whatever is off stands out, because then something is missing.
    private var sideButtons: some View {
        HStack(spacing: 8) {
            side(
                "Microphone", isOn: model.microphoneIncluded,
                symbols: ("mic.fill", "mic.slash.fill"), toggle: model.toggleMicrophoneIncluded
            )
            side(
                "Call Audio", isOn: model.systemAudioIncluded,
                symbols: ("speaker.wave.2.fill", "speaker.slash.fill"), toggle: model.toggleSystemAudioIncluded
            )
        }
    }

    private func side(_ name: String, isOn: Bool, symbols: (on: String, off: String), toggle: @escaping () -> Void) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { _ in toggle() })) {
            Image(systemName: isOn ? symbols.on : symbols.off)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isOn ? .primary : Color.page)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 34, height: 34)
                .background(isOn ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.primary), in: .circle)
                .contentShape(.circle)
        }
        .toggleStyle(PlainToggle())
        .help("Turn \(name.lowercased()) \(isOn ? "off" : "on")")
        .accessibilityLabel(name)
    }
}

// Its label shows whether it is on.
private struct PlainToggle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: { configuration.label }
            .buttonStyle(.plain)
            .accessibilityAddTraits(configuration.isOn ? [.isToggle, .isSelected] : .isToggle)
    }
}

// What the microphone and the call sound like together, the latest at the
// right.
private struct SoundWave: View {
    let model: AppModel
    @State private var levels: [Float] = []

    var body: some View {
        Canvas { context, size in
            let step: CGFloat = 5
            let count = Int(size.width / step)
            for (index, level) in levels.suffix(count).reversed().enumerated() {
                let height = 3 + CGFloat(level) * (size.height - 3)
                let bar = CGRect(
                    x: size.width - CGFloat(index + 1) * step,
                    y: (size.height - height) / 2,
                    width: 3,
                    height: height
                )
                context.fill(Path(roundedRect: bar, cornerRadius: 1.5), with: .color(.red))
            }
        }
        .accessibilityHidden(true)
        .task {
            while !Task.isCancelled {
                levels.append(model.takeSoundLevel())
                if levels.count > 200 { levels.removeFirst(levels.count - 200) }
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }
}

// Notes of one's own. Enter begins the next line, and a line can still be
// changed or emptied.
private struct NoteLines: View {
    let model: AppModel
    @Bindable var notebook: LiveNotebook
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case line(UUID)
        case draft
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(notebook.notes.lines) { line in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(ElapsedTime.text(line.time))
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 32, alignment: .leading)
                    TextField("Note", text: Binding(
                        get: { line.text },
                        set: { notebook.notes.change(line.id, to: $0) }
                    ), axis: .vertical)
                    .focused($focus, equals: .line(line.id))
                    .onSubmit { focus = .draft }
                }
            }
            TextField("Write a note…", text: Binding(
                get: { notebook.notes.draft },
                set: { model.typeNote($0) }
            ))
            .focused($focus, equals: .draft)
            .onSubmit {
                notebook.notes.finishLine()
                focus = .draft
            }
            .frame(minHeight: 26)
        }
        .textFieldStyle(.plain)
        .font(.system(size: 14))
        .onChange(of: focus) { old, _ in
            if case .line = old { notebook.notes.removeEmptyLines() }
        }
    }
}
