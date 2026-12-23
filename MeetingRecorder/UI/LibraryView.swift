import SwiftUI

// The library window: folders, the meetings in them, and one of them open.
struct LibraryView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var library: LibraryState
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        let list = meetings
        // Only a meeting that is in the list can be open, so changing folder
        // or searching never leaves an unrelated one on screen.
        let shown = library.selection.flatMap { list.order.contains($0) ? $0 : nil }

        NavigationSplitView {
            LibrarySidebar(model: model, library: library)
                .navigationSplitViewColumnWidth(min: 180, ideal: 190, max: 240)
        } content: {
            // Set here, on the column itself: inside the list the split view
            // ignored it and kept the list at 200 pt.
            MeetingListView(model: model, library: library, list: list)
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 360)
        } detail: {
            MeetingDetailView(model: model, library: library, list: list, shown: shown)
        }
        .onAppear {
            model.openWindows.insert(.library)
            model.reloadTranscripts()
            selectVisibleMeeting()
        }
        .onDisappear {
            model.openWindows.remove(.library)
            model.meetingInFront = nil
        }
        .onChange(of: model.requestedMeeting, initial: true) { showRequestedMeeting() }
        .onChange(of: library.scope) { selectVisibleMeeting() }
        .onChange(of: library.search) { selectVisibleMeeting() }
        .onChange(of: appearsActive ? shown : nil, initial: true) { _, meeting in
            model.meetingInFront = meeting
        }
        .dropDestination(for: URL.self) { urls, _ in
            for url in urls { model.importMeeting(from: url) }
            return !urls.isEmpty
        }
        .alert(library.naming.title, isPresented: $library.isNaming) {
            TextField(library.naming.prompt, text: $library.name)
            Button(library.naming.action, action: finishNaming)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(library.naming.message)
        }
        .alert(model.libraryAlert?.title ?? "", isPresented: Binding(
            get: { model.libraryAlert != nil },
            set: { if !$0 { model.libraryAlert = nil } }
        ), presenting: model.libraryAlert) { _ in
            Button("OK", role: .cancel) {}
        } message: { alert in
            Text(alert.message)
        }
    }

    private var meetings: MeetingList {
        MeetingList(
            records: model.transcripts,
            queue: model.processingQueue,
            scope: library.scope,
            search: library.search
        )
    }

    // The one a notification or the menu asked for.
    private func showRequestedMeeting() {
        guard let meeting = model.requestedMeeting else { return }
        model.requestedMeeting = nil
        library.scope = .all
        library.search = ""
        library.selection = meeting
    }

    private func selectVisibleMeeting() {
        let list = meetings
        if let selection = library.selection, list.order.contains(selection) { return }
        library.selection = list.first
    }

    private func finishNaming() {
        let name = library.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        switch library.naming {
        case let .newFolder(meeting):
            guard let folder = model.createFolder(name), let meeting else { return }
            model.moveTranscript(meeting, toFolder: folder)
        case let .folder(folder):
            if let renamed = model.renameFolder(folder, to: name), library.scope == .folder(folder) {
                library.scope = .folder(renamed)
            }
        case let .meeting(meeting):
            model.renameTranscript(meeting, to: name)
        }
    }
}

private struct LibrarySidebar: View {
    @ObservedObject var model: AppModel
    @ObservedObject var library: LibraryState

    var body: some View {
        let finished = MeetingList.finished(model.transcripts, queue: model.processingQueue)

        List(selection: $library.scope) {
            Section("Library") {
                row(.all, "tray.2", finished)
                row(.unfiled, "tray", finished)
            }
            if !model.folders.isEmpty {
                Section("Folders") {
                    ForEach(model.folders, id: \.self) { folder in
                        row(.folder(folder), "folder", finished)
                            .contextMenu {
                                Button("Rename…") { library.askForName(of: .folder(folder)) }
                                Button("Delete…", role: .destructive) { library.askToDelete(folder: folder) }
                            }
                    }
                }
            }
        }
        // Actions for the whole library are at the bottom of the sidebar, as
        // in Notes, where the narrow toolbar can't crowd them.
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .alert("Delete “\(library.folderToDelete)”?", isPresented: $library.isDeletingFolder) {
            Button("Delete Folder", role: .destructive) {
                if library.scope == .folder(library.folderToDelete) { library.scope = .unfiled }
                model.deleteFolder(library.folderToDelete)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The meetings inside move to Unfiled. No meetings are deleted.")
        }
    }

    private func row(_ scope: LibraryScope, _ symbol: String, _ finished: [TranscriptRecord]) -> some View {
        Label(scope.title, systemImage: symbol)
            .badge(MeetingList.count(in: scope, finished: finished, queue: model.processingQueue))
            .tag(scope)
    }

    private var footer: some View {
        HStack(spacing: 16) {
            Button("New Folder", systemImage: "folder.badge.plus") {
                library.askForName(of: .newFolder(for: nil))
            }
            .help("New folder")
            Button("Import Meeting", systemImage: "square.and.arrow.down", action: model.presentImportPanel)
                .help("Import a recording, a video or a transcript, or drop one on this window")
            Spacer()
            SettingsLink {
                Label("Settings", systemImage: "gearshape")
            }
            .help("Settings")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}

// The library's part of the menu bar, while the app is in front.
struct LibraryCommands: Commands {
    @ObservedObject var model: AppModel
    @ObservedObject var library: LibraryState

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            if model.phase.isRecording {
                Button("Stop Recording", action: model.stopRecording)
            } else {
                Button("Start Recording", action: model.startManualRecording)
                    .keyboardShortcut("n")
                    .disabled(!model.canStartRecording)
            }
            Button("New Folder…") { library.askForName(of: .newFolder(for: nil)) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(!model.libraryIsOpen)
            Divider()
            Button("Import Meeting…", action: model.presentImportPanel)
                .keyboardShortcut("o")
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Find", action: library.focusSearch)
                .keyboardShortcut("f")
        }
        SidebarCommands()
        CommandGroup(before: .toolbar) {
            Button("Show Notes") { library.tab = .notes }
                .keyboardShortcut("1")
            Button("Show Transcript") { library.tab = .transcript }
                .keyboardShortcut("2")
            Divider()
        }
        CommandMenu("Meeting") {
            let selected = model.libraryIsOpen ? library.selection : nil
            if let job = selected.flatMap(model.processingQueue.job) {
                UnfinishedMeetingActions(model: model, library: library, job: job)
            } else {
                MeetingActions(
                    model: model,
                    library: library,
                    record: model.transcripts.first { $0.id == selected }
                )
            }
        }
        CommandGroup(replacing: .help) {
            Button("Meeting Recorder Help") { NSWorkspace.shared.open(AppLinks.help) }
            Button("Report an Issue…") { NSWorkspace.shared.open(AppLinks.issues) }
        }
    }
}
