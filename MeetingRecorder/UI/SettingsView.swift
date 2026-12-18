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
                if #available(macOS 27.3, *) {
                    Toggle(isOn: $settings.usesSystemLiveActivity) {
                        Text("Show live controls as a Live Activity")
                        Text("In the Dynamic Island, or in the menu bar on Macs without one.")
                    }
                }
                Toggle(isOn: $settings.showsNotchOverlay) {
                    Text("Show live controls at the top of the screen")
                    Text(overlayFootnote)
                }
                Toggle("Rest at the camera notch when idle", isOn: $settings.showsIdleNotchBar)
                    .disabled(!settings.showsNotchOverlay)
            }

        }
        .formStyle(.grouped)
    }

    private var overlayFootnote: String {
        if model.systemLiveActivityAvailable {
            return "Used when macOS can't show the Live Activity."
        }
        return "Off: the meeting prompt arrives as a notification."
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

// A native menu of OpenRouter's models, each with its price as the menu
// item's subtitle so prices line up. A short list (speech-to-text) is one
// menu with provider sections; a long one (hundreds of text models) puts each
// provider in a submenu so the menu fits on screen. The current model is
// checked, a model that isn't listed stays selected, and "Other…" takes any
// model ID. SwiftUI menus drop item subtitles, so this is an NSPopUpButton.
private struct ModelPicker: View {
    @Binding var selection: String
    let models: [CatalogModel]
    let placeholder: String
    let pricing: (CatalogModel) -> ModelPricing
    @State private var editingCustom = false
    @State private var customID = ""

    var body: some View {
        LabeledContent("Model") {
            ModelMenuButton(
                title: currentLabel,
                selection: selection,
                models: models,
                price: { Self.shortPrice(pricing($0)) },
                select: { selection = $0 },
                other: {
                    customID = selection
                    editingCustom = true
                }
            )
            .fixedSize()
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

    private var currentLabel: String {
        models.first(where: { $0.id == selection })?.shortName ?? (selection.isEmpty ? placeholder : selection)
    }

    static func shortPrice(_ pricing: ModelPricing) -> String {
        switch pricing {
        case let .perSecond(price):
            return "\(CostEstimate.dollars(price * 3600)) per hour of audio"
        case let .perToken(prompt, completion):
            return "\(CostEstimate.perMillion(prompt)) in · \(CostEstimate.perMillion(completion)) out per million tokens"
        case .free:
            return "Free"
        case .unknown:
            return "Price not listed"
        }
    }
}

private struct ModelMenuButton: NSViewRepresentable {
    let title: String
    let selection: String
    let models: [CatalogModel]
    let price: (CatalogModel) -> String
    let select: (String) -> Void
    let other: () -> Void

    private static let flatLimit = 60
    // Labs whose models people pick most; the rest go under More Providers.
    private static let leadingProviders: Set<String> = [
        "anthropic", "deepseek", "google", "meta-llama", "mistralai",
        "moonshotai", "openai", "qwen", "x-ai", "z-ai",
    ]

    @MainActor
    final class Coordinator: NSObject {
        var select: (String) -> Void = { _ in }
        var other: () -> Void = {}
        var builtFor: [String] = []

        @objc func pick(_ item: NSMenuItem) {
            if let id = item.representedObject as? String { select(id) }
        }

        @objc func pickOther(_ item: NSMenuItem) {
            other()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.setContentHuggingPriority(.required, for: .horizontal)
        // A pop-up is as wide as its longest item; keep the name beside the
        // chevron, like the other pop-ups in the form.
        button.alignment = .right
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        let coordinator = context.coordinator
        coordinator.select = select
        coordinator.other = other
        // Rebuilding hundreds of items on every SwiftUI update is wasteful;
        // only rebuild when the list or the selection changes.
        let signature = [title, selection] + models.map(\.id)
        guard signature != coordinator.builtFor else { return }
        coordinator.builtFor = signature
        // A short list is a pop-up that opens on the checked model; a long
        // one is a pull-down of provider submenus.
        button.pullsDown = models.count > Self.flatLimit
        button.menu = menu(coordinator)
        if !button.pullsDown,
           let index = button.menu?.items.firstIndex(where: { $0.representedObject as? String == selection }) {
            button.selectItem(at: index)
        }
    }

    private func menu(_ coordinator: Coordinator) -> NSMenu {
        let menu = NSMenu()
        if models.count > Self.flatLimit {
            // A pull-down button shows its first item as its title.
            menu.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
        }

        let groups = Dictionary(grouping: models, by: \.provider)
            .map { (slug: $0.key, name: $0.value.first?.providerName ?? $0.key, models: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        if !models.contains(where: { $0.id == selection }) {
            let current = NSMenuItem(title: selection.isEmpty ? title : selection, action: nil, keyEquivalent: "")
            current.state = .on
            current.subtitle = "Not in OpenRouter's list"
            current.representedObject = selection
            menu.addItem(current)
            menu.addItem(.separator())
        }

        if models.count <= Self.flatLimit {
            for group in groups {
                menu.addItem(.sectionHeader(title: group.name))
                group.models.forEach { menu.addItem(item($0, coordinator)) }
            }
        } else {
            if let current = models.first(where: { $0.id == selection }) {
                menu.addItem(item(current, coordinator))
                menu.addItem(.separator())
            }
            for group in groups where Self.leadingProviders.contains(group.slug) {
                menu.addItem(submenu(group.name, group.models, coordinator))
            }
            let more = NSMenuItem(title: "More Providers", action: nil, keyEquivalent: "")
            more.submenu = NSMenu()
            for group in groups where !Self.leadingProviders.contains(group.slug) {
                more.submenu?.addItem(submenu(group.name, group.models, coordinator))
            }
            menu.addItem(more)
        }

        menu.addItem(.separator())
        let other = NSMenuItem(title: "Other…", action: #selector(Coordinator.pickOther(_:)), keyEquivalent: "")
        other.target = coordinator
        menu.addItem(other)
        return menu
    }

    private func submenu(_ name: String, _ models: [CatalogModel], _ coordinator: Coordinator) -> NSMenuItem {
        let parent = NSMenuItem(title: name, action: nil, keyEquivalent: "")
        let menu = NSMenu()
        models.forEach { menu.addItem(item($0, coordinator)) }
        parent.submenu = menu
        if models.contains(where: { $0.id == selection }) { parent.state = .mixed }
        return parent
    }

    private func item(_ model: CatalogModel, _ coordinator: Coordinator) -> NSMenuItem {
        let item = NSMenuItem(title: model.shortName, action: #selector(Coordinator.pick(_:)), keyEquivalent: "")
        item.target = coordinator
        item.representedObject = model.id
        item.subtitle = price(model)
        item.state = model.id == selection ? .on : .off
        return item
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
