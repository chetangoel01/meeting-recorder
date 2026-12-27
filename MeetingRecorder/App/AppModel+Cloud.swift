import Foundation

// Keeping the notes in iCloud Drive.
extension AppModel {
    // A meeting that is being written would end up in the old place.
    var canMoveNotes: Bool {
        !isMovingNotes && processingQueue.running == nil && rewritingNotes.isEmpty
    }

    func openCloudLibrary() {
        // A test copy with a folder of its own never touches the real notes.
        guard settings.syncsNotes, !ProcessInfo.processInfo.arguments.contains("--store-root") else { return }
        if FileManager.default.ubiquityIdentityToken != nil,
           let notes = settings.cloudNotesURL,
           FileManager.default.fileExists(atPath: notes.path) {
            store = store.keepingNotes(in: notes)
        }
        moveNotes {
            try await self.cloud.connect(self.store)
        } failed: {
            // An empty library would look as if the notes were gone.
            self.libraryAlert = LibraryAlert(title: "Your notes in iCloud can’t be shown", message: self.cloudProblem ?? "")
        }
    }

    func setSyncsNotes(_ isOn: Bool) {
        guard canMoveNotes, isOn != settings.syncsNotes else { return }
        settings.syncsNotes = isOn
        moveNotes {
            isOn ? try await self.cloud.connect(self.store) : try await self.cloud.disconnect(self.store)
        } failed: {
            // Notes that couldn't be copied back are still in iCloud.
            if !isOn { self.settings.syncsNotes = true }
        }
    }

    private func moveNotes(
        _ move: @escaping () async throws -> TranscriptStore,
        failed: @escaping () -> Void = {}
    ) {
        isMovingNotes = true
        cloudProblem = nil
        cloud.changed = { [weak self] in self?.reloadTranscripts() }
        Task {
            do {
                use(try await move())
            } catch {
                cloudProblem = error.localizedDescription
                failed()
            }
            isMovingNotes = false
            reloadTranscripts()
            runProcessingQueue()
        }
    }

    private func use(_ moved: TranscriptStore) {
        settings.cloudNotesURL = moved.isInCloud ? moved.transcriptsURL : nil
        guard moved.transcriptsURL != store.transcriptsURL else { return }
        // The vault's folder follows the notes.
        let vault = obsidianVaultLinked ? obsidianVaultURL : nil
        if vault != nil { unlinkObsidianVault() }
        store = moved
        try? store.prepareDirectories()
        if let vault { try? linkObsidianVault(at: vault) }
    }
}
