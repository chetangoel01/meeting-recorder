import Foundation
import UIKit
import UniformTypeIdentifiers

// What people do with their meetings.
extension PhoneModel {
    // Right after something the person did, so the list answers at once.
    func reload() {
        reloads += 1
        transcripts = store.loadTranscripts()
        folders = store.folders()
    }

    // For everything that happens by itself. Reading many meetings takes
    // longer than a frame, and something may be moving.
    func reloadInBackground() async {
        let earlier = reloading
        let task = Task {
            // One after the other, so an older list never replaces a newer one.
            await earlier?.value
            var count: Int
            repeat {
                count = reloads
                let library = await Self.library(in: store)
                guard count == reloads else { continue }
                transcripts = library.transcripts
                folders = library.folders
            } while count != reloads
        }
        reloading = task
        await task.value
    }

    @concurrent
    private nonisolated static func library(
        in store: TranscriptStore
    ) async -> (transcripts: [TranscriptRecord], folders: [String]) {
        (store.loadTranscripts(), store.folders())
    }

    func markSeen(_ id: UUID) {
        notifier.withdraw(id)
        if newMeetings.contains(id) { newMeetings.remove(id) }
    }

    // MARK: - iCloud

    // A meeting that is being written would end up in the old place.
    var canMoveNotes: Bool {
        !isMovingNotes && queue.running == nil && rewritingNotes.isEmpty
    }

    func connectToCloud() {
        moveNotes { try await self.cloud.connect(self.store) }
    }

    func setSyncsNotes(_ isOn: Bool) {
        guard canMoveNotes, isOn != settings.syncsNotes else { return }
        settings.syncsNotes = isOn
        if isOn { return connectToCloud() }
        moveNotes {
            try await self.cloud.disconnect(self.store)
        } failed: {
            // The notes that couldn't be copied back are still in iCloud.
            self.settings.syncsNotes = true
        }
    }

    private func moveNotes(
        _ move: @escaping () async throws -> TranscriptStore,
        failed: @escaping () -> Void = {}
    ) {
        isMovingNotes = true
        cloudProblem = nil
        cloud.changed = { [weak self] in Task { await self?.reloadInBackground() } }
        Task {
            do {
                store = try await move()
                try? store.prepareDirectories()
            } catch {
                cloudProblem = error.localizedDescription
                failed()
            }
            await reloadInBackground()
            isMovingNotes = false
            runQueue()
        }
    }

    // MARK: - Importing

