import SwiftUI

struct PhoneSettingsView: View {
    let model: PhoneModel
    @ObservedObject private var settings: AppSettings
    @ObservedObject private var account: OpenRouterAccount
    @ObservedObject private var catalog: ModelCatalog
    @ObservedObject private var cloud: CloudLibrary
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isEnteringKey = false
    @State private var isSigningOut = false

    init(model: PhoneModel) {
        self.model = model
        settings = model.settings
        account = model.account
        catalog = model.catalog
        cloud = model.cloud
    }

    var body: some View {
        NavigationStack {
            Form {
                accountSection
                transcription
                notes
                iCloud
                recording
                about
            }
            // Not on the section: a form hands its modifiers to every row, and
            // each of them would present the page.
            .navigationDestination(isPresented: $isEnteringKey) { KeyEntryView(account: account) }
            .settingsPage()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", role: .close) { dismiss() } }
            }
        }
        .signInPage(of: model)
        .phoneAlert(of: model)
        .onAppear {
            model.refreshAccess()
            account.refresh()
            catalog.refreshIfStale()
        }
    }

    // MARK: - OpenRouter

    private var accountSection: some View {
        let summary = AccountSummary(account.status)
        return Section {
            HStack(spacing: 12) {
                mark(summary.mark)
                VStack(alignment: .leading, spacing: 2) {
                    Text(summary.title)
                    Text(summary.detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if let notice = summary.notice {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(notice.title)
                        Text(notice.detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    mark(.warning)
                }
                Button(notice.action.title) { perform(notice.action) }
            }
            ForEach(summary.actions, id: \.title) { action in
                Button(action.title, role: action == .signOut ? .destructive : nil) { perform(action) }
            }
            if summary.offersKeyEntry {
                Button("Use an API Key Instead…") { isEnteringKey = true }
            }
        } header: {
            Text("OpenRouter Account")
        } footer: {
            Text("Transcribes the audio and writes the notes, billed to your account.")
        }
        .confirmationDialog("Sign out of OpenRouter?", isPresented: $isSigningOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive, action: account.signOut)
        } message: {
            Text("Recordings are kept, but can’t be transcribed until you sign in again.")
        }
    }

    @ViewBuilder
    private func mark(_ mark: AccountSummary.Mark?) -> some View {
        switch mark {
        case .working: ProgressView()
        case .good: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case nil: EmptyView()
        }
    }

    private func perform(_ action: AccountSummary.Action) {
        switch action {
        case .signIn: account.signIn()
        case .cancel: account.cancelSignIn()
        case .signOut: isSigningOut = true
        case .checkAgain: account.checkSavedKey()
        case let .fix(fix): model.fix(fix)
        }
    }

    // MARK: - Transcript and notes

    private var transcription: some View {
        Section {
            ModelLink(
                selection: $settings.transcriptionModel,
                models: catalog.transcriptionModels,
                cost: { CostEstimate.transcriptionPerMeetingHour(.transcription($0)) }
            )
            Picker("Spoken Language", selection: $settings.transcriptionLanguage) {
                ForEach(AppSettings.transcriptionLanguages, id: \.code) { Text($0.name).tag($0.code) }
            }
            LabeledContent("One-Hour Meeting", value: oneHourMeeting)
        } header: {
            Text("Transcription")
        } footer: {
            Text(settings.analysisEnabled
                ? "The cost of its transcript and notes, at OpenRouter’s current prices."
                : "The cost of its transcript, at OpenRouter’s current prices.")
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

    private var notes: some View {
        Section {
            Toggle("Write Notes", isOn: $settings.analysisEnabled.animation(reduceMotion ? .easeOut(duration: 0.2) : .smooth(duration: 0.3)))
            if settings.analysisEnabled {
                ModelLink(
                    selection: $settings.analysisModel,
                    models: catalog.textModels,
                    cost: { CostEstimate.notesPerMeetingHour(.text($0)) }
                )
                NavigationLink("Instructions") { InstructionsView(settings: settings) }
            }
        } header: {
            Text("Notes")
        } footer: {
            Text("After each meeting. This also names it and puts it in a folder.")
        }
    }

    // MARK: - iCloud

    private var iCloud: some View {
        Section {
            Toggle("Keep Notes in iCloud Drive", isOn: Binding(
                get: { settings.syncsNotes },
                set: model.setSyncsNotes
            ))
            .disabled(!model.canMoveNotes)
            if model.isMovingNotes {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Moving your notes…")
                        .foregroundStyle(.secondary)
                }
            } else if let problem = model.cloudProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                if settings.syncsNotes { Button("Try Again", action: model.connectToCloud) }
            } else if cloud.downloading > 0 {
                LabeledContent("Still in iCloud", value: cloud.downloading == 1 ? "1 file" : "\(cloud.downloading) files")
            }
        } header: {
            Text("iCloud")
        } footer: {
            Text("Notes and transcripts are then also on your Mac, when the same setting is on there. Recordings stay on this iPhone.")
        }
    }

    // MARK: - Recording

    private var recording: some View {
        Section {
            Toggle("Keep Audio", isOn: $settings.keepRecordings)
            Toggle("Use My Calendar", isOn: Binding(get: { settings.usesCalendar }, set: model.setUsesCalendar))
            if settings.usesCalendar, model.calendarAccess == .denied {
                Button("Allow Calendar Access…", action: model.openSystemSettings)
            }
            switch model.notificationAccess {
            case .allowed: LabeledContent("Notifications", value: "On")
            case .notAsked: Button("Turn On Notifications…", action: model.askForNotifications)
            case .denied: Button("Turn On Notifications…", action: model.openSystemSettings)
            }
        } header: {
            Text("Recording")
        } footer: {
            Text("Without Keep Audio, a recording is deleted once it’s transcribed. The calendar names recordings and lists who was there.")
        }
    }

    private var about: some View {
        Section {
            Link("Help", destination: AppLinks.help)
            LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
        }
    }
}

// MARK: - Pages

private struct InstructionsView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        TextEditor(text: $settings.analysisPrompt)
            .font(.callout.monospaced())
            .padding(.horizontal, 12)
            .settingsPage()
            .navigationTitle("Instructions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Restore Default") { settings.analysisPrompt = AnalysisClient.defaultInstructions }
                        .disabled(settings.analysisPrompt == AnalysisClient.defaultInstructions)
                }
            }
    }
}

