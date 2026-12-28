import XCTest
@testable import MeetingRecorder

final class RecordingStatusTests: XCTestCase {
    // What the app sets, the control reads.
    func testTheControlSeesWhetherAMeetingIsRecorded() {
        defer { RecordingStatus.set(false) }
        XCTAssertFalse(RecordingStatus.isRecording())
        RecordingStatus.set(true)
        XCTAssertTrue(RecordingStatus.isRecording())
        RecordingStatus.set(false)
        XCTAssertFalse(RecordingStatus.isRecording())
    }
}
