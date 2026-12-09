import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var settings: AppSettings
    @State private var tab = Tab.general

    private enum Tab: Hashable {
        case general, recording, transcription, notes
    }

    init(model: AppModel) {
        self.model = model
        settings = model.settings
    }

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettingsPane(model: model, settings: settings)
                .settingsPane()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(Tab.general)
            RecordingSettingsPane(model: model, settings: settings)
                .settingsPane()
                .tabItem { Label("Recording", systemImage: "record.circle") }
                .tag(Tab.recording)
            TranscriptionSettingsPane(model: model, settings: settings)
                .settingsPane()
                .tabItem { Label("Transcription", systemImage: "waveform") }
                .tag(Tab.transcription)
            NotesSettingsPane(model: model, settings: settings)
                .settingsPane()
                .tabItem { Label("Notes", systemImage: "text.document") }
                .tag(Tab.notes)
        }
        .onAppear {
            model.refreshPermissionState()
            // Open where something needs doing: missing access, then a
            // missing API key.
            if model.needsRecordingAccess {
                tab = .recording
            } else if !model.hasAPIKey {
                tab = .transcription
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshPermissionState()
        }
    }
}

private struct GeneralSettingsPane: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: Binding(
                    get: { settings.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }
                ))
            }

            Section {
                Toggle("Use calendar meeting links as a backup", isOn: $settings.calendarBackup)
                    .onChange(of: settings.calendarBackup) {
                        Task { await model.enableCalendarBackup() }
                    }
                if settings.calendarBackup, !model.calendarAuthorized {
                    PermissionRow(
                        title: "Calendar",
                        state: model.calendarAccessState,
                        allow: { Task { await model.enableCalendarBackup() } },
                        openSettings: model.openCalendarPrivacySettings
                    )
                }
                Text("Calendar events also name recordings and add attendees to notes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Notifications") {
                    Button("Open Notification Settings…", action: openNotificationSettings)
                }
                Toggle("Show live controls at the top of the screen", isOn: $settings.showsNotchOverlay)
                Toggle("Rest at the camera notch when idle", isOn: $settings.showsIdleNotchBar)
                    .disabled(!settings.showsNotchOverlay)
                Text("Off: the meeting prompt arrives as a notification.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        }
        .formStyle(.grouped)
    }

    private func openNotificationSettings() {
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(bundleID)") {
            NSWorkspace.shared.open(url)
        }
    }
}

private struct RecordingSettingsPane: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    @State private var microphones: [ScreenAudioRecorder.MicrophoneDevice] = []

    var body: some View {
        Form {
            Section("Access") {
                PermissionRow(
                    title: "Microphone",
                    state: model.microphoneAccessState,
                    allow: { Task { await model.requestMicrophoneAccess() } },
                    openSettings: { model.openPrivacySettings(for: .microphone) }
                )
                PermissionRow(
                    title: "Screen and system audio",
                    state: model.screenAccessState,
                    allow: model.requestScreenAccess,
                    openSettings: { model.openPrivacySettings(for: .screen) }
                )
                if model.screenAccessState != .allowed {
                    Text("macOS may ask you to reopen the app after allowing screen and system audio.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Picker("Microphone", selection: $settings.microphoneID) {
                    Text("System default").tag("")
                    ForEach(microphones) { microphone in
                        Text(microphone.name).tag(microphone.id)
                    }
                    if !settings.microphoneID.isEmpty, !microphones.contains(where: { $0.id == settings.microphoneID }) {
                        Text("Previously selected (not attached)").tag(settings.microphoneID)
                    }
                }
                Text("If it isn't attached, the system default is used.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Keep audio after successful transcription", isOn: $settings.keepRecordings)
                Button("Show Transcript Folder", action: model.revealTranscripts)
            }
        }
        .formStyle(.grouped)
        .onAppear { microphones = ScreenAudioRecorder.availableMicrophones() }
    }
}

