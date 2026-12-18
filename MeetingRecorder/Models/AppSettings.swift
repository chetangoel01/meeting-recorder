import AppKit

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
        static let usesSystemLiveActivity = "usesSystemLiveActivity"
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

    // The live overlay around the camera. On by default on Macs with a camera
    // housing (the pill on OLED MacBook Pros, the notch on earlier ones),
    // where it plays the role of the Dynamic Island: the meeting prompt and
    // the recording controls appear there. Without a housing it is off by
    // default, because the middle of the menu bar belongs to app menus; the
    // menu bar item and notifications carry everything instead.
    @Published var showsNotchOverlay: Bool {
        didSet { defaults.set(showsNotchOverlay, forKey: Key.showsNotchOverlay) }
    }

    // On macOS 27.3 and later, live controls are a system Live Activity: in
    // the Dynamic Island on Macs that have one, in the menu bar on the rest.
    // On by default on every Mac, because the system places it where it
    // belongs; the camera overlay above covers earlier macOS.
    @Published var usesSystemLiveActivity: Bool {
        didSet { defaults.set(usesSystemLiveActivity, forKey: Key.usesSystemLiveActivity) }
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

    static func builtInDisplayHasCameraHousing() -> Bool {
        guard let screen = NSScreen.builtIn else { return false }
        return screen.auxiliaryTopLeftArea != nil && screen.auxiliaryTopRightArea != nil
    }

    init(defaults: UserDefaults = .standard, hasCameraHousing: Bool? = nil) {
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
        showsNotchOverlay = defaults.object(forKey: Key.showsNotchOverlay) as? Bool
            ?? (hasCameraHousing ?? Self.builtInDisplayHasCameraHousing())
        usesSystemLiveActivity = defaults.object(forKey: Key.usesSystemLiveActivity) as? Bool ?? true
    }
}
