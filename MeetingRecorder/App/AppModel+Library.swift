import AppKit
import UniformTypeIdentifiers

// What people do with their meetings in the library.
extension AppModel {
    // MARK: - Importing

    func presentImportPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = "Choose recordings, videos or transcripts to import."
        panel.prompt = "Import"
        panel.allowedContentTypes = [.audiovisualContent, .plainText]
            + ["md", "markdown"].compactMap { UTType(filenameExtension: $0) }
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in
                for url in urls { self?.importMeeting(from: url) }
            }
        }
    }

    // Files only join the queue, so this works in the middle of a recording.
    func importMeeting(from url: URL) {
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
            let notice = SystemNotice.notImported(name, reason: error.localizedDescription)
            if libraryIsOpen {
                libraryAlert = LibraryAlert(title: notice.title, message: notice.body)
            } else {
                notices.send(notice)
            }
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
            guard Self.canHoldAudio(url) else { throw ProcessingError.unsupportedFile }
            let fileExtension = url.pathExtension.isEmpty ? "m4a" : url.pathExtension
            let copyURL = try store.newRecordingURL(extension: fileExtension, suffix: "import")
            try FileManager.default.copyItem(at: url, to: copyURL)
            return .recording(RecordingArtifacts(combinedURL: copyURL, microphoneURL: nil, systemURL: nil))
        }
    }

    // Anything can be dropped on the window. A file of a type macOS doesn't
    // know gets the benefit of the doubt.
    private static func canHoldAudio(_ url: URL) -> Bool {
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true else { return false }
        guard let type = UTType(filenameExtension: url.pathExtension), !type.isDynamic else { return true }
        return type.conforms(to: .audiovisualContent)
    }

    // MARK: - Reading

    // Ticks an action item in the meeting's own file, so it's ticked in
    // Obsidian too.
    func setTask(_ task: NotesDocument.Task, done: Bool, in record: TranscriptRecord) {
        do {
            replace(try store.setTask(task, done: done, in: record))
        } catch {
            // The notes were changed elsewhere: show them as they are now.
            reloadTranscripts()
        }
    }

    // Copies formatted text, for documents and mail, and the same words as
    // plain text for everything else.
    func copyNotes(_ record: TranscriptRecord) {
        guard record.notesState == .written, let analysis = record.analysis else { return copyTranscript(record) }
        let notes = NotesDocument(markdown: analysis)
        copy(notes.plainText, html: notes.html)
    }

    func copyTranscript(_ record: TranscriptRecord) {
        let transcript = TranscriptDocument(markdown: record.text)
        copy(transcript.plainText, html: transcript.html)
    }

    func copyMarkdown(_ text: String) {
        copy(text, html: nil)
    }

    private func copy(_ text: String, html: String?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if let html {
            // Without its encoding, some apps garble the curly quotes.
            pasteboard.setData(Data("<meta charset=\"utf-8\">\(html)".utf8), forType: .html)
        }
        pasteboard.setString(text, forType: .string)
    }

    // MARK: - Filing

    func moveTranscript(_ record: TranscriptRecord, toFolder folder: String?) {
        attempt("“\(record.title)” couldn’t be moved") {
            try store.move(record, toFolder: folder)
        }
    }

    func renameTranscript(_ record: TranscriptRecord, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != record.title else { return }
        attempt("“\(record.title)” couldn’t be renamed") {
            try store.rename(record, to: title)
        }
    }

    func trashTranscript(_ record: TranscriptRecord) {
        attempt("“\(record.title)” couldn’t be moved to the Trash") {
            try store.trash(record)
            markSeen(record.id)
        }
    }

    @discardableResult
    func createFolder(_ name: String) -> String? {
        attempt("The folder couldn’t be created") {
            try store.createFolder(name)
        }
    }

    @discardableResult
    func renameFolder(_ name: String, to newName: String) -> String? {
        attempt("“\(name)” couldn’t be renamed") {
            try store.renameFolder(name, to: newName)
        }
    }

    func deleteFolder(_ name: String) {
        attempt("“\(name)” couldn’t be deleted") {
            try store.deleteFolder(name)
        }
    }

    @discardableResult
    private func attempt<Result>(_ failure: String, _ action: () throws -> Result) -> Result? {
        defer { reloadTranscripts() }
        do {
            return try action()
        } catch {
            let isNameTaken = (error as? CocoaError)?.code == .fileWriteFileExists
            libraryAlert = LibraryAlert(
                title: failure,
                message: isNameTaken ? "There is already one with this name." : error.localizedDescription
            )
            return nil
        }
    }

    // MARK: - Finder and Obsidian

    func revealTranscripts() {
        try? store.prepareDirectories()
        reveal(store.transcriptsURL)
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    var obsidianVaultURL: URL? {
        settings.obsidianVaultPath.isEmpty ? nil : URL(filePath: settings.obsidianVaultPath)
    }

    var obsidianVaultLinked: Bool {
        guard let vault = obsidianVaultURL else { return false }
        return ObsidianVaultLink.isLinked(vaultRoot: vault, transcriptsURL: store.transcriptsURL)
    }

    func linkObsidianVault(at vaultRoot: URL) throws {
        try store.prepareDirectories()
        _ = try ObsidianVaultLink.link(vaultRoot: vaultRoot, transcriptsURL: store.transcriptsURL)
        settings.obsidianVaultPath = vaultRoot.path
    }

    func unlinkObsidianVault() {
        if let vault = obsidianVaultURL {
            try? ObsidianVaultLink.unlink(vaultRoot: vault, transcriptsURL: store.transcriptsURL)
        }
        settings.obsidianVaultPath = ""
    }

    func openInObsidian(_ record: TranscriptRecord) {
        guard let vault = obsidianVaultURL,
              let url = ObsidianVaultLink.openURL(for: record, vaultRoot: vault)
        else { return }
        NSWorkspace.shared.open(url)
    }
}
