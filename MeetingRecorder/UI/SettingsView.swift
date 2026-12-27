import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var tab = SettingsTab.general

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettingsPane(model: model, settings: model.settings)
                .settingsPane()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            RecordingSettingsPane(model: model, settings: model.settings)
                .settingsPane()
                .tabItem { Label("Recording", systemImage: "record.circle") }
                .tag(SettingsTab.recording)
            TranscriptionSettingsPane(model: model, settings: model.settings)
                .settingsPane()
                .tabItem { Label("Transcription", systemImage: "waveform") }
                .tag(SettingsTab.transcription)
            NotesSettingsPane(model: model, settings: model.settings)
                .settingsPane()
                .tabItem { Label("Notes", systemImage: "text.document") }
                .tag(SettingsTab.notes)
        }
        .onAppear {
            model.refreshAccess()
            model.modelCatalog.refreshIfStale()
            // Open where something needs doing.
            if !model.canRecord {
                tab = .recording
            } else if !model.hasAPIKey {
                tab = .transcription
            }
        }
        .onChange(of: model.requestedSettings, initial: true) {
            guard let requested = model.requestedSettings else { return }
            model.requestedSettings = nil
            tab = requested
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshAccess()
        }
    }
}

// MARK: - General

private struct GeneralSettingsPane: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    // Without a camera housing the overlay hangs from the top of the screen.
    private let hasCameraHousing = AppSettings.builtInDisplayHasCameraHousing()

    var body: some View {
        Form {
            Section {
                Toggle("Open at Login", isOn: Binding(
                    get: { model.opensAtLogin },
                    set: model.setOpensAtLogin
                ))
            }

            CloudSection(model: model, settings: settings, cloud: model.cloud)

            Section("When a Meeting Starts") {
                Toggle(isOn: $settings.showsNotchOverlay) {
                    Text(hasCameraHousing ? "Ask Beside the Camera" : "Ask at the Top of the Screen")
                    Text("The recording’s controls appear there too. When this is off, a notification asks instead.")
                }
                Toggle(isOn: Binding(get: { model.usesCalendar }, set: model.setUsesCalendar)) {
                    Text("Use My Calendar")
                    Text("Names recordings, lists who was there, and asks when an event with a call link begins.")
                }
                if model.calendarIsRefused {
                    PermissionRow(
                        title: "Calendar Access Is Off",
                        purpose: "macOS doesn’t let Meeting Recorder see your events.",
                        access: model.calendarAccess,
                        ask: {},
                        openSystemSettings: { model.openPrivacySettings(for: .calendars) }
                    )
                }
            }

            if #available(macOS 27.3, *) {
                Section("While Recording") {
                    Toggle(isOn: $settings.usesSystemLiveActivity) {
                        Text("Show a Live Activity")
                        Text("In the Dynamic Island, or in the menu bar on Macs without one.")
                    }
                }
            }

            Section("Notifications") {
                let areOn = model.notificationAccess == .allowed
                SetupRow(
                    title: areOn ? "Notifications Are On" : "Notifications Are Off",
                    detail: areOn
                        ? "You’re told when notes are ready or a recording fails."
                        : "You won’t be told when notes are ready or a recording fails."
                ) {
                    switch model.notificationAccess {
                    case .allowed:
                        Button("Change…", action: model.openNotificationSettings)
                    case .notAsked:
                        Button("Turn On…") { Task { await model.requestNotificationAccess() } }
                    case .denied:
                        Button("Turn On…", action: model.openNotificationSettings)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct CloudSection: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var cloud: CloudLibrary

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { settings.syncsNotes }, set: model.setSyncsNotes)) {
                Text("Keep Notes in iCloud Drive")
                Text("Your notes and transcripts are also on your iPhone. Recordings stay on this Mac.")
            }
            .disabled(!model.canMoveNotes)
            if let problem = model.cloudProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            } else if cloud.downloading > 0 {
                Text(cloud.downloading == 1 ? "1 file is still in iCloud." : "\(cloud.downloading) files are still in iCloud.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Recording

private struct RecordingSettingsPane: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    @State private var microphones: [MeetingAudioRecorder.MicrophoneDevice] = []

    var body: some View {
        Form {
            Section("Access") {
                PermissionRow(
                    title: "Microphone",
                    purpose: "Records your side of the call.",
                    access: model.microphoneAccess,
                    ask: { Task { await model.requestMicrophoneAccess() } },
                    openSystemSettings: { model.openPrivacySettings(for: .microphone) }
                )
                PermissionRow(
                    title: "System Audio",
                    purpose: "Records everyone else. It never sees your screen.",
                    access: model.systemAudioAccess,
                    ask: model.requestSystemAudioAccess,
                    openSystemSettings: model.requestSystemAudioAccess
                )
            }

            Section {
                Picker(selection: $settings.microphoneID) {
                    Text("System Default").tag("")
                    ForEach(microphones) { microphone in
                        Text(microphone.name).tag(microphone.id)
                    }
                    if !settings.microphoneID.isEmpty, !microphones.contains(where: { $0.id == settings.microphoneID }) {
                        Text("Not Connected").tag(settings.microphoneID)
                    }
                } label: {
                    Text("Microphone")
                    Text("While the one you choose isn’t connected, the system default is used.")
                }
            }

            Section {
                Toggle(isOn: $settings.keepRecordings) {
                    Text("Keep Audio")
                    Text("When this is off, a recording is deleted once it’s transcribed.")
                }
                Button("Show Meetings in Finder", action: model.revealTranscripts)
            }
        }
        .formStyle(.grouped)
        .onAppear { microphones = MeetingAudioRecorder.availableMicrophones() }
    }
}

// MARK: - Transcription

private struct TranscriptionSettingsPane: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    @ObservedObject private var catalog: ModelCatalog

    init(model: AppModel, settings: AppSettings) {
        self.model = model
        self.settings = settings
        catalog = model.modelCatalog
    }

    var body: some View {
        Form {
            AccountSection(account: model.account) { model.fix($0) }

            Section("Transcription") {
                ModelPicker(
                    selection: $settings.transcriptionModel,
                    models: catalog.transcriptionModels,
                    placeholder: "openai/whisper-large-v3",
                    cost: { CostEstimate.transcriptionPerMeetingHour(.transcription($0)) }
                )
                Picker("Spoken Language", selection: $settings.transcriptionLanguage) {
                    ForEach(AppSettings.transcriptionLanguages, id: \.code) { language in
                        Text(language.name).tag(language.code)
                    }
                }
                LabeledContent {
                    Text(oneHourMeeting)
                } label: {
                    Text("Cost of a One-Hour Meeting")
                    Text(settings.analysisEnabled
                        ? "Transcript and notes, at OpenRouter’s current prices."
                        : "The transcript, at OpenRouter’s current prices.")
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: model.account.refresh)
        // Back from adding credits or raising a limit in the browser.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.account.refresh()
        }
    }

    private var oneHourMeeting: String {
        let transcription = catalog.transcriptionModel(settings.transcriptionModel).map(ModelPricing.transcription)
        let notes = catalog.textModel(settings.analysisModel).map(ModelPricing.text)
        return CostEstimate.oneHourMeeting(
            transcription: transcription ?? .unknown,
            notes: settings.analysisEnabled ? notes ?? .unknown : nil
        ).map { CostEstimate.label($0) } ?? "Not Available"
    }
}

// MARK: - Notes

private struct NotesSettingsPane: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    @ObservedObject private var catalog: ModelCatalog
    @State private var vaultProblem: String?

    init(model: AppModel, settings: AppSettings) {
        self.model = model
        self.settings = settings
        catalog = model.modelCatalog
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $settings.analysisEnabled) {
                    Text("Write Notes After Each Meeting")
                    Text("This also names the meeting and puts it in a folder.")
                }
                if settings.analysisEnabled {
                    ModelPicker(
                        selection: $settings.analysisModel,
                        models: catalog.textModels,
                        placeholder: "deepseek/deepseek-v4-pro",
                        cost: { CostEstimate.notesPerMeetingHour(.text($0)) }
                    )
                }
            }

            Section("Obsidian") { obsidian }

            if settings.analysisEnabled {
                Section {
                    TextEditor(text: $settings.analysisPrompt)
                        .font(.system(.caption, design: .monospaced))
                        .frame(height: 200)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(.background, in: .rect(cornerRadius: 6))
                        .overlay { RoundedRectangle(cornerRadius: 6).stroke(.separator) }
                        .accessibilityLabel("Instructions for the notes")
                } header: {
                    Text("Instructions")
                    Text("What the notes contain. Naming and filing keep working whatever you change.")
                } footer: {
                    Button("Restore Default") {
                        settings.analysisPrompt = AnalysisClient.defaultInstructions
                    }
                    .disabled(settings.analysisPrompt == AnalysisClient.defaultInstructions)
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var obsidian: some View {
        if let vault = model.obsidianVaultURL {
            SetupRow(title: vault.lastPathComponent, detail: "Your meetings are in its “Meetings” folder.") {
                HStack {
                    if model.obsidianVaultLinked {
                        DoneLabel("Linked")
                    } else {
                        Button("Repair") { link(vault) }
                    }
                    // Leaves every meeting where it is.
                    Button("Unlink") {
                        model.unlinkObsidianVault()
                        vaultProblem = nil
                    }
                }
            }
        } else {
            SetupRow(
                title: "Show Meetings in Obsidian",
                detail: "Adds a “Meetings” folder to your vault. It doesn’t sync to Obsidian on iPhone and iPad."
            ) {
                Button("Choose Vault…", action: chooseVault)
            }
        }
        if let vaultProblem {
            Label(vaultProblem, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        }
    }

    private func chooseVault() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = "Choose the folder of your Obsidian vault."
        panel.prompt = "Link"
        let usualPlace = URL(filePath: AppSettings.defaultObsidianVaultPath)
        if FileManager.default.fileExists(atPath: usualPlace.path) { panel.directoryURL = usualPlace }
        if panel.runModal() == .OK, let vault = panel.url { link(vault) }
    }

    private func link(_ vault: URL) {
        do {
            try model.linkObsidianVault(at: vault)
            vaultProblem = nil
        } catch {
            vaultProblem = "The vault couldn’t be linked. \(error.localizedDescription)"
        }
    }
}

private extension View {
    // Settings panes size to their content and the window follows, instead
    // of a fixed window with scrolling panes.
    func settingsPane() -> some View {
        frame(width: 520)
            .fixedSize(horizontal: false, vertical: true)
            .scrollDisabled(true)
            // Don't open with a text field's contents selected.
            .onAppear {
                DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) }
            }
    }
}