private struct KeyEntryView: View {
    let account: OpenRouterAccount
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var problem: String?
    @State private var isChecking = false

    var body: some View {
        Form {
            Section {
                SecureField("API Key", text: $key, prompt: Text("sk-or-v1-…"))
                    // VoiceOver would only read the example.
                    .accessibilityLabel("API Key")
                    .onSubmit(save)
                    .disabled(isChecking)
                Link("Create a Key at OpenRouter…", destination: AppLinks.keys)
            } footer: {
                if let problem {
                    Text(problem).foregroundStyle(.red)
                } else {
                    Text("It’s checked at OpenRouter first, then kept in this iPhone’s keychain.")
                }
            }
        }
        .settingsPage()
        .navigationTitle("API Key")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(isChecking ? "Checking…" : "Save", action: save)
                    .disabled(isChecking || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onChange(of: key) { problem = nil }
    }

    private func save() {
        guard !isChecking else { return }
        isChecking = true
        Task {
            defer { isChecking = false }
            do {
                try await account.use(key)
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

// MARK: - Models

private struct ModelLink: View {
    @Binding var selection: String
    let models: [CatalogModel]
    let cost: (CatalogModel) -> Double?

    var body: some View {
        NavigationLink {
            ModelList(selection: $selection, models: models, cost: cost)
        } label: {
            LabeledContent("Model", value: models.first { $0.id == selection }?.shortName ?? selection)
                .lineLimit(1)
        }
    }
}

// OpenRouter's models by provider, each with what it costs for an hour of
// meeting. Any other ID can be typed into the search field.
private struct ModelList: View {
    @Binding var selection: String
    let models: [CatalogModel]
    let cost: (CatalogModel) -> Double?
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        let typed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let groups = Dictionary(grouping: models.filter { typed.isEmpty || matches($0, typed) }, by: \.provider).values
            .sorted { $0[0].providerName.localizedStandardCompare($1[0].providerName) == .orderedAscending }

        List {
            if typed.isEmpty, !models.contains(where: { $0.id == selection }) {
                row(selection, "Not in OpenRouter’s list", id: selection)
            }
            ForEach(groups, id: \.first!.provider) { group in
                Section(group[0].providerName) {
                    ForEach(group) { row($0.shortName, CostEstimate.menuLabel(cost($0)), id: $0.id) }
                }
            }
            if typed.contains("/"), !models.contains(where: { $0.id == typed }) {
                row("Use “\(typed)”", "Any OpenRouter model ID", id: typed)
            }
        }
        .searchable(text: $search, prompt: "Name or model ID")
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .settingsPage()
        .navigationTitle("Model")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func matches(_ model: CatalogModel, _ text: String) -> Bool {
        model.name.localizedStandardContains(text) || model.id.localizedStandardContains(text)
    }

    private func row(_ title: String, _ detail: String, id: String) -> some View {
        Button {
            selection = id
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(.primary)
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if id == selection {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                        .accessibilityLabel("Selected")
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
