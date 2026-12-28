import XCTest
@testable import MeetingRecorder

final class NotchLayoutTests: XCTestCase {
    // M5 Pro MacBook Pro: a 59 pt housing, 40 pt deep, under a 45 pt menu bar.
    private let narrowNotch = NotchGeometry(housingWidth: 59, housingHeight: 40, height: 45)
    // Earlier notched MacBook Pro.
    private let wideNotch = NotchGeometry(housingWidth: 185, housingHeight: 32, height: 37)
    // Mac mini, iMac or an external display.
    private let noNotch = NotchGeometry(housingWidth: 0, housingHeight: 0, height: 24)

    private static let candidate = MeetingCandidate(
        id: "browser:arc",
        appName: "Arc",
        bundleIdentifier: nil,
        processIdentifier: nil,
        trigger: .browser
    )
    private static let session = RecordingSession(candidate: candidate, startedAt: .now)
    private let question = LiveMoment.question(candidate)
    private let recording = LiveMoment.recording(session)
    private let silentCall = LiveMoment.recording(session, CallSides(callAudio: .silent))
    private let everyMoment: [LiveMoment?] = [
        nil, .question(candidate), .starting(candidate), .recording(session),
        .recording(session, CallSides(callAudio: .silent)), .callEnded(session), .saving(session), .saved(next: "Writing notes…"), .cannotRecord(.systemAudioOff),
    ]

    func testWingsHugTheMeasuredHousingInsteadOfAFixedGap() {
        let narrow = NotchLayout.size(for: question, tucked: false, geometry: narrowNotch)
        let wide = NotchLayout.size(for: question, tucked: false, geometry: wideNotch)

        XCTAssertEqual(narrow.width, 59 + 20 + 2 * NotchLayout.wingWidth(for: question, tucked: false))
        XCTAssertEqual(wide.width - narrow.width, 185 - 59)
    }

    func testClassicNotchStatesHangFromTheTopEdge() {
        let tallMenuBar = NotchGeometry(housingWidth: 185, housingHeight: 32, height: 45)
        XCTAssertEqual(NotchLayout.size(for: question, tucked: false, geometry: tallMenuBar).height, 45)
        XCTAssertEqual(NotchLayout.topInset(for: question, geometry: tallMenuBar), 0)
    }

    func testCameraPillStatesAllFloat() {
        for moment in everyMoment.compactMap(\.self) {
            XCTAssertEqual(NotchLayout.topInset(for: moment, geometry: narrowNotch), 4)
            XCTAssertEqual(NotchLayout.size(for: moment, tucked: false, geometry: narrowNotch).height, 43)
        }
        XCTAssertEqual(NotchLayout.topInset(for: nil, geometry: narrowNotch), 8)
    }

    func testWithoutHousingTheCapsuleFloatsBelowTheMenuBar() {
        let inset = NotchLayout.topInset(for: question, geometry: noNotch)
        XCTAssertEqual(inset, 24 + 6)
        XCTAssertEqual(NotchLayout.size(for: question, tucked: false, geometry: noNotch).height, inset + 39)
    }

    func testAtRestTheShapeMatchesTheHousingExactly() {
        XCTAssertEqual(NotchLayout.size(for: nil, tucked: false, geometry: narrowNotch), CGSize(width: 59, height: 40))
    }

    func testTuckedRecordingHugsTheHousing() {
        let size = NotchLayout.size(for: recording, tucked: true, geometry: narrowNotch)

        // Clear of the capture indicator macOS draws around the pill.
        XCTAssertEqual(size.width, NotchGeometry.captureGap + 2 * 54)
        XCTAssertEqual(size.height, 43)
    }

    // Everything else is short or waits for an answer, so it stays open.
    func testOnlyARunningRecordingTucks() {
        for moment in everyMoment where moment?.canTuck != true {
            XCTAssertEqual(
                NotchLayout.size(for: moment, tucked: true, geometry: narrowNotch),
                NotchLayout.size(for: moment, tucked: false, geometry: narrowNotch)
            )
        }
    }