    // Files from the Files app or another app's share sheet. The access they
    // come with ends with this call, so they are copied first.
    func importMeeting(from url: URL) {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer {
            if isScoped { url.stopAccessingSecurityScopedResource() }
            // What another app hands over is a copy that nobody else removes.
            if url.pathComponents.contains("Inbox") { try? FileManager.default.removeItem(at: url) }
        }
        let name = url.deletingPathExtension().lastPathComponent
        let kind = ImportKind.classify(url)
        let session = RecordingSession(
            candidate: MeetingCandidate(
                id: kind == .transcript ? "import:text" : "import:audio",
                appName: kind == .transcript ? "Imported transcript" : "Imported recording",
                bundleIdentifier: nil,
                processIdentifier: nil,
                trigger: .manual,
                fileName: name
            ),
            startedAt: (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .now
        )
        do {
            enqueue(ProcessingJob(session: session, source: try importedSource(url, kind: kind, title: name)))
        } catch {
            alert = PhoneAlert(title: "“\(name)” Wasn’t Imported", message: error.localizedDescription)
        }
    }

    private func importedSource(_ url: URL, kind: ImportKind, title: String) throws -> ProcessingJob.Source {
        switch kind {
        case .transcript:
            let text = (try? String(contentsOf: url, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { throw ProcessingError.unreadableTranscript }
            return .transcript(title: title, text: text)
        case .audio:
            if let type = UTType(filenameExtension: url.pathExtension), !type.isDynamic {
                guard type.conforms(to: .audiovisualContent) else { throw ProcessingError.unsupportedFile }
            }
            let fileExtension = url.pathExtension.isEmpty ? "m4a" : url.pathExtension
            let copy = try store.newRecordingURL(extension: fileExtension, suffix: "import")
            try FileManager.default.copyItem(at: url, to: copy)
            return .recording(RecordingArtifacts(combinedURL: copy, microphoneURL: nil, systemURL: nil))
        }
    }

    // MARK: - Copying

    // Formatted text for documents and mail, plain text for everything else.
    func copyNotes(_ record: TranscriptRecord) {
        let notes = NotesDocument(markdown: record.readableNotes)
        copy(notes.plainText, html: notes.html, of: record)
    }

    func copyTranscript(_ record: TranscriptRecord) {
        let transcript = TranscriptDocument(markdown: record.text)
        copy(transcript.plainText, html: transcript.html, of: record)
    }

    private func copy(_ text: String, html: String, of record: TranscriptRecord) {
        UIPasteboard.general.items = [[
            UTType.html.identifier: Data("<meta charset=\"utf-8\">\(html)".utf8),
            UTType.utf8PlainText.identifier: text,
        ]]
        copied = record.id
        UIAccessibility.post(notification: .announcement, argument: "Copied")
        showingCopied?.cancel()
        showingCopied = Task {
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { copied = nil }
        }
    }

    // MARK: - Filing

    func move(_ record: TranscriptRecord, toFolder folder: String?) {
        attempt("“\(record.title)” Couldn’t Be Moved") { try store.move(record, toFolder: folder) }
    }

    func rename(_ record: TranscriptRecord, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != record.title else { return }
        attempt("“\(record.title)” Couldn’t Be Renamed") { try store.rename(record, to: title) }
    }

    func setOwnNotes(_ text: String, in record: TranscriptRecord) {
        let text = Self.trimmed(text)
        guard text != record.ownNotes else { return }
        attempt("Your Notes Couldn’t Be Saved") {
            guard var note = store.note(for: record) else { throw CocoaError(.fileReadCorruptFile) }
            note.ownNotes = text
            return try store.update(record, with: note)
        }
    }

    // Into the meeting's own file. Only this meeting is read again: a tap on a
    // box is answered in the same frame.
    func setTask(_ task: NotesDocument.Task, done: Bool, in record: TranscriptRecord) {
        do {
            let changed = try store.setTask(task, done: done, in: record)
            reloads += 1
            if let index = transcripts.firstIndex(where: { $0.id == record.id }) { transcripts[index] = changed }
        } catch {
            alert = PhoneAlert(title: "That Couldn’t Be Saved", message: error.localizedDescription)
            reload()
        }
    }

    func delete(_ record: TranscriptRecord) {
        attempt("“\(record.title)” Couldn’t Be Deleted") {
            try store.trash(record)
            if let audio = record.audioURL { try? FileManager.default.removeItem(at: audio) }
            markSeen(record.id)
        }
    }

    // An unfinished meeting is its recording.
    func delete(_ job: ProcessingJob) {
        guard queue.canRemove(job.id) else { return }
        for url in job.audioURLs { try? FileManager.default.removeItem(at: url) }
        queue.remove(job.id)
        notifier.withdraw(job.id)
        saveQueue()
    }

    @discardableResult
    func createFolder(_ name: String) -> String? {
        attempt("The Folder Couldn’t Be Created") { try store.createFolder(name) }
    }

    @discardableResult
    func renameFolder(_ name: String, to newName: String) -> String? {
        attempt("“\(name)” Couldn’t Be Renamed") { try store.renameFolder(name, to: newName) }
    }

    // Its meetings move to Unfiled.
    func deleteFolder(_ name: String) {
        attempt("“\(name)” Couldn’t Be Deleted") { try store.deleteFolder(name) }
    }

    @discardableResult
    private func attempt<Result>(_ failure: String, _ action: () throws -> Result) -> Result? {
        defer { reload() }
        do {
            return try action()
        } catch {
            let isNameTaken = (error as? CocoaError)?.code == .fileWriteFileExists
            alert = PhoneAlert(
                title: failure,
                message: isNameTaken ? "There is already one with this name." : error.localizedDescription
            )
            return nil
        }
    }
}
