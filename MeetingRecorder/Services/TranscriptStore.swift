import CryptoKit
import Foundation

struct MeetingNote: Sendable {
    var id: UUID
    var title: String
    var sourceApplication: String
    var startedAt: Date
    var duration: TimeInterval
    var cost: Double?
    var audioFilename: String?
    var analysisMarkdown: String?
    var transcriptMarkdown: String
    var transcriptFilename: String?
    var attendees: [String] = []
    // What the person typed during the meeting, word for word.
    var ownNotes: String?

    static let ownNotesHeading = "## My notes"

    // The note file carries frontmatter, the title, and the analysis; the
    // transcript lives in a sibling file referenced by `transcript:` so notes
    // stay readable (in the app and in Obsidian) without a wall of dialogue.
    func renderedNote() -> String {
        var frontmatter = [
            "id: \(id.uuidString)",
            "title: \(Self.yamlQuoted(title))",
            "source: \(Self.yamlQuoted(sourceApplication))",
            "recorded: \(Self.isoString(from: startedAt))",
            "duration_seconds: \(Int(duration.rounded()))",
        ]
        if let cost {
            frontmatter.append(String(format: "openrouter_cost_usd: %.4f", cost))
        }
        if !attendees.isEmpty {
            // A YAML list, so names containing commas ("Doe, Jane") survive
            // and Obsidian shows the property as a list.
            frontmatter.append("attendees:")
            frontmatter.append(contentsOf: attendees.map { "  - \(Self.yamlQuoted($0))" })
        }
        if let audioFilename {
            frontmatter.append("audio: \(Self.yamlQuoted(audioFilename))")
        }
        if let transcriptFilename {
            frontmatter.append("transcript: \(Self.yamlQuoted(transcriptFilename))")
        }
        // Says that the heading below is ours, and not one a model wrote.
        if ownNotes != nil { frontmatter.append("own_notes: true") }

        var body = "# \(Self.singleLine(title))\n"
        if let analysisMarkdown, !analysisMarkdown.isEmpty {
            body += "\n\(analysisMarkdown.trimmingCharacters(in: .whitespacesAndNewlines))\n"
        }
        if let ownNotes {
            let lines = ownNotes.components(separatedBy: "\n").map { line in
                line.trimmingCharacters(in: .whitespaces) == Self.ownNotesHeading ? "My notes" : line
            }
            body += "\n\(Self.ownNotesHeading)\n\n\(lines.joined(separator: "\n"))\n"
        }
        if let transcriptFilename {
            body += "\n[Transcript](\(transcriptFilename))\n"
        } else {
            body += "\n## Transcript\n\n\(transcriptMarkdown.trimmingCharacters(in: .whitespacesAndNewlines))\n"
        }

        return "---\n\(frontmatter.joined(separator: "\n"))\n---\n\n\(body)"
    }

