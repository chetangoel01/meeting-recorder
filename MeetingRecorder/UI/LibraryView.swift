import SwiftUI

// The library window: the sidebar, and beside it all meetings, one of them open
// or a week of them.
struct LibraryView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var library: LibraryState
    @Environment(\.appearsActive) private var appearsActive
    @FocusState private var searchIsFocused: Bool
    // What the sidebar leaves. It decides what fits beside each other.
    @State private var width: CGFloat = 1000

    var body: some View {
        let list = meetings
        // Only a meeting that is in the list can be open, so a search never
        // leaves an unrelated one on screen.
        let shown = library.isReading ? library.selection.flatMap { list.order.contains($0) ? $0 : nil } : nil

        NavigationSplitView {
            LibrarySidebar(model: model, library: library)
                .navigationSplitViewColumnWidth(min: 180, ideal: 204, max: 260)
        } detail: {
            content(list, shown: shown)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.page.ignoresSafeArea())
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .navigationTitle(title)
                .navigationSubtitle(shown == nil && library.place != .days ? subtitle(list) : "")
                .searchable(text: $library.search, placement: .toolbar, prompt: "Search")
                .searchFocused($searchIsFocused)
                .toolbar {
                    if let shown {
                        MeetingToolbar(model: model, library: library, shown: shown, layout: ReadingLayout(width: width))
                    }
                    ToolbarItem(placement: .primaryAction) { RecordButton(model: model) }
                }
        }
        .frame(minWidth: 720, minHeight: 440)
        .background { LibraryKeys(isReading: shown != nil) { press($0, in: list, shown: shown) } }
        .onChange(of: library.searchRequest) { searchIsFocused = true }
        .onAppear {
            model.openWindows.insert(.library)
            model.reloadTranscripts()
        }
        .onDisappear {
            model.openWindows.remove(.library)
            model.meetingInFront = nil
            library.close()
        }
        .onChange(of: model.requestedMeeting, initial: true) { showRequestedMeeting() }
        .onChange(of: library.search) { library.searchChanged() }
        .onChange(of: ReadingLayout(width: width).hasTranscript, initial: true) { _, isBeside in
            library.switchesTabs = !isBeside
        }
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

    @ViewBuilder
    private func content(_ list: MeetingList, shown: UUID?) -> some View {
        if let shown {
            MeetingDetailView(model: model, library: library, list: list, shown: shown, layout: ReadingLayout(width: width))
        } else if library.place == .days {
            VStack(spacing: 0) {
                LiveMeetingCard(model: model)
                    .padding(.top, 10)
                    .padding(.horizontal, FeedView.margin)
                WeekView(model: model, library: library)
            }
        } else {
            FeedView(model: model, library: library, list: list)
        }
    }

    private var title: String {
        library.place == .days ? "Days" : library.scope.title
    }

    private func subtitle(_ list: MeetingList) -> String {
        list.count == 1 ? "1 meeting" : "\(list.count) meetings"
    }

    // The one a notification or the menu asked for.
    private func showRequestedMeeting() {
        guard let meeting = model.requestedMeeting else { return }
        model.requestedMeeting = nil
        library.search = ""
        library.show(.meetings(.all))
        library.open(meeting)
    }

    // Nothing here is animated: a key is pressed many times a day.
    private func press(_ key: LibraryKey, in list: MeetingList, shown: UUID?) -> Bool {
        let isInDays = library.place == .days && shown == nil
        switch key {
        case .up, .down:
            guard !isInDays else { return false }
            guard let next = list.next(to: library.selection, by: key == .down ? 1 : -1) else { return true }
            library.selection = next
        case .left, .right:
            guard isInDays else { return false }
            library.week = RecordedWeek.moved(library.week, by: key == .right ? 1 : -1)
        case .space where shown != nil && library.player?.isReady == true:
            library.togglePlaying(in: model)
        case .space, .enter:
            guard shown == nil, !isInDays, let selection = library.selection, list.order.contains(selection) else { return false }
            library.open(selection)
        case .escape:
            if shown != nil { library.close() } else if library.selection != nil { library.selection = nil } else { return false }
        case .delete:
            guard !isInDays, let selection = library.selection, list.order.contains(selection) else { return false }
            if let job = model.processingQueue.job(selection) {
                guard model.processingQueue.canRemove(job.id) else { return false }
                library.trash(job, from: model)
            } else if let record = list.records.first(where: { $0.id == selection }) {
                library.trash(record, from: model)
            }
        }
        return true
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
                library.show(.meetings(.folder(renamed)))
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

        List(selection: Binding(get: { library.place }, set: { library.show($0) })) {
            row(.meetings(.all), "Meetings", "list.bullet")
            row(.days, "Days", "calendar")
            if !model.folders.isEmpty {
                Section("Folders") {
                    ForEach(model.folders, id: \.self) { folder in
                        row(.meetings(.folder(folder)), folder, "folder")
                            .contextMenu {
                                Button("Rename…") { library.askForName(of: .folder(folder)) }
                                Button("Delete…", role: .destructive) { library.askToDelete(folder: folder) }
                            }
                    }
                    if library.scope == .unfiled || finished.contains(where: { $0.folder == nil }) {
                        row(.meetings(.unfiled), LibraryScope.unfiled.title, "tray")
                    }
                }
            }
        }
        // Actions for the whole library are at the bottom of the sidebar, as
        // in Notes, where the narrow toolbar can't crowd them.
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .alert("Delete “\(library.folderToDelete)”?", isPresented: $library.isDeletingFolder) {
            Button("Delete Folder", role: .destructive) {
                if library.scope == .folder(library.folderToDelete) { library.show(.meetings(.all)) }
                model.deleteFolder(library.folderToDelete)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The meetings inside move to Unfiled. No meetings are deleted.")
        }
    }

    private func row(_ place: LibraryPlace, _ title: String, _ symbol: String) -> some View {
        // The list says nothing about a click on the row that is selected
        // already. With a meeting open, that one leads back to the feed.
        Label(title, systemImage: symbol)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .simultaneousGesture(TapGesture().onEnded {
                if library.place == place, library.isReading { library.close() }
            })
            .listItemTint(.monochrome)
            .tag(place)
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

// Always in the same place, in every view: Record, and then the time and Stop.
private struct RecordButton: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            if case let .recording(session) = model.phase {
                Button(action: model.stopRecording) {
                    Label {
                        HStack(spacing: 5) {
                            Text(session.startedAt, style: .timer)
                                .monospacedDigit()
                            Text("Stop")
                        }
                    } icon: {
                        Image(systemName: "stop.fill")
                    }
                }
                .help("Stop recording")
            } else {
                Button(title, systemImage: "record.circle", action: model.startManualRecording)
                    .disabled(model.phase.isBusy)
                    .help("Start recording (⌘N)")
            }
        }
        .labelStyle(.titleAndIcon)
        .buttonStyle(.borderedProminent)
        .tint(.red)
    }

    private var title: String {
        switch model.phase {
        case .preparing: "Starting…"
        case .saving: "Saving…"
        default: "Record"
        }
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
            Button("Meetings") { library.show(.meetings(.all)) }
                .keyboardShortcut("1")
                .disabled(!model.libraryIsOpen)
            Button("Days") { library.show(.days) }
                .keyboardShortcut("2")
                .disabled(!model.libraryIsOpen)
            Divider()
            // In a wide window both are there.
            Group {
                Button("Show Notes") { library.tab = .notes }
                    .keyboardShortcut("3")
                Button("Show Transcript") { library.tab = .transcript }
                    .keyboardShortcut("4")
            }
            .disabled(!library.isReading || !library.switchesTabs)
            Divider()
            Button("Back", action: library.close)
                .keyboardShortcut("[")
                .disabled(!library.isReading)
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
