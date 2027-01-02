import AVFoundation
import UIKit

// From a recording to a transcript and notes, one meeting at a time, in the
// same steps as on the Mac.
extension PhoneModel {
    func enqueue(_ job: ProcessingJob) {
        queue.add(job)
        saveQueue()
        runQueue()
    }

    func retry(_ id: UUID) {
        notifier.withdraw(id)
        queue.retry(id)
        saveQueue()
        runQueue()
    }

    // The queue still runs from memory if this fails, and the audio is safe.
    // It is written beside the main thread, because a row is usually moving.
    func saveQueue() {
        let earlier = savingQueue
        savingQueue = Task { [queue, store] in
            // In the same order, so the file ends up as the queue is.
            await earlier?.value
            await Self.save(queue, in: store)
        }
    }

    @concurrent
    private nonisolated static func save(_ queue: ProcessingQueue, in store: TranscriptStore) async {
        try? store.saveProcessingQueue(queue)
    }

    func isWritingNotes(for id: UUID) -> Bool {
        rewritingNotes.contains(id) || queue.job(id)?.state == .analyzing
    }

    // MARK: - Working through the queue

    func runQueue() {
        guard worker == nil, !isMovingNotes, let next = queue.nextQueued else {
            // iOS gave the app a turn that it has no use for.
            if worker == nil, !isMovingNotes, rewritingNotes.isEmpty { background.end(isDone: true) }
            return
        }
        background.begin(next.title)
        worker = Task {
            while !Task.isCancelled, let job = queue.nextQueued {
                await process(job)
            }
            let wasCancelled = Task.isCancelled
            worker = nil
            background.end(isDone: queue.nextQueued == nil)
            // Back in the app before the cancelled work had come to an end.
            if wasCancelled, UIApplication.shared.applicationState == .active { runQueue() }
        }
    }

    // iOS is about to suspend the app. What is running starts again the next
    // time there is a chance.
    func outOfTime() {
        guard let worker else {
            background.end(isDone: queue.nextQueued == nil)
            return
        }
        if let job = queue.running { notifier.ranOutOfTime(job) }
        worker.cancel()
    }

    private func setState(_ id: UUID, _ state: ProcessingJob.State) {
        queue.setState(id, state)
        guard let job = queue.job(id) else { return }
        switch state {
        case let .transcribing(progress):
            // Progress isn't worth a disk write.
            if progress == 0 { saveQueue() }
            background.report(progress * 0.7, job.title, "Transcribing")
        case .analyzing:
            saveQueue()
            background.report(0.7, job.title, "Writing notes")
        case .queued, .failed:
            saveQueue()
        }
    }

    private func process(_ job: ProcessingJob) async {
        notifier.withdraw(job.id)
        setState(job.id, job.transcriptSaved || job.audioURL == nil ? .analyzing : .transcribing(progress: 0))
        do {
            try await runPipeline(for: job)
            await reloadInBackground()
            queue.remove(job.id)
            saveQueue()
            announce(job.id)
        } catch where Task.isCancelled {
            setState(job.id, .queued)
        } catch {
            let failure = MeetingFailure(error)
            setState(job.id, .failed(message: failure.message))
            if UIApplication.shared.applicationState != .active { notifier.unfinished(job, failure) }
        }
    }

    private func runPipeline(for job: ProcessingJob) async throws {
        let apiKey = await keys.load()
        var event = job.session.candidate.event
        if !job.transcriptSaved {
            let (note, matched) = try await transcribedNote(for: job, apiKey: apiKey)
            event = matched
            _ = try store.save(note, folder: nil)
            queue.update(job.id) { $0.transcriptSaved = true }
            saveQueue()
            await reloadInBackground()
        }
        if settings.analysisEnabled { try await writeFirstNotes(for: job, event: event, apiKey: apiKey) }
        for url in job.audioURLs { try? FileManager.default.removeItem(at: url) }
    }

    private func transcribedNote(
        for job: ProcessingJob,
        apiKey: String?
    ) async throws -> (MeetingNote, MatchedCalendarEvent?) {
        let candidate = job.session.candidate
        switch job.source {
        case let .transcript(title, text):
            let note = MeetingNote(
                id: job.id,
                title: title,
                sourceApplication: candidate.appName,
                startedAt: job.session.startedAt,
                duration: 0,
                cost: nil,
                audioFilename: nil,
                analysisMarkdown: nil,
                transcriptMarkdown: text,
                transcriptFilename: nil
            )
            return (note, nil)

        case let .recording(artifacts):
            guard let apiKey, !apiKey.isEmpty else { throw ProcessingError.missingAPIKey }
            let audio = artifacts.combinedURL
            let result = try await transcriptionClient.transcribe(
                fileURL: audio,
                apiKey: apiKey,
                model: settings.transcriptionModel,
                language: settings.transcriptionLanguage
            ) { [weak self] progress in
                self?.setState(job.id, .transcribing(progress: progress))
            }
            let duration = try await AVURLAsset(url: audio).load(.duration).seconds
            guard duration.isFinite, duration > 0 else {
                throw RecordingError.exportFailed("The audio file is empty or unreadable.")
            }
            // Imported files carry the date they were copied, not the
            // meeting's, so the calendar would name them wrongly.
            let event = job.isImport || !settings.usesCalendar
                ? nil
                : candidate.event ?? calendar.eventMatching(
                    start: job.session.startedAt,
                    end: job.session.startedAt.addingTimeInterval(duration)
                )
            let note = MeetingNote(
                id: job.id,
                title: event?.title ?? candidate.name,
                sourceApplication: candidate.appName,
                startedAt: job.session.startedAt,
                duration: duration,
                cost: result.cost,
                audioFilename: settings.keepRecordings ? try await keep(audio) : nil,
                analysisMarkdown: nil,
                // With the times, a passage can be played.
                transcriptMarkdown: result.segments.isEmpty
                    ? result.text
                    : TrackTranscriptBuilder.markdown(room: result.segments),
                transcriptFilename: nil,
                attendees: event?.attendees ?? [],
                ownNotes: job.ownNotes
            )
            return (note, event)
        }
    }

