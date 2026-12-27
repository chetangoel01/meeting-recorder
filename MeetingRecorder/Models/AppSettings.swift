#if os(macOS)
import AppKit
#endif
import Foundation

@MainActor
final class AppSettings: ObservableObject {
    private enum Key {
        static let hasSeenWelcome = "hasSeenWelcome"
        // From when the calendar was only a backup.
        static let usesCalendar = "calendarBackup"
        static let keepRecordings = "keepRecordings"
        static let transcriptionModel = "transcriptionModel"
        static let transcriptionLanguage = "transcriptionLanguage"
        static let microphoneID = "microphoneID"
        static let analysisEnabled = "analysisEnabled"
        static let analysisModel = "analysisModel"
        static let analysisPrompt = "analysisPrompt"
        static let obsidianVaultPath = "obsidianVaultPath"
        static let showsNotchOverlay = "showsNotchOverlay"
        static let usesSystemLiveActivity = "usesSystemLiveActivity"
        static let newMeetings = "newMeetings"
        static let syncsNotes = "syncsNotes"
        static let cloudNotesPath = "cloudNotesPath"
    }

    // On from the start, but macOS asks for access first, and that waits
    // until the user switches it on.
    @Published var usesCalendar: Bool {
        didSet { defaults.set(usesCalendar, forKey: Key.usesCalendar) }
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

    // Whether the notes are kept in iCloud Drive, for the Mac and the iPhone.
    // On the iPhone that is most of the point; on the Mac, notes that have
    // always been there only move when asked to.
    @Published var syncsNotes: Bool {
        didSet { defaults.set(syncsNotes, forKey: Key.syncsNotes) }
    }

    // Where the notes were in iCloud Drive the last time, so they can be
    // listed at once while the system still looks it up.
    var cloudNotesURL: URL? {
        get { defaults.string(forKey: Key.cloudNotesPath).map { URL(filePath: $0, directoryHint: .isDirectory) } }
        set { defaults.set(newValue?.path, forKey: Key.cloudNotesPath) }
    }

    // The welcome window has done its work and isn't shown again.
    var hasSeenWelcome: Bool {
        get { defaults.bool(forKey: Key.hasSeenWelcome) }
        set { defaults.set(newValue, forKey: Key.hasSeenWelcome) }
    }

    // Meetings that finished and haven't been looked at yet, so they are
    // still marked as new after a restart.
    var newMeetings: Set<UUID> {
        get { Set((defaults.stringArray(forKey: Key.newMeetings) ?? []).compactMap(UUID.init(uuidString:))) }
        set { defaults.set(newValue.map(\.uuidString), forKey: Key.newMeetings) }
    }

    static let transcriptionLanguages: [(code: String, name: String)] = [
        ("", "Auto-detect"),
        ("en", "English"), ("es", "Spanish"), ("fr", "French"), ("de", "German"),
        ("it", "Italian"), ("pt", "Portuguese"), ("nl", "Dutch"), ("ru", "Russian"),
        ("hi", "Hindi"), ("ur", "Urdu"), ("ar", "Arabic"), ("zh", "Chinese"),
        ("ja", "Japanese"), ("ko", "Korean"), ("tr", "Turkish"), ("pl", "Polish"),
    ]

#if os(macOS)
    static let defaultObsidianVaultPath = NSString(
        string: "~/Library/Mobile Documents/iCloud~md~obsidian/Documents/Vault"
    ).expandingTildeInPath
#endif

    private let defaults: UserDefaults

    static func builtInDisplayHasCameraHousing() -> Bool {
#if os(macOS)
        guard let screen = NSScreen.builtIn else { return false }
        return screen.auxiliaryTopLeftArea != nil && screen.auxiliaryTopRightArea != nil
#else
        return false
#endif
    }

    init(defaults: UserDefaults = .standard, hasCameraHousing: Bool? = nil) {
        self.defaults = defaults
#if os(macOS)
        let isMac = true
#else
        let isMac = false
#endif
        // The iPhone has no welcome window that asks for the calendar.
        usesCalendar = defaults.object(forKey: Key.usesCalendar) as? Bool ?? isMac
        syncsNotes = defaults.object(forKey: Key.syncsNotes) as? Bool ?? !isMac
        keepRecordings = defaults.object(forKey: Key.keepRecordings) as? Bool ?? false
        microphoneID = defaults.string(forKey: Key.microphoneID) ?? ""
        transcriptionModel = defaults.string(forKey: Key.transcriptionModel) ?? "openai/whisper-large-v3"
        transcriptionLanguage = defaults.string(forKey: Key.transcriptionLanguage) ?? "en"
        analysisEnabled = defaults.object(forKey: Key.analysisEnabled) as? Bool ?? true
        analysisModel = defaults.string(forKey: Key.analysisModel) ?? "deepseek/deepseek-v4-pro"
        analysisPrompt = defaults.string(forKey: Key.analysisPrompt) ?? AnalysisClient.defaultInstructions
        obsidianVaultPath = defaults.string(forKey: Key.obsidianVaultPath) ?? ""
        showsNotchOverlay = defaults.object(forKey: Key.showsNotchOverlay) as? Bool
            ?? (hasCameraHousing ?? Self.builtInDisplayHasCameraHousing())
        usesSystemLiveActivity = defaults.object(forKey: Key.usesSystemLiveActivity) as? Bool ?? true
    }
}