private struct TranscriptionSettingsPane: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    @State private var apiKey = ""
    @State private var keyMessage: String?

    var body: some View {
        Form {
            Section("OpenRouter") {
                SecureField(
                    "API key",
                    text: $apiKey,
                    prompt: Text(model.hasAPIKey ? "Saved in Keychain" : "sk-or-v1-…")
                )
                HStack {
                    Button(model.hasAPIKey ? "Replace key" : "Save key") {
                        do {
                            try model.saveAPIKey(apiKey)
                            apiKey = ""
                            keyMessage = "Saved securely in Keychain."
                        } catch {
                            keyMessage = error.localizedDescription
                        }
                    }
                    .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if model.hasAPIKey {
                        Label("Ready", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                    Spacer()
                }
                if let keyMessage {
                    Text(keyMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                TextField(
                    "Model",
                    text: $settings.transcriptionModel,
                    prompt: Text("openai/whisper-large-v3")
                )
                Picker("Language", selection: $settings.transcriptionLanguage) {
                    ForEach(AppSettings.transcriptionLanguages, id: \.code) { language in
                        Text(language.name).tag(language.code)
                    }
                }
                Text("Set this if transcripts switch language mid-meeting.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        }
        .formStyle(.grouped)
    }
}

private struct NotesSettingsPane: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    @State private var vaultLinkMessage: String?

    var body: some View {
        Form {
            Section {
                Toggle("Write meeting notes with an LLM", isOn: $settings.analysisEnabled)
                if settings.analysisEnabled {
                    TextField(
                        "Model",
                        text: $settings.analysisModel,
                        prompt: Text("deepseek/deepseek-v4-pro")
                    )
                }
                Text("Writes notes, names the meeting, and files it into a folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Obsidian") {
                if let vaultURL = model.obsidianVaultURL {
                    LabeledContent("Vault") {
                        HStack(spacing: 8) {
                            Text(vaultURL.lastPathComponent)
                            if model.obsidianVaultLinked {
                                Label("Linked", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            } else {
                                Button("Repair link") { linkVault(at: vaultURL) }
                            }
                        }
                    }
                    Button("Unlink vault") {
                        model.unlinkObsidianVault()
                        vaultLinkMessage = nil
                    }
                    Text("Unlinking leaves your meetings in place.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button("Link Obsidian vault…") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.message = "Choose your Obsidian vault folder. A “Meetings” link to the meeting library will be created inside it."
                        let defaultVault = URL(filePath: AppSettings.defaultObsidianVaultPath)
                        if FileManager.default.fileExists(atPath: defaultVault.path) {
                            panel.directoryURL = defaultVault
                        }
                        if panel.runModal() == .OK, let url = panel.url {
                            linkVault(at: url)
                        }
                    }
                    Text("Adds a “Meetings” folder to your vault that points at the library. It doesn't sync to Obsidian mobile.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let vaultLinkMessage {
                    Text(vaultLinkMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if settings.analysisEnabled {
                Section("Notes prompt") {
                    TextEditor(text: $settings.analysisPrompt)
                        .font(.system(.caption, design: .monospaced))
                        .frame(height: 200)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color(nsColor: .textBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(.separator, lineWidth: 1)
                        )
                    HStack {
                        Text("Titling and filing keep working whatever you change.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Reset to default") {
                            settings.analysisPrompt = AnalysisClient.defaultInstructions
                        }
                        .disabled(settings.analysisPrompt == AnalysisClient.defaultInstructions)
                    }
                }
            }

        }
        .formStyle(.grouped)
    }

    private func linkVault(at url: URL) {
        do {
            try model.linkObsidianVault(at: url)
            vaultLinkMessage = "Linked. Open Obsidian and look for the “Meetings” folder."
        } catch {
            vaultLinkMessage = "The vault couldn't be linked: \(error.localizedDescription)"
        }
    }
}

// One control per state: a button to ask while macOS hasn't asked yet, a
// link to System Settings once it has said no, and a quiet "Allowed" when
// there is nothing to do.
private struct PermissionRow: View {
    let title: String
    let state: AccessState
    let allow: () -> Void
    let openSettings: () -> Void

    var body: some View {
        LabeledContent(title) {
            switch state {
            case .allowed:
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .notAsked:
                Button("Allow…", action: allow)
            case .denied:
                Button("Open System Settings…", action: openSettings)
            }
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
