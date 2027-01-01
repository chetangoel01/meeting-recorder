import SwiftUI

enum NoteTab: String, CaseIterable {
    case notes = "Notes"
    case transcript = "Transcript"
}

// What the sidebar leads to.
enum LibraryPlace: Hashable {
    case meetings(LibraryScope)
    case days
}

// What the library window shows and asks. It lives outside the window, so
// the app's menus can act on the meeting that is open in it.
@MainActor
final class LibraryState: ObservableObject {
    // Something the user types a name for.
    enum Naming: Equatable {
        // With a meeting that moves into the folder once it's there.
        case newFolder(for: TranscriptRecord?)
        case folder(String)
        case meeting(TranscriptRecord)

        var title: String {
            switch self {
            case .newFolder: "New Folder"
            case .folder: "Rename Folder"
            case .meeting: "Rename Meeting"
            }
        }

        var prompt: String {
            switch self {
            case .newFolder, .folder: "Folder name"
            case .meeting: "Title"
            }
        }

        var action: String {
            switch self {
            case .newFolder: "Create"
            case .folder, .meeting: "Rename"
            }
        }

        var message: String {
            switch self {
            case .newFolder(for: nil): "Folders are in the sidebar, and on disk beside your meetings."
            case let .newFolder(for: meeting?): "“\(meeting.title)” moves into the new folder."
            case .folder, .meeting: ""
            }
        }

        fileprivate var currentName: String {
            switch self {
            case .newFolder: ""
            case let .folder(name): name
            case let .meeting(record): record.title
            }
        }
    }

    @Published private(set) var place = LibraryPlace.meetings(.all)
    // The meeting the keys and the menus act on. It lies open only while it is
    // read: in the feed it is a marked row.
    @Published var selection: UUID?
    @Published private(set) var isReading = false
    // Any moment of the week that Days shows.
    @Published var week = Date.now
    // The sound of the open meeting, when it was kept.
    @Published private(set) var player: RecordingPlayer?
    @Published var search = ""
    @Published var tab = NoteTab.notes
    // The window is too narrow for the transcript beside the notes.
    @Published var switchesTabs = false
    // Bumped to put the cursor in the search field.
    @Published private(set) var searchRequest = 0

    @Published private(set) var naming = Naming.newFolder(for: nil)
    @Published var name = ""
    @Published var isNaming = false
    @Published private(set) var folderToDelete = ""
    @Published var isDeletingFolder = false

    var scope: LibraryScope {
        if case let .meetings(scope) = place { scope } else { .all }
    }

    func show(_ place: LibraryPlace) {
        // Days starts at this week, and not where it was left last month.
        if place == .days, self.place != .days { week = .now }
        self.place = place
        selection = nil
        close()
    }

    func open(_ meeting: UUID) {
        selection = meeting
        isReading = true
    }

    // Back to where the meeting was opened from.
    func close() {
        isReading = false
        // A week marks no meeting, and the menus must not act on one that
        // can't be seen.
        if place == .days { selection = nil }
        listen(to: nil)
    }

    // What someone looks for is in the feed.
    func searchChanged() {
        guard !search.isEmpty else { return }
        if place == .days { place = .meetings(.all) }
        close()
        selection = nil
    }

    func listen(to recording: URL?) {
        player?.pause()
        player = nil
        guard let recording else { return }
        // Its page is drawn first, and the bar comes when there is a picture.
        let player = RecordingPlayer()
        self.player = player
        Task { await player.load(recording) }
    }

    // Never while something is recorded: the recording would hear it.
    func togglePlaying(in model: AppModel) {
        guard let player, player.isReady else { return }
        if player.isPlaying { player.pause() } else if !model.isCapturing { player.play() }
    }

    // Goes to a moment of the meeting and plays from there.
    func play(from time: TimeInterval, in model: AppModel) {
        guard let player, player.isReady else { return }
        player.seek(to: time / player.duration)
        if !player.isPlaying, !model.isCapturing { player.play() }
    }

    func focusSearch() {
        searchRequest += 1
    }

    func askForName(of naming: Naming) {
        self.naming = naming
        name = naming.currentName
        isNaming = true
    }

    func askToDelete(folder: String) {
        folderToDelete = folder
        isDeletingFolder = true
    }
}

// MARK: - Taking a meeting away

extension LibraryState {
    // The next meeting takes the place of one that goes, so the Delete key can
    // be pressed again.
    func trash(_ record: TranscriptRecord, from model: AppModel) {
        let next = neighbor(of: record.id, in: model)
        // Otherwise it would go on playing from the Trash.
        if selection == record.id { listen(to: nil) }
        model.trashTranscript(record)
        if selection == record.id { select(next) }
    }

    func trash(_ job: ProcessingJob, from model: AppModel) {
        let next = neighbor(of: job.id, in: model)
        model.trashUnfinished(job)
        if selection == job.id, model.processingQueue.job(job.id) == nil { select(next) }
    }

    func removeKeepingAudio(_ job: ProcessingJob, from model: AppModel) {
        let next = neighbor(of: job.id, in: model)
        model.removeKeepingAudio(job)
        if selection == job.id, model.processingQueue.job(job.id) == nil { select(next) }
    }

    private func select(_ next: UUID?) {
        selection = next
        if next == nil { close() }
    }

    private func neighbor(of meeting: UUID, in model: AppModel) -> UUID? {
        MeetingList(records: model.transcripts, queue: model.processingQueue, scope: scope, search: search)
            .neighbor(of: meeting)
    }
}
