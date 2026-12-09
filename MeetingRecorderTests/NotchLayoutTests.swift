import XCTest
@testable import MeetingRecorder

final class NotchLayoutTests: XCTestCase {
    // M5 Pro MacBook Pro: a 59 pt housing, 40 pt deep, under a 45 pt menu bar.
    private let narrowNotch = NotchGeometry(housingWidth: 59, housingHeight: 40, height: 45)
    // Earlier notched MacBook Pro.
    private let wideNotch = NotchGeometry(housingWidth: 185, housingHeight: 32, height: 37)
    // Mac mini, iMac or an external display.
    private let noNotch = NotchGeometry(housingWidth: 0, housingHeight: 0, height: 24)

    private let candidate = MeetingCandidate(
        id: "browser:arc",
        appName: "Arc",
        bundleIdentifier: nil,
        processIdentifier: nil,
        trigger: .browser
    )

    func testWingsHugTheMeasuredHousingInsteadOfAFixedGap() {
        let narrow = NotchLayout.size(for: .prompt(candidate), collapsed: false, geometry: narrowNotch)
        let wide = NotchLayout.size(for: .prompt(candidate), collapsed: false, geometry: wideNotch)

        XCTAssertEqual(narrow.width, 59 + 20 + 2 * NotchLayout.wingWidth(for: .prompt(candidate), collapsed: false))
        XCTAssertEqual(wide.width - narrow.width, 185 - 59)
    }

    func testClassicNotchStatesHangFromTheTopEdge() {
        let tallMenuBar = NotchGeometry(housingWidth: 185, housingHeight: 32, height: 45)
        let size = NotchLayout.size(for: .prompt(candidate), collapsed: false, geometry: tallMenuBar)
        XCTAssertEqual(size.height, 45)
        XCTAssertEqual(NotchLayout.topInset(for: .prompt(candidate), geometry: tallMenuBar), 0)
    }

    func testCameraPillStatesAllFloat() {
        let session = RecordingSession(candidate: candidate, startedAt: .now)
        for phase: RecorderPhase in [.prompt(candidate), .recording(session), .analyzing] {
            XCTAssertEqual(NotchLayout.topInset(for: phase, geometry: narrowNotch), 4)
            XCTAssertEqual(NotchLayout.size(for: phase, collapsed: false, geometry: narrowNotch).height, 43)
        }
        XCTAssertEqual(NotchLayout.topInset(for: .idle, geometry: narrowNotch), 8)
    }

    func testWithoutHousingTheCapsuleFloatsBelowTheMenuBar() {
        let inset = NotchLayout.topInset(for: .analyzing, geometry: noNotch)
        XCTAssertEqual(inset, 24 + 6)
        XCTAssertEqual(NotchLayout.size(for: .analyzing, collapsed: false, geometry: noNotch).height, inset + 39)
    }

    func testIdleSurfaceMatchesTheHousingExactly() {
        let size = NotchLayout.size(for: .idle, collapsed: false, geometry: narrowNotch)
        XCTAssertEqual(size, CGSize(width: 59, height: 40))
    }

    func testTuckedRecordingHugsTheHousing() {
        let session = RecordingSession(candidate: candidate, startedAt: .now)
        let size = NotchLayout.size(for: .recording(session), collapsed: true, geometry: narrowNotch)

        // Clear of the capture indicator macOS draws around the pill.
        XCTAssertEqual(size.width, NotchGeometry.captureGap + 2 * 54)
        XCTAssertEqual(size.height, 43)
    }

    func testCollapsedStateLeavesOnlySmallGrabTargetBelowNotch() {
        let size = NotchLayout.size(for: .saving, collapsed: true, geometry: wideNotch)
        XCTAssertEqual(size.width, 185 + 20 + 44)
        XCTAssertEqual(size.height, 43)
    }

    func testWithoutHousingTheWingsMeetInTheMiddle() {
        let size = NotchLayout.size(for: .transcribing(progress: 0.4), collapsed: false, geometry: noNotch)
        XCTAssertEqual(size.width, NotchGeometry.seamGap + 2 * NotchLayout.wingWidth(for: .analyzing, collapsed: false))
    }

    func testPromptNamesTheServiceNotTheBrowser() {
        XCTAssertEqual(NotchView.serviceName("Google Meet in Arc"), "Google Meet")
        XCTAssertEqual(NotchView.serviceName("Zoom"), "Zoom")
    }

