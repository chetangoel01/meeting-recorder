import Foundation

@MainActor
final class AppSettings: ObservableObject {
    private enum Key {
        static let launchAtLogin = "launchAtLogin"
        static let calendarBackup = "calendarBackup"
        static let keepRecordings = "keepRecordings"
        static let transcriptionModel = "transcriptionModel"
        static let transcriptionLanguage = "transcriptionLanguage"
        static let microphoneID = "microphoneID"
        static let analysisEnabled = "analysisEnabled"
        static let analysisModel = "analysisModel"
        static let analysisPrompt = "analysisPrompt"
        static let obsidianVaultPath = "obsidianVaultPath"
        static let showsIdleNotchBar = "showsIdleNotchBar"
        static let showsNotchOverlay = "showsNotchOverlay"
    }

    @Published var launchAtLogin: Bool {
        didSet { defaults.set(launchAtLogin, forKey: Key.launchAtLogin) }
    }

    @Published var calendarBackup: Bool {
        didSet { defaults.set(calendarBackup, forKey: Key.calendarBackup) }
    }

    @Published var keepRecordings: Bool {
        didSet { defaults.set(keepRecordings, forKey: Key.keepRecordings) }
    }

    // AVCaptureDevice uniqueID of the microphone to record from; empty means
    // the system default input. A device that is no longer attached falls
    // back to the default at recording time rather than failing the recording.
    @Published var microphoneID: String {
        didSet { defaults.set(microphoneID, forKey: Key.microphoneID) }
    }

    @Published var transcriptionModel: String {
        didSet { defaults.set(transcriptionModel, forKey: Key.transcriptionModel) }
    }

    // ISO-639-1 code sent as Whisper's language hint; empty means auto-detect.
    @Published var transcriptionLanguage: String {
        didSet { defaults.set(transcriptionLanguage, forKey: Key.transcriptionLanguage) }
    }

    @Published var analysisEnabled: Bool {
        didSet { defaults.set(analysisEnabled, forKey: Key.analysisEnabled) }
    }

    @Published var analysisModel: String {
        didSet { defaults.set(analysisModel, forKey: Key.analysisModel) }
    }

    @Published var analysisPrompt: String {
        didSet { defaults.set(analysisPrompt, forKey: Key.analysisPrompt) }
    }

    @Published var obsidianVaultPath: String {
        didSet { defaults.set(obsidianVaultPath, forKey: Key.obsidianVaultPath) }
    }

    // The idle surface exists only to disappear into a physical camera
    // housing; a Mac without one draws it as a dark bar across the middle of
    // the menu bar. Switching it off leaves every active state untouched — the
    // overlay still expands at the notch, it just stops resting there.
    @Published var showsIdleNotchBar: Bool {
        didSet { defaults.set(showsIdleNotchBar, forKey: Key.showsIdleNotchBar) }
    }

    // The custom overlay at the top of the screen. Off by default: prompts and
    // results arrive as system notifications and live state sits in the menu
    // bar item, the way macOS apps are expected to behave. Turning it on adds
    // the overlay (sized to each Mac's camera housing) and quiets the
    // notifications it would duplicate.
    @Published var showsNotchOverlay: Bool {
        didSet { defaults.set(showsNotchOverlay, forKey: Key.showsNotchOverlay) }
    }

    static let transcriptionLanguages: [(code: String, name: String)] = [
        ("", "Auto-detect"),
        ("en", "English"), ("es", "Spanish"), ("fr", "French"), ("de", "German"),
        ("it", "Italian"), ("pt", "Portuguese"), ("nl", "Dutch"), ("ru", "Russian"),
        ("hi", "Hindi"), ("ur", "Urdu"), ("ar", "Arabic"), ("zh", "Chinese"),
        ("ja", "Japanese"), ("ko", "Korean"), ("tr", "Turkish"), ("pl", "Polish"),
    ]

    static let defaultObsidianVaultPath = NSString(
        string: "~/Library/Mobile Documents/iCloud~md~obsidian/Documents/Vault"
    ).expandingTildeInPath

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        launchAtLogin = defaults.object(forKey: Key.launchAtLogin) as? Bool ?? true
        calendarBackup = defaults.object(forKey: Key.calendarBackup) as? Bool ?? true
        keepRecordings = defaults.object(forKey: Key.keepRecordings) as? Bool ?? false
        microphoneID = defaults.string(forKey: Key.microphoneID) ?? ""
        transcriptionModel = defaults.string(forKey: Key.transcriptionModel) ?? "openai/whisper-large-v3"
        transcriptionLanguage = defaults.string(forKey: Key.transcriptionLanguage) ?? "en"
        analysisEnabled = defaults.object(forKey: Key.analysisEnabled) as? Bool ?? true
        analysisModel = defaults.string(forKey: Key.analysisModel) ?? "deepseek/deepseek-v4-pro"
        analysisPrompt = defaults.string(forKey: Key.analysisPrompt) ?? AnalysisClient.defaultInstructions
        obsidianVaultPath = defaults.string(forKey: Key.obsidianVaultPath) ?? ""
        showsIdleNotchBar = defaults.object(forKey: Key.showsIdleNotchBar) as? Bool ?? true
        showsNotchOverlay = defaults.object(forKey: Key.showsNotchOverlay) as? Bool ?? false
    }
}
