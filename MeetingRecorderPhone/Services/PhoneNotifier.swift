import Foundation
import UserNotifications

// Tells the user about a meeting while they are somewhere else.
@MainActor
final class PhoneNotifier: NSObject {
    var open: (UUID) -> Void = { _ in }

    private static let pausedID = "paused"
    private let center = UNUserNotificationCenter.current()

    func start() {
        center.delegate = self
    }

    var access: AccessState {
        get async {
            switch await center.notificationSettings().authorizationStatus {
            case .notDetermined: .notAsked
            case .denied: .denied
            default: .allowed
            }
        }
    }

    func ask() async {
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    func finished(_ record: TranscriptRecord) {
        let body = switch record.notesState {
        case .written: "Your notes are ready."
        case .none: "Your transcript is ready."
        case .failed: "The transcript is ready, but the notes couldn’t be written."
        }
        post(record.id.uuidString, title: record.title, body: body)
    }

    func unfinished(_ job: ProcessingJob, _ failure: MeetingFailure) {
        post(job.id.uuidString, title: job.title, body: "It isn’t transcribed yet. \(failure.reason).")
    }

    func ranOutOfTime(_ job: ProcessingJob) {
        post(job.id.uuidString, title: job.title, body: "The recording is saved. Open Meeting Recorder to finish the notes.")
    }

    func paused() {
        post(Self.pausedID, title: "Recording Paused", body: "Something else is using the microphone. If the recording doesn’t go on by itself, open Meeting Recorder.")
    }

    func withdrawPaused() {
        withdraw(Self.pausedID)
    }

    func withdraw(_ meeting: UUID) {
        withdraw(meeting.uuidString)
    }

    private func post(_ id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    private func withdraw(_ id: String) {
        center.removeDeliveredNotifications(withIdentifiers: [id])
    }
}

extension PhoneNotifier: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard let id = UUID(uuidString: response.notification.request.identifier) else { return }
        await opened(id)
    }

    private func opened(_ id: UUID) {
        open(id)
    }
}