    // "1:02:05" needs more room than "9:41".
    func testTheWingsGrowOnceTheTimeHasHoursInIt() {
        for tucked in [false, true] {
            XCTAssertGreaterThan(
                NotchLayout.wingWidth(for: recording, tucked: tucked, pastFirstHour: true),
                NotchLayout.wingWidth(for: recording, tucked: tucked)
            )
        }
    }

    // The warning about the call comes on top of the two controls.
    func testASilentCallGetsRoomForItsWarning() {
        XCTAssertGreaterThan(
            NotchLayout.wingWidth(for: silentCall, tucked: false),
            NotchLayout.wingWidth(for: recording, tucked: false)
        )
        XCTAssertEqual(
            NotchLayout.wingWidth(for: silentCall, tucked: true),
            NotchLayout.wingWidth(for: recording, tucked: true)
        )
    }

    func testWithoutHousingTheWingsMeetInTheMiddle() {
        let size = NotchLayout.size(for: question, tucked: false, geometry: noNotch)
        XCTAssertEqual(size.width, NotchGeometry.seamGap + 2 * NotchLayout.wingWidth(for: question, tucked: false))
    }

    // The expanded recording stays about as compact as an expanded Dynamic
    // Island, even with the capture indicator's gap in the middle.
    func testEveryMomentStaysCompactOnTheCameraPill() {
        XCTAssertLessThanOrEqual(NotchLayout.size(for: recording, tucked: false, geometry: narrowNotch).width, 300)
        for moment in everyMoment {
            XCTAssertLessThanOrEqual(NotchLayout.size(for: moment, tucked: false, geometry: narrowNotch).width, 365)
        }
    }

    func testOnlyTheSmallOLEDCameraPillIsTreatedAsAPill() {
        XCTAssertTrue(narrowNotch.isCameraPill)
        XCTAssertFalse(wideNotch.isCameraPill)
        XCTAssertFalse(noNotch.isCameraPill)
    }

    func testCanvasHoldsEveryMomentSoTheShapeCanMorphInside() {
        let inline = NotchGeometry(housingWidth: 0, housingHeight: 0, height: 24, inlineBar: true)
        for geometry in [narrowNotch, wideNotch, noNotch, inline] {
            let canvas = NotchLayout.canvasSize(geometry: geometry)
            for moment in everyMoment {
                for (tucked, pastFirstHour) in [(false, false), (true, false), (false, true), (true, true)] {
                    let size = NotchLayout.size(
                        for: moment,
                        tucked: tucked,
                        geometry: geometry,
                        pastFirstHour: pastFirstHour
                    )
                    XCTAssertLessThanOrEqual(size.width, canvas.width, "\(String(describing: moment))")
                    XCTAssertLessThanOrEqual(size.height, canvas.height, "\(String(describing: moment))")
                }
            }
        }
    }

    func testCaptureIndicatorGapOnlyAppliesToCameraPillWhileCapturing() {
        XCTAssertEqual(narrowNotch.centerGap(for: recording), 138)
        XCTAssertEqual(narrowNotch.centerGap(for: .starting(Self.candidate)), 138)
        XCTAssertEqual(narrowNotch.centerGap(for: .callEnded(Self.session)), 138)
        XCTAssertEqual(narrowNotch.centerGap(for: question), 79)
        XCTAssertEqual(narrowNotch.centerGap(for: .saved(next: "Transcribing…")), 79)
        XCTAssertEqual(wideNotch.centerGap(for: recording), 205)
    }

    func testInlineCapsuleFitsInsideTheMenuBar() {
        let inline = NotchGeometry(housingWidth: 0, housingHeight: 0, height: 24, inlineBar: true)
        let size = NotchLayout.size(for: question, tucked: false, geometry: inline)
        XCTAssertEqual(NotchLayout.topInset(for: question, geometry: inline), 1)
        XCTAssertEqual(size.height, 23)
        XCTAssertLessThanOrEqual(size.height, inline.height)
    }
}
