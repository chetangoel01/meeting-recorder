import AppKit

// What the menu bar menu shows for the model as it is now, and what its items
// do.
extension AppModel {
    var menuContent: MenuContent {
        MenuContent(
            phase: phase,
            callEnded: callHasEnded,
            otherCall: otherCall,
            microphone: microphone,
            microphoneName: microphoneName,
            callAudioIncluded: systemAudioIncluded,
            canRecordCallAudio: screenAuthorized,
            // Someone who refused the microphone has decided. The menu says
            // so while recording, but doesn't keep asking.
            canRecordMicrophone: microphoneAccessState != .notAsked,
            hasAPIKey: hasAPIKey,
            queue: processingQueue,
            recent: transcripts.prefix(3).map { record in
                RecentMeeting(
                    id: record.id,
                    title: record.title,
                    startedAt: record.startedAt,
                    duration: record.duration,
                    isNew: newMeetings.contains(record.id)
                )
            }
        )
    }

    func perform(_ command: MenuCommand) {
        switch command {
        case let .fix(fix): self.fix(fix)
        case .record: recordPromptedMeeting()
        case .dontRecord: dismissPrompt()
        case .start: startManualRecording()
        case .stop: stopRecording()
        case .keepRecording: keepRecording()
        case .stopAndRecordOtherCall: stopAndRecordOtherCall()
        case .toggleMicrophone: toggleMicrophoneIncluded()
        case .toggleCallAudio: toggleSystemAudioIncluded()
        case let .showUnfinished(id): openLibrary(selecting: .unfinished(id))
        case .tryAgain: retryAllJobs()
        case let .openMeeting(id): openLibrary(selecting: .meeting(id))
        case .openLibrary: openLibrary()
        case .importMeeting: presentImportPanel()
        case .settings: openSettings()
        case .help: NSWorkspace.shared.open(AppLinks.help)
        case .about:
            NSApp.activate(ignoringOtherApps: true)
            NSApp.orderFrontStandardAboutPanel(nil)
        case .quit: NSApp.terminate(nil)
        }
    }
}