    // A copy to keep, a tenth of the size when it can be compressed. The
    // original goes when the meeting is finished.
    private func keep(_ audio: URL) async throws -> String {
        let compressed = try store.newRecordingURL(extension: "m4a")
        if let exporter = AVAssetExportSession(asset: AVURLAsset(url: audio), presetName: AVAssetExportPresetAppleM4A),
           (try? await exporter.export(to: compressed, as: .m4a)) != nil {
            return compressed.lastPathComponent
        }
        try Task.checkCancellation()
        try? FileManager.default.removeItem(at: compressed)
        let copy = try store.newRecordingURL(extension: audio.pathExtension)
        try FileManager.default.copyItem(at: audio, to: copy)
        return copy.lastPathComponent
    }

    // MARK: - Notes

    // The first notes also name the meeting, unless the calendar did, and
    // pick its folder. Only running out of time ends this with an error;
    // anything else is written down where the notes would be.
    private func writeFirstNotes(for job: ProcessingJob, event: MatchedCalendarEvent?, apiKey: String?) async throws {
        guard let record = transcripts.first(where: { $0.id == job.id }), let note = store.note(for: record) else { return }
        guard let apiKey, !apiKey.isEmpty else {
            _ = try? addNotes(AnalysisPlaceholder.skipped, to: job.id)
            return
        }
        setState(job.id, .analyzing)
        do {
            let (outcome, cost) = try await writtenNotes(for: note, event: event, apiKey: apiKey)
            let isNamed = event != nil || note.title != job.session.name
            let updated = try addNotes(
                outcome.analysisMarkdown,
                cost: cost,
                title: isNamed ? nil : outcome.title,
                to: job.id
            )
            if let folder = outcome.suggestedFolder { _ = try? store.move(updated, toFolder: folder) }
        } catch {
            try Task.checkCancellation()
            _ = try? addNotes(AnalysisPlaceholder.unavailable(MeetingFailure(error).message), to: job.id)
        }
    }

    // Once more, with the instructions and the model as they are now. The
    // name and the folder stay.
    func rewriteNotes(for record: TranscriptRecord) {
        guard !isMovingNotes, !isWritingNotes(for: record.id) else { return }
        rewritingNotes.insert(record.id)
        notifier.withdraw(record.id)
        background.begin(record.title)
        Task {
            do {
                guard let apiKey = await keys.load(), !apiKey.isEmpty else { throw ProcessingError.missingAPIKey }
                guard let note = store.note(for: record), !note.transcriptMarkdown.isEmpty else {
                    throw ProcessingError.unreadableTranscript
                }
                let (outcome, cost) = try await writtenNotes(for: note, event: nil, apiKey: apiKey)
                _ = try addNotes(outcome.analysisMarkdown, cost: cost, to: record.id)
            } catch {
                let failure = MeetingFailure(error)
                if record.notesState == .written {
                    // Notes that are there already are better than none.
                    alert = PhoneAlert(title: "The Notes Couldn’t Be Written Again", message: failure.reason + ".")
                } else {
                    _ = try? addNotes(AnalysisPlaceholder.unavailable(failure.message), to: record.id)
                }
            }
            await reloadInBackground()
            rewritingNotes.remove(record.id)
            announce(record.id)
            if worker == nil, rewritingNotes.isEmpty { background.end(isDone: true) }
        }
    }

    private func writtenNotes(
        for note: MeetingNote,
        event: MatchedCalendarEvent?,
        apiKey: String
    ) async throws -> (outcome: AnalysisOutcome, cost: Double?) {
        let known = note.attendees.isEmpty
            ? nil
            : MatchedCalendarEvent(title: note.title, attendees: note.attendees, calendarName: nil)
        let context = AnalysisContext(
            fallbackTitle: note.title,
            sourceApplication: note.sourceApplication,
            startedAt: note.startedAt,
            duration: note.duration,
            calendarEvent: event ?? known,
            existingFolders: store.folders(),
            ownNotes: note.ownNotes
        )
        // One request, without a progress of its own.
        let waiting = Task {
            for step in 1...25 {
                try await Task.sleep(for: .seconds(6))
                background.report(0.7 + 0.01 * Double(step), note.title, "Writing notes")
            }
        }
        defer { waiting.cancel() }
        return try await analysisClient.analyze(
            transcript: note.transcriptMarkdown,
            context: context,
            apiKey: apiKey,
            model: settings.analysisModel,
            instructions: settings.analysisPrompt
        )
    }

    // Reads the file again first: it may have been renamed or moved while the
    // notes were being written.
    @discardableResult
    private func addNotes(
        _ markdown: String,
        cost: Double? = nil,
        title: String? = nil,
        to id: UUID
    ) throws -> TranscriptRecord {
        guard let record = transcripts.first(where: { $0.id == id }), var note = store.note(for: record) else {
            throw CocoaError(.fileNoSuchFile)
        }
        note.analysisMarkdown = markdown
        if let title { note.title = title }
        if let cost { note.cost = (note.cost ?? 0) + cost }
        return try store.update(record, with: note)
    }

    // There is something new to read.
    private func announce(_ id: UUID) {
        guard let record = transcripts.first(where: { $0.id == id }) else { return }
        let isActive = UIApplication.shared.applicationState == .active
        if !isActive { notifier.finished(record) }
        if !isActive || meetingInFront != id { newMeetings.insert(id) }
    }
}
