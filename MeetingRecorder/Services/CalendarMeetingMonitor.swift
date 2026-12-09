import EventKit
import Foundation

struct MatchedCalendarEvent: Equatable, Sendable {
    let title: String
    let attendees: [String]
    let calendarName: String?
}

@MainActor
final class CalendarMeetingMonitor {
    typealias Handler = @MainActor (MeetingCandidate) -> Void

    private let eventStore = EKEventStore()
    private let handler: Handler
    private var timer: Timer?
    private var promptedEventIdentifiers: Set<String> = []

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    var authorizationStatus: EKAuthorizationStatus {
        EKEventStore.authorizationStatus(for: .event)
    }

    func requestAccessAndStart() async -> Bool {
        do {
            let granted: Bool
            switch authorizationStatus {
            case .fullAccess:
                granted = true
            case .notDetermined, .writeOnly:
                granted = try await eventStore.requestFullAccessToEvents()
            default:
                granted = false
            }
            if granted { start() }
            return granted
        } catch {
            return false
        }
    }

    func start() {
        guard timer == nil, authorizationStatus == .fullAccess else { return }
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func poll(now: Date = .now) {
        let start = now.addingTimeInterval(-5 * 60)
        let end = now.addingTimeInterval(15 * 60)
        let predicate = eventStore.predicateForEvents(withStart: start, end: end, calendars: nil)
        let events = eventStore.events(matching: predicate)

        for event in events {
            guard !event.isAllDay,
                  event.status != .canceled,
                  event.startDate.timeIntervalSince(now) <= 2 * 60,
                  event.endDate > now,
                  let provider = Self.providerName(for: event)
            else {
                continue
            }

            let eventID = Self.stableIdentifier(for: event)
            guard promptedEventIdentifiers.insert(eventID).inserted else { continue }

            handler(
                MeetingCandidate(
                    id: "calendar:\(eventID)",
                    appName: event.title?.isEmpty == false ? event.title! : provider,
                    bundleIdentifier: nil,
                    processIdentifier: nil,
                    trigger: .calendar
                )
            )
        }

        let liveIDs = Set(events.map(Self.stableIdentifier(for:)))
        promptedEventIdentifiers = promptedEventIdentifiers.filter { liveIDs.contains($0) }
    }

    // Finds the calendar event that best overlaps a finished recording so the
    // saved note can carry a real meeting title and attendee list. Works even
    // when calendar backup prompts are disabled, as long as access is granted.
    func eventMatching(start: Date, end: Date) -> MatchedCalendarEvent? {
        guard authorizationStatus == .fullAccess else { return nil }
        let predicate = eventStore.predicateForEvents(
            withStart: start.addingTimeInterval(-10 * 60),
            end: end,
            calendars: nil
        )

        // Skip events that can't be the call: declined invitations and
        // blocks marked free (focus time, reminders). Among the rest, an
        // event with a meeting link or other attendees beats a solo block
        // that merely overlaps more, so lunch doesn't title the standup.
        let candidates = eventStore.events(matching: predicate)
            .filter { event in
                !event.isAllDay
                    && event.status != .canceled
                    && event.availability != .free
                    && !Self.currentUserDeclined(event)
                    && overlap(of: event, start: start, end: end) > 0
            }
        let meetingLike = candidates.filter { Self.looksLikeMeeting($0) }
        let best = (meetingLike.isEmpty ? candidates : meetingLike)
            .max { lhs, rhs in
                overlap(of: lhs, start: start, end: end) < overlap(of: rhs, start: start, end: end)
            }
        guard let best else { return nil }

        let attendees = (best.attendees ?? [])
            .filter { $0.participantType == .person && !$0.isCurrentUser }
            .compactMap { $0.name ?? $0.url.absoluteString.replacingOccurrences(of: "mailto:", with: "") }
        return MatchedCalendarEvent(
            title: best.title?.isEmpty == false ? best.title! : "Meeting",
            attendees: attendees,
            calendarName: best.calendar?.title
        )
    }

    private func overlap(of event: EKEvent, start: Date, end: Date) -> TimeInterval {
        guard let eventStart = event.startDate, let eventEnd = event.endDate else { return 0 }
        return max(0, min(end, eventEnd).timeIntervalSince(max(start, eventStart)))
    }

    static func looksLikeMeeting(_ event: EKEvent) -> Bool {
        providerName(for: event) != nil
            || (event.attendees ?? []).contains { $0.participantType == .person && !$0.isCurrentUser }
    }

    static func currentUserDeclined(_ event: EKEvent) -> Bool {
        (event.attendees ?? []).contains { $0.isCurrentUser && $0.participantStatus == .declined }
    }

    static func stableIdentifier(for event: EKEvent) -> String {
        if let identifier = event.eventIdentifier, !identifier.isEmpty {
            return identifier
        }
        return "\(event.title ?? "Meeting"):\(event.startDate.timeIntervalSince1970)"
    }

    static func providerName(for event: EKEvent) -> String? {
        let fields = [event.url?.absoluteString, event.location, event.notes]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")

        if fields.contains("meet.google.com") { return "Google Meet" }
        if fields.contains("zoom.us") { return "Zoom" }
        if fields.contains("teams.microsoft.com") || fields.contains("teams.live.com") {
            return "Microsoft Teams"
        }
        if fields.contains("webex.com") { return "Webex" }
        if fields.contains("facetime") { return "FaceTime" }
        return nil
    }
}
