import Foundation

// What the menu bar menu says, as plain values: MenuBarContent draws it and
// the tests read it. It starts with what is happening now, then what needs
// the user, then the last meetings, so the first item is always the one
// someone opening the menu came for. At rest, that's what is still missing
// from the setup.
enum MenuCommand: Hashable, Sendable {
    case fix(MeetingFailure.Fix)
    case record
    case dontRecord
    case start
    case stop
    case keepRecording
    case stopAndRecordOtherCall
    case toggleMicrophone
    case toggleCallAudio
    case tryAgain
    case openMeeting(UUID)
    case openLibrary
    case importMeeting
    case settings
    case help
    case about
    case quit
}

struct MenuItem: Equatable, Sendable {
    let title: String
    // A second, quieter line.
    var detail: String? = nil
    var badge: String? = nil
    // A check mark, for the items that switch something on and off.
    var isOn: Bool? = nil
    // Nil for lines that only tell something.
    var command: MenuCommand? = nil
    var isEnabled = true
}

struct MenuSection: Equatable, Sendable {
    var header: String? = nil
    var items: [MenuItem]
}

struct RecentMeeting: Equatable, Sendable {
    let id: UUID
    let title: String
    let startedAt: Date
    let duration: TimeInterval
    // Finished since the user last looked at it.
    var isNew = false
}

struct MenuContent {
    var phase: RecorderPhase = .idle
    var callEnded = false
    var otherCall: MeetingCandidate?
    var sides = CallSides()
    var microphoneName: String?
    var systemAudio = AccessState.allowed
    var microphoneAccess = AccessState.allowed
    var hasAPIKey = true
    var queue = ProcessingQueue()
    var recent: [RecentMeeting] = []
    var now = Date.now
    var calendar = Calendar.current
    var locale = Locale.current

    var sections: [MenuSection] {
        let first = isLive ? [live, secondCall, setup] : [setup, live]
        return (first + [inProgress, needsAttention, recentMeetings, library, app]).compactMap { $0 }
    }

    // Something that can't wait for the setup. A call that would be recorded
    // without the others can: allowing them comes first.
    private var isLive: Bool {
        switch phase {
        case .prompt: systemAudio != .denied
        case .preparing, .recording, .saving: true
        case .cannotRecord: problem != nil
        case .idle, .saved: false
        }
    }

    // What kept a meeting from being recorded, unless the setup already asks
    // for just that.
    private var problem: CaptureProblem? {
        guard case let .cannotRecord(problem) = phase else { return nil }
        return problem.fix == .allowSystemAudio && systemAudio != .allowed ? nil : problem
    }

    // MARK: - Setup

    // Each line opens its own fix, and is gone once that's done.
    private var setup: MenuSection? {
        var items: [MenuItem] = []
        if systemAudio != .allowed {
            items.append(MenuItem(
                title: "Allow System Audio Recording…",
                detail: "Needed to record everyone else",
                command: .fix(.allowSystemAudio)
            ))
        }
        // Someone who refused the microphone has decided. The menu says so
        // while recording, but doesn't keep asking.
        if microphoneAccess == .notAsked {
            items.append(MenuItem(
                title: "Allow Microphone…",
                detail: "Needed to record your voice",
                command: .fix(.allowMicrophone)
            ))
        }
        if !hasAPIKey {
            items.append(MenuItem(
                title: "Sign In to OpenRouter…",
                detail: "Needed to transcribe recordings",
                command: .fix(.signIn)
            ))
        }
        return items.isEmpty ? nil : MenuSection(header: "Finish Setting Up", items: items)
    }

    // MARK: - Now

    private var live: MenuSection {
        switch phase {
        case let .prompt(candidate):
            return MenuSection(header: Self.shortened(candidate.name), items: [
                MenuItem(title: "Record This Meeting", command: .record),
                MenuItem(title: "Don’t Record", command: .dontRecord),
            ])
        case .preparing:
            return MenuSection(items: [MenuItem(title: "Starting Recording…", isEnabled: false)])
        case let .recording(session):
            let controls = [
                MenuItem(
                    title: "Microphone",
                    detail: sides.microphone.note ?? microphoneName,
                    isOn: sides.microphone.isRecorded,
                    // Only System Settings can switch on a refused one.
                    command: sides.microphone == .notAllowed ? .fix(.allowMicrophone) : .toggleMicrophone
                ),
                MenuItem(
                    title: "Call Audio",
                    detail: sides.callAudio.note,
                    isOn: sides.callAudio.isRecorded || sides.callAudio == .reconnecting,
                    command: sides.callAudio.fix.map(MenuCommand.fix) ?? .toggleCallAudio
                ),
            ]
            if callEnded {
                return MenuSection(header: "\(Self.shortened(session.name)) Has Ended", items: [
                    MenuItem(title: "Stop Recording", command: .stop),
                    MenuItem(title: "Keep Recording", command: .keepRecording),
                ])
            }
            return MenuSection(
                header: session.candidate.isIdentified ? "Recording \(Self.shortened(session.name))" : "Recording",
                items: [MenuItem(title: "Stop Recording", command: .stop)] + controls
            )
        case .saving:
            return MenuSection(items: [MenuItem(title: "Saving Recording…", isEnabled: false)])
        case .idle, .saved, .cannotRecord:
            // macOS asks for what's missing when a recording starts.
            var items = [MenuItem(title: "Start Recording", command: .start)]
            if let problem {
                if let fix = problem.fix { items.insert(MenuItem(title: fix.title, command: .fix(fix)), at: 0) }
                items.insert(MenuItem(title: Self.shortened(problem.shortDetail), isEnabled: false), at: 0)
            }
            return MenuSection(header: problem?.title, items: items)
        }
    }

