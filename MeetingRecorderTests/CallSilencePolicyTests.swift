import XCTest
@testable import MeetingRecorder

final class CallSilencePolicyTests: XCTestCase {
    private let start = ContinuousClock.now

    private func at(_ seconds: Int) -> ContinuousClock.Instant { start + .seconds(seconds) }

    // A refusal has to come out right away, not at the end of the call.
    func testNothingSinceTheStartIsTestedFirstOfAll() {
        var policy = CallSilencePolicy(start: start)
        XCTAssertFalse(policy.isTestDue(at: at(2)))
        XCTAssertTrue(policy.isTestDue(at: at(3)))
        policy.tested(heard: false, at: at(5))
        XCTAssertTrue(policy.isDeaf)
    }

    // A call in which nobody speaks yet is fine.
    func testAQuietCallIsLeftAloneOnceTheToneGotThrough() {
        var policy = CallSilencePolicy(start: start)
        policy.tested(heard: true, at: at(5))
        XCTAssertFalse(policy.isDeaf)
        XCTAssertFalse(policy.isTestDue(at: at(5 + 299)))
        XCTAssertTrue(policy.isTestDue(at: at(5 + 300)), "a tap can also go deaf later")
    }

    func testSoundMakesTheTestUnnecessary() {
        var policy = CallSilencePolicy(start: start)
        policy.heardSound(at: at(1))
        XCTAssertFalse(policy.isTestDue(at: at(60)))
        policy.heardSound(at: at(30))
        XCTAssertFalse(policy.isTestDue(at: at(89)))
        XCTAssertTrue(policy.isTestDue(at: at(90)))
    }

    // The user may have allowed it by now, so it's tried again, and less and
    // less often.
    func testADeafTapIsTestedAgainWithGrowingPauses() {
        var policy = CallSilencePolicy(start: start)
        var now = 5
        var pauses: [Int] = []
        policy.tested(heard: false, at: at(now))
        for _ in 0..<7 {
            let pause = (1...1_000).first { policy.isTestDue(at: at(now + $0)) } ?? 0
            pauses.append(pause)
            now += pause
            policy.tested(heard: false, at: at(now))
        }
        XCTAssertEqual(pauses, [15, 30, 60, 120, 240, 300, 300])
    }

    func testAnySoundEndsTheWarning() {
        var policy = CallSilencePolicy(start: start)
        policy.tested(heard: false, at: at(5))
        // From before the test, so it says nothing new.
        policy.heardSound(at: at(4))
        XCTAssertTrue(policy.isDeaf)
        policy.heardSound(at: at(6))
        XCTAssertFalse(policy.isDeaf)
        policy.tested(heard: false, at: at(70))
        XCTAssertTrue(policy.isTestDue(at: at(85)), "and the pauses are short again the next time")
    }

    // The warning stays until something is heard: a new tap alone changes
    // nothing, or it would come and go with every try.
    func testANewTapIsTestedAnew() {
        var policy = CallSilencePolicy(start: start)
        policy.heardSound(at: at(10))
        policy.reopened(at: at(20))
        XCTAssertFalse(policy.isTestDue(at: at(22)))
        XCTAssertTrue(policy.isTestDue(at: at(23)))
        policy.tested(heard: false, at: at(24))
        policy.reopened(at: at(39))
        XCTAssertTrue(policy.isDeaf)
        // The old tap's sound doesn't count for the new one.
        policy.heardSound(at: at(38))
        XCTAssertTrue(policy.isDeaf)
    }

    // Seen on GitHub's Macs: a second of the call after the headset came, and
    // then nothing for as long as it stayed.
    func testANewTapThatFallsSilentAgainIsTestedSoon() {
        var policy = CallSilencePolicy(start: start)
        policy.reopened(at: at(100))
        policy.heardSound(at: at(102))
        XCTAssertFalse(policy.isTestDue(at: at(104)))
        XCTAssertTrue(policy.isTestDue(at: at(105)))
        policy.tested(heard: true, at: at(107))
        XCTAssertFalse(policy.isTestDue(at: at(112)), "it was just a pause")
        // Once it has worked for a while, people are only pausing.
        policy.heardSound(at: at(130))
        XCTAssertFalse(policy.isTestDue(at: at(189)))
        XCTAssertTrue(policy.isTestDue(at: at(190)))
    }
}