    func renderedTranscript() -> String {
        transcriptMarkdown.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    static func parse(_ text: String, fileURL: URL, fallbackDate: Date) -> MeetingNote {
        var fields: [String: String] = [:]
        var lists: [String: [String]] = [:]
        var body = text

        if text.hasPrefix("---\n"),
           let closeRange = text.range(of: "\n---\n", range: text.index(text.startIndex, offsetBy: 4)..<text.endIndex) {
            let header = text[text.index(text.startIndex, offsetBy: 4)..<closeRange.lowerBound]
            body = String(text[closeRange.upperBound...])
            var lastKey: String?
            for line in header.split(separator: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("- "), let key = lastKey {
                    lists[key, default: []].append(Self.yamlUnquoted(String(trimmed.dropFirst(2))))
                    continue
                }
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                fields[key] = Self.yamlUnquoted(value)
                lastKey = key
            }
        }

        // Attendees are a YAML list now; notes from older versions stored one
        // comma-joined string.
        let attendees = lists["attendees"]
            ?? fields["attendees"].map { $0.components(separatedBy: ", ").filter { !$0.isEmpty } }
            ?? []

        let title = fields["title"]
            ?? body.split(separator: "\n").first { $0.hasPrefix("# ") }.map { String($0.dropFirst(2)) }
            ?? fileURL.deletingPathExtension().lastPathComponent

        let ownNotes = fields["own_notes"] == "true" ? takeOwnNotes(from: &body) : nil
        let (analysis, inlineTranscript) = splitBody(body, hasTranscriptSibling: fields["transcript"] != nil)

        return MeetingNote(
            id: fields["id"].flatMap(UUID.init(uuidString:)) ?? Self.stableID(for: fileURL),
            title: title,
            sourceApplication: fields["source"] ?? "Meeting",
            startedAt: fields["recorded"].flatMap(Self.isoDate(from:)) ?? fallbackDate,
            duration: fields["duration_seconds"].flatMap(TimeInterval.init) ?? 0,
            cost: fields["openrouter_cost_usd"].flatMap(Double.init),
            audioFilename: fields["audio"],
            analysisMarkdown: analysis,
            transcriptMarkdown: inlineTranscript,
            transcriptFilename: fields["transcript"],
            attendees: attendees,
            ownNotes: ownNotes
        )
    }

    // They stand between the analysis and the link to the transcript.
    private static func takeOwnNotes(from body: inout String) -> String? {
        var lines = body.components(separatedBy: "\n")
        guard let start = lines.lastIndex(where: { $0.trimmingCharacters(in: .whitespaces) == ownNotesHeading }) else {
            return nil
        }
        let end = lines.lastIndex { $0.hasPrefix("[Transcript](") }.flatMap { $0 > start ? $0 : nil } ?? lines.endIndex
        let text = lines[(start + 1)..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        lines.removeSubrange(start..<end)
        body = lines.joined(separator: "\n")
        return text.isEmpty ? nil : text
    }

    // YAML double-quoted scalar. Newlines become spaces: a title is one line.
    static func yamlQuoted(_ value: String) -> String {
        let escaped = singleLine(value)
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    static func yamlUnquoted(_ value: String) -> String {
        guard value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") else {
            return value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        var result = ""
        var escaping = false
        for character in value.dropFirst().dropLast() {
            if escaping {
                result.append(character)
                escaping = false
            } else if character == "\\" {
                escaping = true
            } else {
                result.append(character)
            }
        }
        if escaping { result.append("\\") }
        return result
    }

    static func singleLine(_ value: String) -> String {
        value.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    // Old flat notes carry no frontmatter id; hash the filename into a stable
    // UUID so list selection survives reloads without rewriting user files.
    static func stableID(for fileURL: URL) -> UUID {
        let digest = SHA256.hash(data: Data(fileURL.lastPathComponent.utf8))
        let bytes = Array(digest.prefix(16))
        return NSUUID(uuidBytes: bytes) as UUID
    }

    private static func splitBody(_ body: String, hasTranscriptSibling: Bool) -> (analysis: String?, transcript: String) {
        if hasTranscriptSibling {
            // Two-file notes hold only the title, the analysis, and a link to
            // the transcript. Everything between the title and that link is
            // analysis, whatever shape a customized prompt gave it — and an
            // analysis heading such as "## Transcript highlights" is content,
            // not a transcript boundary.
            var lines = body.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
            if lines.first?.hasPrefix("# ") == true { lines.removeFirst() }
            let analysis = lines
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("[Transcript](") }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (analysis.isEmpty ? nil : analysis, "")
        }

        // Legacy single-file notes: the transcript follows a line that is
        // exactly "## Transcript".
        var transcript = ""
        var head = body
        let lines = body.components(separatedBy: "\n")
        if let index = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "## Transcript" }) {
            transcript = lines[(index + 1)...].joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            head = lines[..<index].joined(separator: "\n")
        }

        head = head.trimmingCharacters(in: .whitespacesAndNewlines)
        if head.hasPrefix("# "), let newline = head.firstIndex(of: "\n") {
            head = String(head[head.index(after: newline)...])
        } else if head.hasPrefix("# ") {
            head = ""
        }
        // Old notes put "- Recorded:" metadata bullets here; they are covered
        // by frontmatter now, so only heading-led content counts as analysis.
        let analysis = head.trimmingCharacters(in: .whitespacesAndNewlines)
        guard analysis.hasPrefix("##") else { return (nil, transcript) }
        return (analysis, transcript)
    }

    static func isoString(from date: Date) -> String {
        date.formatted(.iso8601)
    }

    static func isoDate(from string: String) -> Date? {
        try? Date(string, strategy: .iso8601)
    }
}

struct TranscriptStore: Sendable {
    static let transcriptSuffix = ".transcript.md"

    // Recordings and the queue always stay on this device.
    let rootURL: URL
    // The notes, in the same place or in iCloud Drive.
    let transcriptsURL: URL
    private let files: LibraryFiles

