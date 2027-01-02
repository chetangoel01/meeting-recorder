#if DEBUG
import AVFoundation
import Foundation
import Synchronization

// `--demo` runs the app with made-up meetings, a folder and settings of its
// own, and an OpenRouter that answers from here. The interface tests use it,
// so a recording goes all the way to its notes without a key or a network.
// `--demo-empty` starts without meetings, and `--demo-keep` leaves what the
// last run left behind. `--demo-signedout` has no key until one is entered.
//
// An app whose identifier ends in ".samples" is the same thing to keep: it
// can lie on an iPhone beside the real app and never sees its meetings. The
// README says how to build one.
@MainActor
struct Demo {
    static let current: Demo? = {
        if Bundle.main.bundleIdentifier?.hasSuffix(".samples") == true {
            let root = URL.applicationSupportDirectory.appending(path: "Samples", directoryHint: .isDirectory)
            return Demo(root: root, isEmpty: false, isSignedOut: false, keeps: FileManager.default.fileExists(atPath: root.path))
        }
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--demo") else { return nil }
        return Demo(
            root: URL.temporaryDirectory.appending(path: "Demo", directoryHint: .isDirectory),
            isEmpty: arguments.contains("--demo-empty"),
            isSignedOut: arguments.contains("--demo-signedout"),
            keeps: arguments.contains("--demo-keep")
        )
    }()

    let root: URL
    let settings: AppSettings
    let session: URLSession
    let keys: KeyStorage

    private init(root: URL, isEmpty: Bool, isSignedOut: Bool, keeps: Bool) {
        self.root = root
        let key = Mutex(isSignedOut ? nil : "demo")
        keys = KeyStorage(
            hasKey: { key.withLock { $0 != nil } },
            load: { key.withLock { $0 } },
            save: { new in key.withLock { $0 = new } },
            delete: { key.withLock { $0 = nil } }
        )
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

    // Something to play: a hum that gets louder and quieter like talk does.
    private func sound(in store: TranscriptStore) -> String? {
        guard let url = try? store.newRecordingURL(extension: "caf", suffix: "demo"),
              let file = try? AVAudioFile(forWriting: url, settings: PhoneRecorder.settings),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_000)
        else { return nil }
        buffer.frameLength = 16_000
        for second in 0..<45 {
            for frame in 0..<16_000 {
                let time = Float(second) + Float(frame) / 16_000
                let talk = abs(sin(time * 1.9)) * abs(sin(time * 0.37)) * abs(sin(time * 11))
                buffer.floatChannelData?[0][frame] = sin(time * 2 * .pi * 180) * talk * 0.3
            }
            try? file.write(from: buffer)
        }
        return url.lastPathComponent
    }

    private func fill(_ store: TranscriptStore) {
        let today = Calendar.current.startOfDay(for: .now)
        func add(_ title: String, _ folder: String?, daysAgo: Int, hour: Double, minutes: Double, notes: String?, attendees: [String] = [], ownNotes: String? = nil, sound: String? = nil) {
            let note = MeetingNote(
                id: UUID(),
                title: title,
                sourceApplication: daysAgo == 0 ? "iPhone" : "Google Meet",
                startedAt: min(.now, today.addingTimeInterval((hour - Double(daysAgo) * 24) * 3600)),
                duration: minutes * 60,
                cost: 0.03,
                audioFilename: sound,
                analysisMarkdown: notes,
                transcriptMarkdown: DemoServer.transcript,
                transcriptFilename: nil,
                attendees: attendees,
                ownNotes: ownNotes
            )
            _ = try? store.save(note, folder: folder)
        }
        add("Weekly Product Sync", "Product", daysAgo: 0, hour: 9.5, minutes: 32, notes: DemoServer.notes, attendees: ["Priya Shah", "Tom Becker"], ownNotes: "Ask Priya for the test numbers\nMonday start is fixed!", sound: sound(in: store))
        add("Onboarding Interview with Lena", "Research", daysAgo: 1, hour: 14, minutes: 47, notes: DemoServer.notes)
        add("Pricing Page Review", "Product", daysAgo: 1, hour: 11, minutes: 25, notes: AnalysisPlaceholder.unavailable("OpenRouter is out of credits"))
        add("Quarterly Planning", nil, daysAgo: 4, hour: 10, minutes: 58, notes: DemoServer.planning)
        add("1:1 with Priya", "One on Ones", daysAgo: 3, hour: 15, minutes: 28, notes: DemoServer.oneOnOne, attendees: ["Priya Shah"])
        add("Design Review: Import Step", "Product", daysAgo: 5, hour: 13, minutes: 41, notes: DemoServer.notes)
        add("Interview Debrief", "Hiring", daysAgo: 12, hour: 16, minutes: 18, notes: DemoServer.interview)
        add("Interview with Ben, Backend", "Hiring", daysAgo: 13, hour: 11, minutes: 52, notes: DemoServer.interview)
        add("Conversation with a Landlord", "Personal", daysAgo: 16, hour: 17.5, minutes: 14, notes: nil)
        add("Customer Call: Harbor Studio", "Research", daysAgo: 24, hour: 10, minutes: 36, notes: DemoServer.notes)
        add("Budget 2027", nil, daysAgo: 38, hour: 9, minutes: 74, notes: DemoServer.planning)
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

    static let planning = """
        ## Summary

        The team chose three goals for the first quarter: a shorter setup, a stable import, and a first version for the iPad. The iPad version depends on hiring one more engineer by February.

        The budget for travel stays as it is. Research gets more, because five customer visits are planned.

        ## Key details

        - Three goals, one owner each
        - **5** customer visits before the end of March
        - The hiring budget covers one engineer

        ## Decisions

        - The iPad version moves to April if nobody starts by February

        ## Open questions

        - Who joins the customer visits?
        """

    static let oneOnOne = """
        ## Summary

        Priya is happy with the onboarding project but has too many meetings on Tuesdays. The weekly sync moves to Monday morning, and the design review becomes a written one every other week.

        She would like to give the talk about the test results in January.

        ## Decisions

        - Move the weekly sync to Monday, 9:30
        - Every second design review happens in writing
        """

    static let interview = """
        ## Summary

        The candidate explained how their last team moved a payments service without downtime, and drew the steps clearly. Questions about testing got shorter answers.

        ## Key details

        - 6 years of experience, 2 of them leading a team
        - Could start on **March 1**

        ## Open questions

        - How do they work with designers?
        """

    // One microphone heard everyone, so there are times but no names.
    private static let passages: [(start: Double, text: String)] = [
        (0, "Okay, let's start with onboarding. The new flow has been live for a week and setup takes about four minutes now, down from nine."),
        (13, "That's a big difference. Where do people still get stuck?"),
        (21, "The import step. About one in five stops there. I think we ask too early, before anyone has seen what the product does."),
        (34, "Then let's show a sample project first, and ask for the import later."),
    ]
    static let transcript = passages
        .map { "**[\(TrackTranscriptBuilder.timestamp($0.start))]**\n\($0.text)" }
        .joined(separator: "\n\n")

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let path = request.url?.path ?? ""
        let answer: [String: Any]
        if path.hasSuffix("/transcriptions") {
            answer = [
                "text": Self.passages.map(\.text).joined(separator: " "),
                "segments": Self.passages.map { ["start": $0.start, "end": $0.start + 8, "text": $0.text] as [String: Any] },
                "usage": ["cost": 0.001],
            ]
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
