import Foundation

// The notes in iCloud Drive: getting there and back, and noticing what other
// devices change.
@MainActor
final class CloudLibrary: ObservableObject {
    enum State: Equatable, Sendable {
        case off
        case connecting
        case on
        // iCloud Drive is off, or this copy of the app may not use it. Notes
        // stay on this device until that changes.
        case unavailable
        case failed(String)
    }

    enum Problem: LocalizedError {
        case unavailable
        case stillDownloading

        var errorDescription: String? {
            switch self {
            case .unavailable:
                "iCloud Drive isn’t available. Check that you’re signed in to iCloud and iCloud Drive is on."
            case .stillDownloading:
                "Some notes are still in iCloud. Try again once they have been downloaded."
            }
        }
    }

    nonisolated static let container = "iCloud.com.chetangoel.MeetingRecorder"

    @Published private(set) var state = State.off
    // Notes that are in iCloud, but not here yet.
    @Published private(set) var downloading = 0

    // Something in the folder is different. Called a moment after it settles.
    var changed: () -> Void = {}

    private var query: NSMetadataQuery?
    private var observers: [any NSObjectProtocol] = []
    private var pendingChange: Task<Void, Never>?

    // MARK: - On and off

    // Moves the notes that are only on this device to iCloud Drive and returns
    // the store that has them all. Runs at each launch, because notes stay
    // here while iCloud isn't available.
    func connect(_ store: TranscriptStore) async throws -> TranscriptStore {
        state = .connecting
        do {
            let root = store.rootURL
            guard let cloudURL = try await Task.detached(operation: { try Self.bringNotes(from: root) }).value else {
                state = .unavailable
                throw Problem.unavailable
            }
            state = .on
            watch()
            return store.keepingNotes(in: cloudURL)
        } catch {
            if state != .unavailable { state = .failed(error.localizedDescription) }
            throw error
        }
    }

    // Copies all notes back. They stay in iCloud too, for the other devices.
    func disconnect(_ store: TranscriptStore) async throws -> TranscriptStore {
        guard store.isInCloud else {
            state = .off
            return store
        }
        guard downloading == 0 else { throw Problem.stillDownloading }
        let cloudURL = store.transcriptsURL, root = store.rootURL
        try await Task.detached {
            guard LibraryMerge.files(in: cloudURL).allSatisfy(LibraryFiles.isDownloaded) else { throw Problem.stillDownloading }
            _ = try LibraryMerge(
                source: cloudURL,
                destination: TranscriptStore.localTranscriptsURL(in: root),
                files: LibraryFiles(isInCloud: false),
                replaced: Self.replacedNotes(in: root)
            ).run()
        }.value
        stopWatching()
        state = .off
        return store.keepingNotes(in: nil)
    }

    // Looking up the container can take seconds the first time, so it never
    // happens on the main thread.
    private nonisolated static func bringNotes(from root: URL) throws -> URL? {
        guard let container = FileManager.default.url(forUbiquityContainerIdentifier: container) else { return nil }
        // The part of a container that people see in iCloud Drive.
        let notes = container.appending(path: "Documents", directoryHint: .isDirectory)
        let local = TranscriptStore.localTranscriptsURL(in: root)
        let waiting = try LibraryMerge(
            source: local,
            destination: notes,
            files: LibraryFiles(isInCloud: true),
            replaced: replacedNotes(in: root)
        ).run()
        try LibraryMerge.setAside(local, into: root.appending(path: "Before iCloud", directoryHint: .isDirectory), except: waiting)
        return notes
    }

    private nonisolated static func replacedNotes(in root: URL) -> URL {
        root.appending(path: "Replaced Notes", directoryHint: .isDirectory)
    }

    // MARK: - Watching

    private func watch() {
        guard query == nil else { return }
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        query.predicate = NSPredicate(format: "%K LIKE '*.md'", NSMetadataItemFSNameKey)
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: query, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.look() }
            })
        }
        self.query = query
        query.start()
    }

    private func stopWatching() {
        query?.stop()
        query = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        pendingChange?.cancel()
        downloading = 0
    }

    private func look() {
        guard let query else { return }
        query.disableUpdates()
        defer { query.enableUpdates() }
        var missing = 0
        var conflicts: [URL] = []
        for case let item as NSMetadataItem in query.results {
            guard let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL else { continue }
            let status = item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String
            if status != NSMetadataUbiquitousItemDownloadingStatusCurrent {
                // An older version can be read until the new one is here.
                if status == NSMetadataUbiquitousItemDownloadingStatusNotDownloaded { missing += 1 }
                // The iPhone doesn't download by itself.
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            }
            if item.value(forAttribute: NSMetadataUbiquitousItemHasUnresolvedConflictsKey) as? Bool == true {
                conflicts.append(url)
            }
        }
        if downloading != missing { downloading = missing }

        pendingChange?.cancel()
        pendingChange = Task { [conflicts] in
            // Changes come in bursts.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            if !conflicts.isEmpty {
                await Task.detached { conflicts.forEach(Self.keepBothVersions) }.value
            }
            changed()
        }
    }

    private nonisolated static func keepBothVersions(of url: URL) {
        let files = LibraryFiles(isInCloud: true)
        guard let current = try? files.read(url) else { return }
        for version in NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? [] {
            guard let text = try? String(contentsOf: version.url, encoding: .utf8) else { continue }
            if text != current {
                let date = version.modificationDate ?? .now
                guard let other = OtherVersion.note(from: text, of: url, date: date) else { continue }
                let copy = url.deletingLastPathComponent().appending(path: other.name)
                if !FileManager.default.fileExists(atPath: copy.path) {
                    guard (try? files.write(other.text, to: copy)) != nil else { continue }
                }
            }
            version.isResolved = true
            try? version.remove()
        }
    }
}
