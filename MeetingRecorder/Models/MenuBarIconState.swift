import Foundation

// The menu bar icon and what VoiceOver says for it: the waveform at rest, in
// red while a meeting is recorded, and filling up while one is worked on.
struct MenuBarIconState: Equatable, Sendable {
    enum Part: Equatable, Sendable {
        enum Color: Equatable, Sendable {
            case red
            case yellow
            // Black or white, whichever the menu bar calls for.
            case label
        }

        case symbol(String, Color, value: Double? = nil)
        case time(since: Date)
        case words(String)
    }

    enum Picture: Equatable, Sendable {
        // A template symbol, which macOS colours to match the menu bar.
        case symbol(String, value: Double? = nil)
        // Colours and a clock can't be templates, so these are drawn into
        // one image.
        case drawn([Part])
    }

    let picture: Picture
    let label: String

    static let atRest = MenuBarIconState(picture: .symbol("waveform"), label: "Meeting Recorder")

    static func make(
        phase: RecorderPhase,
        sides: CallSides = CallSides(),
        callEnded: Bool = false,
        otherCall: Bool = false,
        running: ProcessingJob.State? = nil,
        needsAttention: Bool = false,
        // The overlay and the Live Activity already show the time.
        showsTime: Bool = false,
        // Nothing else says that the call has ended where the user can see it.
        asksInWords: Bool = false,
        // Red is all that sets a recording apart from the icon at rest. Anyone
        // who can't go by colours gets a shape as well.
        needsShapes: Bool = false
    ) -> MenuBarIconState {
        func state(_ picture: Picture, _ words: String) -> MenuBarIconState {
            MenuBarIconState(picture: picture, label: "Meeting Recorder, \(words)")
        }

        switch phase {
        case .prompt:
            return state(.symbol("phone.badge.waveform.fill"), "a meeting is waiting for an answer")
        case .preparing:
            let starting = needsShapes ? Part.symbol("record.circle", .red) : .symbol("waveform", .red, value: 0.1)
            return state(.drawn([starting]), "starting")
        case let .recording(session):
            var parts: [Part] = [.symbol(needsShapes ? "record.circle.fill" : "waveform", .red)]
            var words = "recording"
            if callEnded, asksInWords {
                parts.append(.words("Call Ended"))
            } else if showsTime {
                parts.append(.time(since: session.startedAt))
            }
            if sides.hasProblem {
                parts.append(.symbol("exclamationmark.triangle.fill", .yellow))
            } else if sides.microphone == .off {
                parts.append(.symbol("microphone.slash.fill", .label))
            }
            if sides.callAudio.hasProblem { words += ", no call audio" }
            switch sides.microphone {
            case .on, .fallback: break
            case .off: words += ", microphone off"
            case .disconnected: words += ", microphone disconnected"
            case .missing, .notAllowed: words += ", no microphone"
            }
            if callEnded {
                if !asksInWords { parts.append(.symbol("phone.badge.waveform.fill", .label)) }
                words += ", the call has ended"
            } else if otherCall {
                parts.append(.symbol("phone.badge.waveform.fill", .label))
                words += ", another call is waiting for an answer"
            }
            return state(.drawn(parts), words)
        case .saving:
            return state(.symbol("waveform", value: 0.1), "saving")
        case .cannotRecord:
            return state(.symbol("waveform.badge.exclamationmark"), "needs attention")
        case .idle, .saved:
            // Something only the user can fix outranks progress, which goes
            // on without them.
            if needsAttention {
                return state(.symbol("waveform.badge.exclamationmark"), "needs attention")
            }
            switch running {
            case let .transcribing(progress)?:
                let done = min(max(progress, 0), 1)
                return state(.symbol("waveform", value: 0.1 + done * 0.65), "transcribing, \(Int(done * 100)) percent")
            case .analyzing?:
                return state(.symbol("waveform", value: 0.8), "writing notes")
            default:
                return atRest
            }
        }
    }
}

// Elapsed time the way the Clock app writes it: "9:41", "1:02:05".
enum ElapsedTime {
    static func text(_ elapsed: TimeInterval) -> String {
        let total = max(0, Int(elapsed))
        let hours = total / 3600, minutes = (total % 3600) / 60, seconds = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }
}
