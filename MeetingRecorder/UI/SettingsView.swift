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
            model.modelCatalog.refreshIfStale()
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
                Toggle(isOn: $settings.showsNotchOverlay) {
                    Text("Show live controls at the top of the screen")
                    Text("Off: the meeting prompt arrives as a notification.")
                }
                Toggle("Rest at the camera notch when idle", isOn: $settings.showsIdleNotchBar)
                    .disabled(!settings.showsNotchOverlay)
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
                Picker("Input device", selection: $settings.microphoneID) {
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
    @ObservedObject private var catalog: ModelCatalog

    init(model: AppModel, settings: AppSettings) {
        self.model = model
        self.settings = settings
        catalog = model.modelCatalog
    }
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
                ModelPicker(
                    selection: $settings.transcriptionModel,
                    models: catalog.transcriptionModels,
                    placeholder: "openai/whisper-large-v3",
                    pricing: ModelPricing.transcription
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

            CostSection(model: model, settings: settings, catalog: catalog)

        }
        .formStyle(.grouped)
    }
}

private struct NotesSettingsPane: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    @ObservedObject private var catalog: ModelCatalog

    init(model: AppModel, settings: AppSettings) {
        self.model = model
        self.settings = settings
        catalog = model.modelCatalog
    }
    @State private var vaultLinkMessage: String?

    var body: some View {
        Form {
            Section {
                Toggle("Write meeting notes with an LLM", isOn: $settings.analysisEnabled)
                if settings.analysisEnabled {
                    ModelPicker(
                        selection: $settings.analysisModel,
                        models: catalog.textModels,
                        placeholder: "deepseek/deepseek-v4-pro",
                        pricing: ModelPricing.text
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

// A native menu of OpenRouter's models, each with its price. A short list
// (speech-to-text) is one pop-up with provider sections; a long one (hundreds
// of text models) puts each provider in a submenu so the menu fits on screen.
// A model that isn't listed stays selected, and "Other…" takes any model ID.
private struct ModelPicker: View {
    @Binding var selection: String
    let models: [CatalogModel]
    let placeholder: String
    let pricing: (CatalogModel) -> ModelPricing
    @State private var editingCustom = false
    @State private var customID = ""

    private static let otherTag = "\u{0}other"
    private static let flatLimit = 60
    // Labs whose models people pick most; the rest go under More Providers.
    private static let leadingProviders: Set<String> = [
        "anthropic", "deepseek", "google", "meta-llama", "mistralai",
        "moonshotai", "openai", "qwen", "x-ai", "z-ai",
    ]

    private var providers: [(String, [CatalogModel])] {
        Dictionary(grouping: models, by: \.provider)
            .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            .map { ($0.key, $0.value) }
    }

    private var choice: Binding<String> {
        Binding(
            get: { selection },
            set: { newValue in
                if newValue == Self.otherTag {
                    askForCustomID()
                } else {
                    selection = newValue
                }
            }
        )
    }

    var body: some View {
        Group {
            if models.count > Self.flatLimit {
                submenus
            } else {
                flat
            }
        }
        .help(selection)
        .alert("Model ID", isPresented: $editingCustom) {
            TextField(placeholder, text: $customID)
            Button("Use Model") {
                let trimmed = customID.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { selection = trimmed }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Any OpenRouter model ID, like \(placeholder).")
        }
    }

    private var flat: some View {
        Picker("Model", selection: choice) {
            if !models.contains(where: { $0.id == selection }) {
                Text(selection.isEmpty ? placeholder : selection).tag(selection)
                Divider()
            }
            ForEach(providers, id: \.0) { provider, models in
                Section(provider) {
                    ForEach(models) { row($0) }
                }
            }
            Divider()
            Text("Other…").tag(Self.otherTag)
        }
    }

    private var submenus: some View {
        let groups = providers
        return LabeledContent("Model") {
            Menu {
                // The current model first, checked, so it's always findable.
                Picker("Current", selection: choice) {
                    if let current = models.first(where: { $0.id == selection }) {
                        row(current)
                    } else {
                        Text(selection.isEmpty ? placeholder : selection).tag(selection)
                    }
                }
                .pickerStyle(.inline)
                Divider()
                ForEach(groups.filter { Self.leadingProviders.contains($0.0) }, id: \.0) { provider, models in
                    providerMenu(provider, models)
                }
                Menu("More Providers") {
                    ForEach(groups.filter { !Self.leadingProviders.contains($0.0) }, id: \.0) { provider, models in
                        providerMenu(provider, models)
                    }
                }
                Divider()
                Button("Other…") { askForCustomID() }
            } label: {
                Text(currentLabel)
            }
            .fixedSize()
        }
    }

    private func providerMenu(_ provider: String, _ models: [CatalogModel]) -> some View {
        Menu(provider) {
            Picker(provider, selection: choice) {
                ForEach(models) { row($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
    }

    // Name, with the price as the menu item's subtitle so prices line up.
    private func row(_ model: CatalogModel) -> some View {
        VStack(alignment: .leading) {
            Text(model.shortName)
            Text(Self.shortPrice(pricing(model)))
        }
        .tag(model.id)
    }

    private var currentLabel: String {
        models.first(where: { $0.id == selection })?.shortName ?? (selection.isEmpty ? placeholder : selection)
    }

    private func askForCustomID() {
        customID = selection
        editingCustom = true
    }

    static func shortPrice(_ pricing: ModelPricing) -> String {
        switch pricing {
        case let .perSecond(price):
            return "\(CostEstimate.dollars(price * 3600)) per hour of audio"
        case let .perToken(prompt, completion):
            return "\(CostEstimate.perMillion(prompt)) in · \(CostEstimate.perMillion(completion)) out per M tokens"
        case .free:
            return "Free"
        case .unknown:
            return "Price not listed"
        }
    }
}

// What the chosen models cost, from OpenRouter's live prices, and roughly
// what an hour-long meeting comes to.
private struct CostSection: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var catalog: ModelCatalog

    var body: some View {
        let transcription = catalog.transcriptionModel(settings.transcriptionModel).map(ModelPricing.transcription) ?? .unknown
        let notes = settings.analysisEnabled
            ? catalog.textModel(settings.analysisModel).map(ModelPricing.text) ?? .unknown
            : nil
        let transcriptionCost = CostEstimate.transcriptionPerMeetingHour(transcription)
        let notesCost = notes.flatMap(CostEstimate.notesPerMeetingHour)

        Section("About costs") {
            LabeledContent("Transcription", value: CostEstimate.priceLabel(transcription))
            if let notes {
                LabeledContent("Notes", value: CostEstimate.priceLabel(notes))
            }
            LabeledContent("One-hour meeting") {
                if let transcriptionCost, notes == nil || notesCost != nil {
                    Text("≈ \(CostEstimate.dollars(transcriptionCost + (notesCost ?? 0)))")
                        .monospacedDigit()
                } else {
                    Text("Not available")
                        .foregroundStyle(.secondary)
                }
            }
            Text(footnote)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var footnote: String {
        var text = "Estimates from OpenRouter's current prices. Both sides of a call are transcribed, so an hour of meeting is about two hours of audio."
        if let updated = catalog.lastUpdated {
            text += " Prices updated \(updated.formatted(.relative(presentation: .named)))."
        } else if catalog.isLoading {
            text += " Loading prices…"
        }
        return text + " Each meeting's Info shows what it actually cost."
    }
}