    init(rootURL: URL? = nil, cloudURL: URL? = nil) {
        let root: URL
        if let rootURL {
            root = rootURL
        } else {
            let applicationSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first!
            root = applicationSupport.appending(path: "Meeting Recorder", directoryHint: .isDirectory)
        }
        self.rootURL = root
        transcriptsURL = cloudURL ?? Self.localTranscriptsURL(in: root)
        files = LibraryFiles(isInCloud: cloudURL != nil)
    }

    static func localTranscriptsURL(in root: URL) -> URL {
        root.appending(path: "Transcripts", directoryHint: .isDirectory)
    }

    var isInCloud: Bool { files.isInCloud }

    // The same meetings with their notes somewhere else.
    func keepingNotes(in cloudURL: URL?) -> TranscriptStore {
        TranscriptStore(rootURL: rootURL, cloudURL: cloudURL)
    }

    var recordingsURL: URL {
        rootURL.appending(path: "Recordings", directoryHint: .isDirectory)
    }

    var processingQueueURL: URL {
        rootURL.appending(path: "processing-queue.json")
    }

    func loadProcessingQueue() -> ProcessingQueue {
        guard let data = try? Data(contentsOf: processingQueueURL) else { return ProcessingQueue() }
        return (try? JSONDecoder().decode(ProcessingQueue.self, from: data)) ?? ProcessingQueue()
    }

