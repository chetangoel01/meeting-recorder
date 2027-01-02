import Foundation

// macOS doesn't say when it keeps the sound of other apps from this one: a tap
// without permission runs, and delivers zeros. A call in which nobody speaks
// delivers the same zeros. To tell the two apart, the recorder plays a tone
// that nobody can hear and looks for it in what arrives.
//
// This decides when that is worth doing, and remembers how it went.
struct CallSilencePolicy: Equatable, Sendable {
    typealias Instant = ContinuousClock.Instant

    // Nothing at all since the start is suspicious. Later on, people just
    // stop talking now and then.
    static let quietAtFirst = Duration.seconds(3)
    static let quietLater = Duration.seconds(60)
    // Right after headphones came or went, a tap can hear the call for a
    // moment and then go deaf. So for a while, falling silent again is as
    // suspicious as nothing at all.
    static let settling = Duration.seconds(30)
    // It's really quiet, but a tap can also go deaf in the middle of a call.
    static let quietAfterTest = Duration.seconds(5 * 60)
    // While nothing gets through, the user may be about to allow it.
    static let firstRetry = Duration.seconds(15)
    static let lastRetry = Duration.seconds(5 * 60)

    // The tone didn't get through, so the call doesn't either.
    private(set) var isDeaf = false
    private var start: Instant
    private var hasReopened = false
    private var lastSound: Instant?
    private var lastTest: Instant?
    private var retry = Self.firstRetry

    init(start: Instant) {
        self.start = start
    }

    // Whether a new tap hears anything is an open question again.
    mutating func reopened(at now: Instant) {
        start = now
        hasReopened = true
        lastSound = nil
        lastTest = nil
    }

    // Any sound that arrives by itself is as good as a test.
    mutating func heardSound(at instant: Instant?) {
        guard let instant, instant > lastSound ?? start else { return }
        lastSound = instant
        if instant > lastTest ?? start { passed() }
    }

    func isTestDue(at now: Instant) -> Bool {
        if let lastTest {
            if isDeaf { return now >= lastTest + retry }
            if lastTest > lastSound ?? start { return now >= lastTest + Self.quietAfterTest }
        }
        if let lastSound {
            let isSettling = hasReopened && lastSound < start + Self.settling
            return now >= lastSound + (isSettling ? Self.quietAtFirst : Self.quietLater)
        }
        return now >= start + Self.quietAtFirst
    }

    mutating func tested(heard: Bool, at now: Instant) {
        if heard {
            passed()
        } else {
            retry = isDeaf ? min(retry * 2, Self.lastRetry) : Self.firstRetry
            isDeaf = true
        }
        lastTest = now
    }

    private mutating func passed() {
        isDeaf = false
        retry = Self.firstRetry
    }
}
