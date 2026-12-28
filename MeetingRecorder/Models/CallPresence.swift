import Foundation

struct MeetingActivityRule {
    static func isActive(
        trigger: MeetingCandidate.Trigger,
        runningInput: Bool,
        consecutiveOutputSamples: Int
    ) -> Bool {
        switch trigger {
        case .browser:
            return runningInput && consecutiveOutputSamples >= 2
        case .nativeApp:
            return runningInput || consecutiveOutputSamples >= 3
        case .calendar, .manual:
            return false
        }
    }
}

// Turns one look a second at who is using audio into calls that begin and
// end. Joining a call often stops and restarts the audio, so a call is only
// over once its app has been quiet for a moment.
struct CallPresence {
    struct Sample {
        let candidate: MeetingCandidate
        var runningInput: Bool
        var runningOutput: Bool
    }

    static let quietSamplesUntilOver = 10

    private(set) var active: Set<String> = []
    private var outputStreaks: [String: Int] = [:]
    private var quietStreaks: [String: Int] = [:]

    // While this app records, it keeps the microphone running itself, so a
    // browser's own use of it can't always be seen. Then any audio from an
    // app that was in a call counts as that call.
    mutating func update(_ samples: [Sample], isRecording: Bool) -> (began: [MeetingCandidate], ended: [String]) {
        var began: [MeetingCandidate] = []
        var present: Set<String> = []

        for sample in samples {
            let id = sample.candidate.id
            outputStreaks[id] = sample.runningOutput ? outputStreaks[id, default: 0] + 1 : 0
            let isActive = MeetingActivityRule.isActive(
                trigger: sample.candidate.trigger,
                runningInput: sample.runningInput,
                consecutiveOutputSamples: outputStreaks[id, default: 0]
            )
            if isActive, !active.contains(id) {
                active.insert(id)
                began.append(sample.candidate)
            }
            // Muted or alone in the meeting, a call uses only one of the two.
            let trustsOutput = isRecording || sample.candidate.trigger == .nativeApp
            if isActive || sample.runningInput || (trustsOutput && sample.runningOutput) {
                present.insert(id)
            }
        }

        var ended: [String] = []
        for id in active {
            quietStreaks[id] = present.contains(id) ? 0 : quietStreaks[id, default: 0] + 1
            if quietStreaks[id, default: 0] >= Self.quietSamplesUntilOver { ended.append(id) }
        }
        for id in ended {
            active.remove(id)
            outputStreaks[id] = nil
            quietStreaks[id] = nil
        }
        return (began, ended.sorted())
    }
}

// Picks the calendar event a call belongs to.
struct CalendarSlot: Equatable, Sendable {
    let start: Date
    let end: Date
    // Has a meeting link or other people in it. A block of the user's own
    // ("Lunch", "Focus") usually isn't what a call is about.
    let isMeeting: Bool
}

enum CalendarMatch {
    // People join a little early.
    static let earliestJoin: TimeInterval = 5 * 60
    // A block of the user's own only names a call that starts with it.
    static let ownBlockWindow: TimeInterval = 10 * 60

    // The event for a call that starts now: the one whose start is nearest,
    // so joining at 10:28 means the 10:30 meeting, not the one from 10:00.
    static func index(startingNear now: Date, in slots: [CalendarSlot]) -> Int? {
        let current = slots.indices.filter { index in
            let slot = slots[index]
            return slot.start.timeIntervalSince(now) <= earliestJoin && slot.end > now
                && (slot.isMeeting || startsTogether(slot, now))
        }
        return best(of: current, in: slots) { -abs(slots[$0].start.timeIntervalSince(now)) }
    }

    // The event for a recording that is over: the one it overlaps most.
    static func index(overlapping start: Date, _ end: Date, in slots: [CalendarSlot]) -> Int? {
        func overlap(_ slot: CalendarSlot) -> TimeInterval {
            max(0, min(end, slot.end).timeIntervalSince(max(start, slot.start)))
        }
        let current = slots.indices.filter { index in
            overlap(slots[index]) > 0 && (slots[index].isMeeting || startsTogether(slots[index], start))
        }
        return best(of: current, in: slots) { overlap(slots[$0]) }
    }

    private static func startsTogether(_ slot: CalendarSlot, _ time: Date) -> Bool {
        abs(slot.start.timeIntervalSince(time)) <= ownBlockWindow
    }

    private static func best(
        of indices: [Int],
        in slots: [CalendarSlot],
        score: (Int) -> TimeInterval
    ) -> Int? {
        let meetings = indices.filter { slots[$0].isMeeting }
        return (meetings.isEmpty ? indices : meetings).max { score($0) < score($1) }
    }
}