    func saveProcessingQueue(_ queue: ProcessingQueue) throws {
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        if queue.jobs.isEmpty {
            try? FileManager.default.removeItem(at: processingQueueURL)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(queue).write(to: processingQueueURL, options: .atomic)
    }

    func prepareDirectories() throws {
        try FileManager.default.createDirectory(at: recordingsURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: transcriptsURL, withIntermediateDirectories: true)
    }

    func newRecordingURL(extension fileExtension: String, suffix: String = "meeting") throws -> URL {
        try prepareDirectories()
        return recordingsURL.appending(path: "\(Self.filenameTimestamp())-\(suffix).\(fileExtension)")
    }

    // MARK: - Folders

    func folders() -> [String] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: transcriptsURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return urls
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(\.lastPathComponent)
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func createFolder(_ name: String) throws -> String {
        let cleaned = Self.safeFolderName(name)
        guard !cleaned.isEmpty else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.createDirectory(
            at: transcriptsURL.appending(path: cleaned, directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )
        return cleaned
    }

    func move(_ record: TranscriptRecord, toFolder folder: String?) throws -> URL {
        let destinationDirectory: URL
        if let folder {
            destinationDirectory = transcriptsURL.appending(path: Self.safeFolderName(folder), directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        } else {
            destinationDirectory = transcriptsURL
        }
        let destination = destinationDirectory.appending(path: record.markdownURL.lastPathComponent)
        guard destination != record.markdownURL else { return destination }
        try files.move(record.markdownURL, to: destination)
        if let sibling = Self.existingTranscriptURL(forNoteAt: record.markdownURL) {
            try? files.move(sibling, to: destinationDirectory.appending(path: sibling.lastPathComponent))
        }
        return destination
    }

    func renameFolder(_ name: String, to newName: String) throws -> String {
        let cleaned = Self.safeFolderName(newName)
        guard !cleaned.isEmpty else { throw CocoaError(.fileWriteInvalidFileName) }
        let source = transcriptsURL.appending(path: name, directoryHint: .isDirectory)
        let destination = transcriptsURL.appending(path: cleaned, directoryHint: .isDirectory)
        guard cleaned != name else { return cleaned }
        // Case-only renames ("work" → "Work") are the same directory on APFS;
        // the exists check would wrongly refuse them, and moveItem handles them.
        let caseOnlyRename = cleaned.compare(name, options: .caseInsensitive) == .orderedSame
        guard caseOnlyRename || !FileManager.default.fileExists(atPath: destination.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        try files.move(source, to: destination)
        return cleaned
    }

    // Deleting a folder never deletes meetings: contents move up to Unfiled
    // first, and the directory is only removed once it is empty.
    func deleteFolder(_ name: String) throws {
        let source = transcriptsURL.appending(path: name, directoryHint: .isDirectory)
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: source,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        for item in contents {
            var destination = transcriptsURL.appending(path: item.lastPathComponent)
            if FileManager.default.fileExists(atPath: destination.path) {
                // Insert the folder name before the (possibly compound)
                // extension so note/.transcript.md sibling pairs stay paired.
                let filename = item.lastPathComponent
                let suffix = filename.lowercased().hasSuffix(Self.transcriptSuffix)
                    ? Self.transcriptSuffix
                    : (item.pathExtension.isEmpty ? "" : ".\(item.pathExtension)")
                let base = String(filename.dropLast(suffix.count))
                destination = transcriptsURL.appending(path: "\(base)-\(Self.safeFolderName(name))\(suffix)")
            }
            try files.move(item, to: destination)
        }
        // A meeting that is still on its way from iCloud is a hidden file.
        let left = (try? FileManager.default.contentsOfDirectory(atPath: source.path)) ?? []
        guard !left.contains(where: { $0.hasSuffix(".icloud") }) else { throw CocoaError(.ubiquitousFileUnavailable) }
        try files.remove(source)
    }

    func trash(_ record: TranscriptRecord) throws {
        let sibling = Self.existingTranscriptURL(forNoteAt: record.markdownURL)
        try files.trash(record.markdownURL)
        if let sibling {
            try? files.trash(sibling)
        }
    }

    // MARK: - Notes

    func save(_ note: MeetingNote, folder: String?) throws -> TranscriptRecord {
        try prepareDirectories()

        let directory: URL
        var cleanedFolder: String?
        if let folder, !Self.safeFolderName(folder).isEmpty {
            cleanedFolder = Self.safeFolderName(folder)
            directory = transcriptsURL.appending(path: cleanedFolder!, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } else {
            directory = transcriptsURL
        }

        let baseName = uniqueBaseName(
            "\(Self.filenameTimestamp(note.startedAt))-\(Self.safeFilename(note.title))"
        )
        var savedNote = note
        savedNote.transcriptFilename = baseName + Self.transcriptSuffix

        let markdownURL = directory.appending(path: "\(baseName).md")
        try files.write(savedNote.renderedTranscript(), to: directory.appending(path: savedNote.transcriptFilename!))
        try files.write(savedNote.renderedNote(), to: markdownURL)
        return record(for: savedNote, at: markdownURL, folder: cleanedFolder)
    }

    // Two notes can share a timestamp and title (re-importing the same file
    // does, since the date comes from the file). Saving must never overwrite
    // an existing note, and the name has to stay unique across folders too,
    // because moving into a folder later reuses the same filename.
    private func uniqueBaseName(_ baseName: String) -> String {
        let directories = [transcriptsURL] + folders().map {
            transcriptsURL.appending(path: $0, directoryHint: .isDirectory)
        }
        func taken(_ name: String) -> Bool {
            directories.contains { FileManager.default.fileExists(atPath: $0.appending(path: "\(name).md").path) }
        }
        guard taken(baseName) else { return baseName }
        var counter = 2
        while taken("\(baseName)-\(counter)") { counter += 1 }
        return "\(baseName)-\(counter)"
    }

    // Rewrites the note file in place (used to add analysis after the
    // transcript is already safely on disk). The transcript sibling is not
    // rewritten — except for legacy inline notes, which gain one here so the
    // upgrade to the two-file shape never drops a transcript.
    func update(_ record: TranscriptRecord, with note: MeetingNote) throws -> TranscriptRecord {
        var updatedNote = note
        let directory = record.markdownURL.deletingLastPathComponent()
        if updatedNote.transcriptFilename == nil {
            let filename = record.markdownURL.deletingPathExtension().lastPathComponent + Self.transcriptSuffix
            try files.write(updatedNote.renderedTranscript(), to: directory.appending(path: filename))
            updatedNote.transcriptFilename = filename
        }
        try files.write(updatedNote.renderedNote(), to: record.markdownURL)
        return self.record(for: updatedNote, at: record.markdownURL, folder: record.folder)
    }

    // Re-reads the note from disk (with its transcript sibling) so callers can
    // modify one field and rewrite without guessing at unrendered state.
    func note(for record: TranscriptRecord) -> MeetingNote? {
        guard let text = try? files.read(record.markdownURL) else { return nil }
        var note = MeetingNote.parse(text, fileURL: record.markdownURL, fallbackDate: record.startedAt)
        if let transcriptFilename = note.transcriptFilename {
            let siblingURL = record.markdownURL.deletingLastPathComponent().appending(path: transcriptFilename)
            if let transcript = try? files.read(siblingURL) {
                note.transcriptMarkdown = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return note
    }

    // Ticks one task and leaves the rest of the file as it is, whatever else
    // has been written into it.
    func setTask(_ task: NotesDocument.Task, done: Bool, in record: TranscriptRecord) throws -> TranscriptRecord {
        let text = try files.read(record.markdownURL)
        guard let changed = NotesDocument.setting(task, done: done, in: text) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try files.write(changed, to: record.markdownURL)
        guard let note = note(for: record) else { throw CocoaError(.fileReadCorruptFile) }
        return self.record(for: note, at: record.markdownURL, folder: record.folder)
    }

    // Retitles the note in place. The filename keeps its original slug so the
    // audio link, transcript sibling, and any Obsidian copies stay valid.
    func rename(_ record: TranscriptRecord, to title: String) throws -> TranscriptRecord {
        guard var note = note(for: record) else { throw CocoaError(.fileReadCorruptFile) }
        note.title = title
        return try update(record, with: note)
    }

    func loadTranscripts() -> [TranscriptRecord] {
        var results: [TranscriptRecord] = []
        results.append(contentsOf: loadNotes(in: transcriptsURL, folder: nil))
        for folder in folders() {
            let folderURL = transcriptsURL.appending(path: folder, directoryHint: .isDirectory)
            results.append(contentsOf: loadNotes(in: folderURL, folder: folder))
        }
        return results.sorted { $0.startedAt > $1.startedAt }
    }

    private func loadNotes(in directory: URL, folder: String?) -> [TranscriptRecord] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        return urls
            .filter {
                $0.pathExtension.lowercased() == "md"
                    && !$0.lastPathComponent.lowercased().hasSuffix(Self.transcriptSuffix)
            }
            .compactMap { url -> TranscriptRecord? in
                guard isReadable(url), let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                var note = MeetingNote.parse(
                    text,
                    fileURL: url,
                    fallbackDate: values?.contentModificationDate ?? .distantPast
                )
                if let transcriptFilename = note.transcriptFilename {
                    let siblingURL = directory.appending(path: transcriptFilename)
                    if isReadable(siblingURL), let transcript = try? String(contentsOf: siblingURL, encoding: .utf8) {
                        note.transcriptMarkdown = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                return record(for: note, at: url, folder: folder)
            }
    }

    // A list of meetings doesn't wait for downloads: what is still in iCloud
    // appears when it has arrived. Every writer replaces whole files, so there
    // is no half-written one to see here.
    private func isReadable(_ url: URL) -> Bool {
        !files.isInCloud || LibraryFiles.isDownloaded(url)
    }

    private func record(for note: MeetingNote, at url: URL, folder: String?) -> TranscriptRecord {
        TranscriptRecord(
            id: note.id,
            title: note.title,
            sourceApplication: note.sourceApplication,
            startedAt: note.startedAt,
            duration: note.duration,
            text: note.transcriptMarkdown,
            analysis: note.analysisMarkdown,
            cost: note.cost,
            attendees: note.attendees,
            markdownURL: url,
            audioURL: note.audioFilename.map { recordingsURL.appending(path: $0) },
            folder: folder,
            ownNotes: note.ownNotes
        )
    }

    private static func existingTranscriptURL(forNoteAt noteURL: URL) -> URL? {
        let candidate = noteURL.deletingPathExtension().appendingPathExtension("transcript.md")
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }

    static func safeFolderName(_ value: String) -> String {
        value
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    // APFS allows 255 bytes per name. The slug is capped well below that so
    // the timestamp, a collision counter, and ".transcript.md" always fit —
    // a calendar title can be long, and CJK letters are 3 bytes each.
    static let maximumSlugBytes = 80

    static func safeFilename(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics
        var slug = ""
        var lastWasDash = false
        for scalar in value.lowercased().unicodeScalars {
            if allowed.contains(scalar) {
                slug.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash {
                slug.append("-")
                lastWasDash = true
            }
        }
        slug = slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))

        var capped = ""
        for character in slug {
            guard capped.utf8.count + String(character).utf8.count <= maximumSlugBytes else { break }
            capped.append(character)
        }
        capped = capped.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return capped.isEmpty ? "meeting" : capped
    }

    private static func filenameTimestamp(_ date: Date = .now) -> String {
        filenameDateFormatter.string(from: date)
    }

    private static let filenameDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()
}
