@preconcurrency import ActivityKit

// Shows the recording as a Live Activity, on the Lock Screen and in the
// Dynamic Island.
@MainActor
final class RecordingActivityPresenter {
    private var activity: Activity<RecordingActivityAttributes>?

    static var isAllowed: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    func start(_ state: RecordingActivityAttributes.ContentState) async throws {
        activity = try await Self.request(state)
    }

    // It waits for the system, so not on the main thread.
    @concurrent
    private nonisolated static func request(
        _ state: RecordingActivityAttributes.ContentState
    ) async throws -> Activity<RecordingActivityAttributes> {
        try Activity.request(
            attributes: RecordingActivityAttributes(),
            content: ActivityContent(state: state, staleDate: nil),
            pushType: nil
        )
    }

    func update(_ state: RecordingActivityAttributes.ContentState) async {
        await activity?.update(ActivityContent(state: state, staleDate: nil))
    }

    func end() async {
        let ended = activity
        activity = nil
        await ended?.end(nil, dismissalPolicy: .immediate)
    }

    // One from before the app quit has nothing behind it.
    func endLeftovers() async {
        for leftover in Activity<RecordingActivityAttributes>.activities where leftover.id != activity?.id {
            await leftover.end(nil, dismissalPolicy: .immediate)
        }
    }
}