    private var secondCall: MenuSection? {
        guard phase.isRecording, let otherCall else { return nil }
        let name = Self.shortened(otherCall.name)
        return MenuSection(header: "\(name) Detected", items: [
            MenuItem(title: "Stop and Record \(name)", command: .stopAndRecordOtherCall),
        ])
    }

    // MARK: - Work that goes on by itself

    private var inProgress: MenuSection? {
        guard let running = queue.running else { return nil }
        var items: [MenuItem] = []
        if case let .transcribing(progress) = running.state {
            items.append(MenuItem(title: label(running), detail: "Transcribing", badge: Self.percent(progress)))
        } else {
            items.append(MenuItem(title: label(running), detail: "Writing notes"))
        }
        if queue.queuedCount > 0 {
            items.append(MenuItem(title: "\(queue.queuedCount) More Waiting"))
        }
        for index in items.indices { items[index].command = .openLibrary }
        return MenuSection(header: "In Progress", items: items)
    }

    // MARK: - What only the user can fix

    private static let shownFailures = 3

    private var needsAttention: MenuSection? {
        let failed = queue.failed
        guard !failed.isEmpty else { return nil }
        var items = failed.prefix(Self.shownFailures).map { job in
            MenuItem(title: label(job), detail: job.failure?.reason, command: .openMeeting(job.id))
        }
        if failed.count > Self.shownFailures {
            items.append(MenuItem(title: "\(failed.count - Self.shownFailures) More in the Library", command: .openLibrary))
        }
        // One failure often repeats for every meeting since. Its fix is
        // offered once.
        var fixes: [MeetingFailure.Fix] = []
        for fix in failed.compactMap({ $0.failure?.fix }) where !fixes.contains(fix) {
            // Finish Setting Up already asks for it.
            if fix == .signIn, !hasAPIKey { continue }
            fixes.append(fix)
        }
        items += fixes.map { MenuItem(title: $0.title, command: .fix($0)) }
        // Without a key it could only fail again.
        if hasAPIKey {
            items.append(MenuItem(
                title: failed.count == 1 ? failed[0].failure?.retryTitle ?? "Try Again" : "Try All Again",
                command: .tryAgain
            ))
        }
        return MenuSection(header: "Needs Attention", items: items)
    }

    // MARK: - The last meetings

    private static let shownMeetings = 3

    private var recentMeetings: MenuSection? {
        // While recording, the menu is for the recording.
        guard !phase.isRecording, !recent.isEmpty else { return nil }
        return MenuSection(header: "Recent Meetings", items: recent.prefix(Self.shownMeetings).map { meeting in
            MenuItem(
                title: Self.shortened(meeting.title),
                detail: when(meeting),
                badge: meeting.isNew ? "New" : nil,
                command: .openMeeting(meeting.id)
            )
        })
    }

    private var library: MenuSection {
        MenuSection(items: [
            MenuItem(title: "Meeting Library", command: .openLibrary),
            MenuItem(title: "Import Meeting…", command: .importMeeting),
        ])
    }

    private var app: MenuSection {
        MenuSection(items: [
            MenuItem(title: "Settings…", command: .settings),
            MenuItem(title: "Help", command: .help),
            MenuItem(title: "About Meeting Recorder", command: .about),
            MenuItem(title: "Quit Meeting Recorder", command: .quit),
        ])
    }

    // MARK: - Words

    // A long calendar title would make the whole menu as wide as itself.
    static func shortened(_ title: String, to length: Int = 38) -> String {
        guard title.count > length else { return title }
        return title.prefix(length - 1).trimmingCharacters(in: .whitespaces) + "…"
    }

    static func percent(_ progress: Double) -> String {
        "\(Int(min(max(progress, 0), 1) * 100))%"
    }

    // Only the name is shortened, never the time that tells it apart.
    private func label(_ job: ProcessingJob) -> String {
        let full = job.session.label(now: now, calendar: calendar, locale: locale)
        guard full.count > 38 else { return full }
        let name = job.session.name
        return Self.shortened(name) + full.dropFirst(name.count)
    }

    // "Today, 2:12 PM · 32 min" says today for nothing: the time is enough.
    private func when(_ meeting: RecentMeeting) -> String {
        let day: String
        if calendar.isDate(meeting.startedAt, inSameDayAs: now) {
            day = meeting.startedAt.formatted(
                Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            )
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
                  calendar.isDate(meeting.startedAt, inSameDayAs: yesterday) {
            day = "Yesterday"
        } else {
            day = meeting.startedAt.formatted(
                Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                    .month(.abbreviated).day()
            )
        }
        return [day, MeetingLength.text(meeting.duration)].compactMap { $0 }.joined(separator: " · ")
    }
}

extension ProcessingJob {
    var failure: MeetingFailure? {
        guard case let .failed(message) = state else { return nil }
        return MeetingFailure(message: message)
    }
}
