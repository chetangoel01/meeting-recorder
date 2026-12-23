import EventKit
import Foundation

@MainActor
final class CalendarMeetingMonitor {
    typealias Handler = @MainActor (MeetingCandidate) -> Void
    typealias EndedHandler = @MainActor (String) -> Void

    // Nobody joined: the question about a meeting without a call goes away
    // this long after its start.
    private static let questionLifetime: TimeInterval = 10 * 60

    private let eventStore = EKEventStore()
    private let handler: Handler
    private let endedHandler: EndedHandler
    private var timer: Timer?
    private var promptedEventIdentifiers: Set<String> = []
    // When each open question goes away, by candidate id.
    private var questions: [String: Date] = [:]

    init(handler: @escaping Handler, endedHandler: @escaping EndedHandler = { _ in }) {
        self.handler = handler
        self.endedHandler = endedHandler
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

            let candidate = MeetingCandidate(
                id: "calendar:\(eventID)",
                appName: provider,
                bundleIdentifier: nil,
                processIdentifier: nil,
                trigger: .calendar,
                event: Self.matched(event)
            )
            questions[candidate.id] = min(event.endDate, event.startDate.addingTimeInterval(Self.questionLifetime))
            handler(candidate)
        }

        for (id, end) in questions where end <= now {
            questions[id] = nil
            endedHandler(id)
        }

        let liveIDs = Set(events.map(Self.stableIdentifier(for:)))
        promptedEventIdentifiers = promptedEventIdentifiers.filter { liveIDs.contains($0) }
    }

    // The event a call that starts now belongs to, so the question, the
    // recording and the notes all carry its name from the beginning.
    func eventStarting(near now: Date) -> MatchedCalendarEvent? {
        let events = possibleMeetings(from: now, to: now.addingTimeInterval(CalendarMatch.earliestJoin))
        return CalendarMatch.index(startingNear: now, in: events.map(Self.slot)).map { Self.matched(events[$0]) }
    }

    // The event that best fits a finished recording, for the ones that had
    // no name while they were running.
    func eventMatching(start: Date, end: Date) -> MatchedCalendarEvent? {
        let events = possibleMeetings(from: start, to: end)
        return CalendarMatch.index(overlapping: start, end, in: events.map(Self.slot)).map { Self.matched(events[$0]) }
    }

    // Leaves out what can't be the call: declined invitations and blocks
    // marked free (focus time, reminders).
    private func possibleMeetings(from start: Date, to end: Date) -> [EKEvent] {
        guard authorizationStatus == .fullAccess else { return [] }
        let predicate = eventStore.predicateForEvents(
            withStart: start.addingTimeInterval(-10 * 60),
            end: max(end, start.addingTimeInterval(60)),
            calendars: nil
        )
        return eventStore.events(matching: predicate).filter { event in
            !event.isAllDay
                && event.status != .canceled
                && event.availability != .free
                && event.startDate != nil
                && event.endDate != nil
                && !Self.currentUserDeclined(event)
        }
    }

    private static func slot(_ event: EKEvent) -> CalendarSlot {
        CalendarSlot(start: event.startDate, end: event.endDate, isMeeting: looksLikeMeeting(event))
    }

    private static func matched(_ event: EKEvent) -> MatchedCalendarEvent {
        let attendees = (event.attendees ?? [])
            .filter { $0.participantType == .person && !$0.isCurrentUser }
            .compactMap { $0.name ?? $0.url.absoluteString.replacingOccurrences(of: "mailto:", with: "") }
        return MatchedCalendarEvent(
            // Every occurrence of a repeating event has the same identifier.
            id: "\(stableIdentifier(for: event)):\(Int(event.startDate.timeIntervalSince1970))",
            title: event.title?.isEmpty == false ? event.title! : "Meeting",
            attendees: attendees,
            calendarName: event.calendar?.title
        )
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
