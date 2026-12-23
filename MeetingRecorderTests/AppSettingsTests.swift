import XCTest
@testable import MeetingRecorder

@MainActor
final class AppSettingsTests: XCTestCase {
    private let suite = "AppSettingsTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite)!

    override func tearDown() {
        UserDefaults.standard.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testMicrophoneSelectionRoundTripsThroughDefaults() {
        XCTAssertEqual(AppSettings(defaults: defaults).microphoneID, "")
        AppSettings(defaults: defaults).microphoneID = "AppleUSBAudioEngine:C270"
        XCTAssertEqual(AppSettings(defaults: defaults).microphoneID, "AppleUSBAudioEngine:C270")
    }

    func testUnattachedMicrophoneFallsBackToDefault() {
        XCTAssertNil(ScreenAudioRecorder.resolveMicrophone(preferredID: ""))
        XCTAssertNil(ScreenAudioRecorder.resolveMicrophone(preferredID: "no-such-device"))
    }

    func testOverlayDefaultsOnOnlyWithACameraHousing() {
        XCTAssertTrue(AppSettings(defaults: defaults, hasCameraHousing: true).showsNotchOverlay)
        XCTAssertFalse(AppSettings(defaults: defaults, hasCameraHousing: false).showsNotchOverlay)
    }

    func testMeetingsStayNewAfterARestart() {
        let id = UUID()
        XCTAssertEqual(AppSettings(defaults: defaults).newMeetings, [])
        AppSettings(defaults: defaults).newMeetings = [id]
        XCTAssertEqual(AppSettings(defaults: defaults).newMeetings, [id])
    }
}