    // The expanded recording stays about as compact as an expanded Dynamic
    // Island, even with the capture indicator's gap in the middle.
    func testExpandedRecordingStaysCompactOnTheCameraPill() {
        let session = RecordingSession(candidate: candidate, startedAt: .now)
        let size = NotchLayout.size(for: .recording(session), collapsed: false, geometry: narrowNotch)
        XCTAssertLessThanOrEqual(size.width, 300)
        let prompt = NotchLayout.size(for: .prompt(candidate), collapsed: false, geometry: narrowNotch)
        XCTAssertLessThanOrEqual(prompt.width, 350)
    }

    func testIdleBarNeverShowsWithoutAHousing() {
        XCTAssertFalse(NotchLayout.isOnScreen(phase: .idle, showsIdleBar: true, hasHousing: false))
        XCTAssertTrue(NotchLayout.isOnScreen(phase: .analyzing, showsIdleBar: true, hasHousing: false))
    }

    func testOnlyTheSmallOLEDCameraPillIsTreatedAsAPill() {
        XCTAssertTrue(narrowNotch.isCameraPill)
        XCTAssertFalse(wideNotch.isCameraPill)
        XCTAssertFalse(noNotch.isCameraPill)
    }

    func testFailureSummaryTurnsRawErrorsIntoAFewWords() {
        XCTAssertEqual(
            NotchView.failureSummary("OpenRouter returned 401. Check your API key in Settings.").title,
            "API key rejected"
        )
        XCTAssertEqual(
            NotchView.failureSummary("Add your OpenRouter API key in Settings to transcribe. The audio has been kept.").title,
            "No API key"
        )
        let other = NotchView.failureSummary("The audio file is empty or unreadable. Try again.")
        XCTAssertEqual(other.title, "Needs attention")
        XCTAssertEqual(other.detail, "The audio file is empty or unreadable")
    }

    func testCanvasHoldsEveryStateSoTheShapeCanMorphInside() {
        let inline = NotchGeometry(housingWidth: 0, housingHeight: 0, height: 24, inlineBar: true)
        for geometry in [narrowNotch, wideNotch, noNotch, inline] {
            let canvas = NotchLayout.canvasSize(geometry: geometry)
            let session = RecordingSession(candidate: candidate, startedAt: .now)
            let phases: [RecorderPhase] = [
                .idle, .prompt(candidate), .preparing(candidate), .recording(session),
                .saving, .transcribing(progress: 0.5), .analyzing,
                .failed(message: "x", audioURL: nil),
            ]
            for phase in phases {
                for collapsed in [false, true] {
                    let size = NotchLayout.size(for: phase, collapsed: collapsed, geometry: geometry)
                    XCTAssertLessThanOrEqual(size.width, canvas.width, "\(phase)")
                    XCTAssertLessThanOrEqual(size.height, canvas.height, "\(phase)")
                }
            }
        }
    }

    func testCaptureIndicatorGapOnlyAppliesToCameraPillWhileCapturing() {
        let session = RecordingSession(candidate: candidate, startedAt: .now)
        XCTAssertEqual(narrowNotch.centerGap(for: .recording(session)), 138)
        XCTAssertEqual(narrowNotch.centerGap(for: .preparing(candidate)), 138)
        XCTAssertEqual(narrowNotch.centerGap(for: .prompt(candidate)), 79)
        XCTAssertEqual(wideNotch.centerGap(for: .recording(session)), 205)
    }

    func testIdleBarOnlyFillsAClassicNotch() {
        XCTAssertTrue(NotchLayout.idleBarFits(wideNotch))
        XCTAssertFalse(NotchLayout.idleBarFits(narrowNotch))
        XCTAssertFalse(NotchLayout.idleBarFits(noNotch))
    }

    func testInlineCapsuleFitsInsideTheMenuBar() {
        let inline = NotchGeometry(housingWidth: 0, housingHeight: 0, height: 24, inlineBar: true)
        let size = NotchLayout.size(for: .prompt(candidate), collapsed: false, geometry: inline)
        XCTAssertEqual(NotchLayout.topInset(for: .prompt(candidate), geometry: inline), 1)
        XCTAssertEqual(size.height, 23)
        XCTAssertLessThanOrEqual(size.height, inline.height)
    }
}
