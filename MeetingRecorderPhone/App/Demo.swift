#if DEBUG
import Foundation

// `--demo` runs the app with made-up meetings, a folder and settings of its
// own, and an OpenRouter that answers from here. The interface tests use it,
// so a recording goes all the way to its notes without a key or a network.
// `--demo-empty` starts without meetings, and `--demo-keep` leaves what the
// last run left behind.
@MainActor
struct Demo {
    static let current: Demo? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--demo") else { return nil }
        return Demo(isEmpty: arguments.contains("--demo-empty"), keeps: arguments.contains("--demo-keep"))
    }()

    let root = URL.temporaryDirectory.appending(path: "Demo", directoryHint: .isDirectory)
    let settings: AppSettings
    let session: URLSession
    let keys = KeyStorage(hasKey: { true }, load: { "demo" }, save: { _ in }, delete: {})

    private init(isEmpty: Bool, keeps: Bool) {
        let suite = "Demo"
        if !keeps {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        settings.syncsNotes = false
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DemoServer.self]
        session = URLSession(configuration: configuration)
        if !isEmpty, !keeps { fill(TranscriptStore(rootURL: root)) }
    }

    private func fill(_ store: TranscriptStore) {
        let today = Calendar.current.startOfDay(for: .now)
        func add(_ title: String, _ folder: String?, daysAgo: Int, hour: Double, minutes: Double, notes: String?, attendees: [String] = []) {
            let note = MeetingNote(
                id: UUID(),
                title: title,
                sourceApplication: daysAgo == 0 ? "iPhone" : "Google Meet",
                startedAt: min(.now, today.addingTimeInterval((hour - Double(daysAgo) * 24) * 3600)),
                duration: minutes * 60,
                cost: 0.03,
                audioFilename: nil,
                analysisMarkdown: notes,
                transcriptMarkdown: DemoServer.transcript,
                transcriptFilename: nil,
                attendees: attendees
            )
            _ = try? store.save(note, folder: folder)
        }
        add("Weekly Product Sync", "Product", daysAgo: 0, hour: 9.5, minutes: 32, notes: DemoServer.notes, attendees: ["Priya Shah", "Tom Becker"])
        add("Onboarding Interview with Lena", "Research", daysAgo: 1, hour: 14, minutes: 47, notes: DemoServer.notes)
        add("Pricing Page Review", "Product", daysAgo: 1, hour: 11, minutes: 25, notes: AnalysisPlaceholder.unavailable("OpenRouter is out of credits"))
        add("Quarterly Planning", nil, daysAgo: 4, hour: 10, minutes: 58, notes: DemoServer.notes)
        add("Interview Debrief", "Hiring", daysAgo: 12, hour: 16, minutes: 18, notes: DemoServer.notes)
    }
}

// Answers what the app asks OpenRouter.
private final class DemoServer: URLProtocol, @unchecked Sendable {
    static let notes = """
        ## Summary

        The team went through the results of the onboarding test. New users now finish setup in about four minutes, down from nine, but one in five still stops at the import step.

        Priya suggested showing a sample project first and asking for the import later. Tom was worried that people would confuse the sample with their own work. They agreed to label it clearly and to test both versions.

        ## Key details

        - Setup takes **4 minutes**, down from 9
        - 21% of new users stop at the import step
        - The test starts on Monday with 200 people

        ## Decisions

        - Show a sample project before asking for an import
        - Keep the old version for half of the new users

        ## Action items

        - [ ] Write the copy for the sample project (Priya)
        - [ ] Set up the test (Tom)

        ## Open questions

        - Should the sample project disappear by itself?
        """

    static let transcript = """
        Okay, let's start with onboarding. The new flow has been live for a week and setup takes about four minutes now, down from nine.

        That's a big difference. Where do people still get stuck?

        The import step. About one in five stops there. I think we ask too early, before anyone has seen what the product does.
        """

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let path = request.url?.path ?? ""
        let answer: [String: Any]
        if path.hasSuffix("/transcriptions") {
            answer = ["text": Self.transcript, "usage": ["cost": 0.001]]
        } else if path.hasSuffix("/completions") {
            let text = "Title: Onboarding Test Results\nFolder: Product\n\n\(Self.notes)"
            answer = ["choices": [["message": ["content": text]]], "usage": ["cost": 0.002]]
        } else if path.hasSuffix("/models") {
            func model(_ id: String, _ name: String, _ prompt: String, _ completion: String) -> [String: Any] {
                ["id": id, "name": name, "pricing": ["prompt": prompt, "completion": completion]]
            }
            answer = ["data": request.url?.query()?.contains("transcription") == true
                ? [model("openai/whisper-large-v3", "OpenAI: Whisper Large V3", "0.0000185", "0")]
                : [model("deepseek/deepseek-v4-pro", "DeepSeek: DeepSeek V4 Pro", "0.0000005", "0.000002")]]
        } else {
            answer = ["data": ["usage_monthly": 1.84, "limit_remaining": NSNull(), "is_free_tier": false]]
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: answer)) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
}
#endif
