import Foundation

// One OpenRouter model as the settings need it: what to call it and what it
// costs. OpenRouter sends prices as strings of US dollars.
struct CatalogModel: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let name: String
    let promptPrice: Double?
    let completionPrice: Double?

    var provider: String {
        id.split(separator: "/").first.map(String.init) ?? ""
    }

    // "DeepSeek" from "DeepSeek: DeepSeek V4 Pro", for the provider menus;
    // the id's slug ("meta-llama") when the name has no prefix.
    var providerName: String {
        var label = provider
        if let colon = name.firstIndex(of: ":") {
            let prefix = name[..<colon].trimmingCharacters(in: .whitespaces)
            if !prefix.isEmpty { label = prefix }
        }
        // A few listings only give a lowercase slug ("qwen"); a menu title
        // starts with a capital.
        if label == label.lowercased(), let first = label.first {
            label = first.uppercased() + label.dropFirst()
        }
        return label
    }

    // OpenRouter names read "Provider: Model"; the picker already groups by
    // provider, so show the part after the colon.
    var shortName: String {
        guard let colon = name.firstIndex(of: ":") else { return name }
        return name[name.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }
}

// How a model charges, read from OpenRouter's pricing fields.
enum ModelPricing: Equatable, Sendable {
    // Duration-based speech-to-text (Whisper): USD per second of audio.
    case perSecond(Double)
    // Token-based: USD per input and output token.
    case perToken(prompt: Double, completion: Double)
    case free
    case unknown

    // Duration-based models report completion "0" and the per-second price
    // as "prompt" (whisper-1 at 0.0001 is OpenAI's $0.006 a minute). A few
    // listings put per-hour figures there; anything over $0.01 a second
    // ($36 an hour) is treated as unknown rather than shown wrong.
    static func transcription(_ model: CatalogModel) -> ModelPricing {
        guard let prompt = model.promptPrice, prompt >= 0 else { return .unknown }
        let completion = model.completionPrice ?? 0
        if prompt == 0, completion == 0 { return .free }
        if completion == 0 {
            return prompt <= 0.01 ? .perSecond(prompt) : .unknown
        }
        return .perToken(prompt: prompt, completion: completion)
    }

    static func text(_ model: CatalogModel) -> ModelPricing {
        guard let prompt = model.promptPrice, let completion = model.completionPrice,
              prompt >= 0, completion >= 0
        else { return .unknown }
        if prompt == 0, completion == 0 { return .free }
        return .perToken(prompt: prompt, completion: completion)
    }
}

// Roughly what a meeting costs, for the settings. The real charge comes back
// from OpenRouter with each request and is in each meeting's Info.
enum CostEstimate {
    // Both sides of a call are transcribed as separate tracks, so an hour of
    // meeting is about two hours of audio.
#if os(macOS)
    static let tracksPerMeeting: Double = 2
#else
    // The iPhone hears the whole room with one microphone.
    static let tracksPerMeeting: Double = 1
#endif
    // Token-based speech models: about 40 audio tokens a second in (OpenAI's
    // rate for gpt-4o-transcribe) and about 200 words a minute out.
    static let audioTokensPerSecond: Double = 40
    static let transcriptTokensPerSecond: Double = 3.5
    // Notes for an hour-long meeting: a ~9,000-word transcript plus the
    // prompt in, ~2,000 tokens of notes out.
    static let notesInputTokensPerHour: Double = 13_500
    static let notesOutputTokensPerHour: Double = 2_000

    static func transcriptionPerMeetingHour(_ pricing: ModelPricing) -> Double? {
        let seconds = 3600 * tracksPerMeeting
        switch pricing {
        case let .perSecond(price):
            return price * seconds
        case let .perToken(prompt, completion):
            return seconds * (audioTokensPerSecond * prompt + transcriptTokensPerSecond * completion)
        case .free:
            return 0
        case .unknown:
            return nil
        }
    }

    static func notesPerMeetingHour(_ pricing: ModelPricing) -> Double? {
        switch pricing {
        case let .perToken(prompt, completion):
            return notesInputTokensPerHour * prompt + notesOutputTokensPerHour * completion
        case .free:
            return 0
        case .perSecond, .unknown:
            return nil
        }
    }

    // Transcript and notes together. Nil when one of the two prices isn't
    // known, because half a total is wrong.
    static func oneHourMeeting(transcription: ModelPricing, notes: ModelPricing?) -> Double? {
        guard let transcript = transcriptionPerMeetingHour(transcription) else { return nil }
        guard let notes else { return transcript }
        return notesPerMeetingHour(notes).map { transcript + $0 }
    }

    // "About $0.07". An estimate has no use for more digits.
    static func label(_ amount: Double, locale: Locale = .current) -> String {
        let style = FloatingPointFormatStyle<Double>.Currency(code: "USD", locale: locale)
            .precision(.fractionLength(2))
        if amount == 0 { return "Free" }
        if amount < 0.01 { return "Less than \(0.01.formatted(style))" }
        return "About \(amount.formatted(style))"
    }

    // "$0.03", for what a meeting did cost.
    static func paid(_ amount: Double, locale: Locale = .current) -> String {
        let style = FloatingPointFormatStyle<Double>.Currency(code: "USD", locale: locale)
            .precision(.fractionLength(2))
        return amount > 0 && amount < 0.01 ? "under \(0.01.formatted(style))" : amount.formatted(style)
    }

    // What a model's menu item says, in the unit of the total.
    static func menuLabel(_ amount: Double?, locale: Locale = .current) -> String {
        guard let amount else { return "Price not listed" }
        return amount == 0 ? "Free" : "\(label(amount, locale: locale)) per hour of meeting"
    }
}

// OpenRouter's public model list, for the model pickers and cost estimates.
// Fetched without the API key, cached on disk so the pickers work offline,
// and refreshed at most once a day.
@MainActor
final class ModelCatalog: ObservableObject {
    @Published private(set) var transcriptionModels: [CatalogModel] = []
    @Published private(set) var textModels: [CatalogModel] = []
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var isLoading = false

    private struct Cache: Codable {
        let transcription: [CatalogModel]
        let text: [CatalogModel]
        let fetchedAt: Date
    }

    private let cacheURL: URL
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "MeetingRecorder", directoryHint: .isDirectory)
        cacheURL = support.appending(path: "openrouter-models-v2.json")
        loadCache()
    }

    func transcriptionModel(_ id: String) -> CatalogModel? {
        transcriptionModels.first { $0.id == id }
    }

    func textModel(_ id: String) -> CatalogModel? {
        textModels.first { $0.id == id }
    }

    func refreshIfStale() {
        if let lastUpdated, Date.now.timeIntervalSince(lastUpdated) < 24 * 3600 { return }
        refresh()
    }

    func refresh() {
        guard !isLoading else { return }
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                // Speech-to-text models only come back when asked for by
                // output modality; the default list is text models.
                async let transcription = Self.fetch(outputModalities: "transcription", session: session)
                async let text = Self.fetch(outputModalities: "text", session: session)
                let cache = Cache(transcription: try await transcription, text: try await text, fetchedAt: .now)
                apply(cache)
                save(cache)
            } catch {
                // Keep whatever is cached; the pickers still offer the
                // models already in use.
            }
        }
    }

    private nonisolated static func fetch(outputModalities: String, session: URLSession) async throws -> [CatalogModel] {
        var components = URLComponents(string: "https://openrouter.ai/api/v1/models")!
        components.queryItems = [URLQueryItem(name: "output_modalities", value: outputModalities)]
        let (data, response) = try await session.data(from: components.url!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try Self.decode(data)
    }

    nonisolated static func decode(_ data: Data) throws -> [CatalogModel] {
        struct Listing: Decodable {
            struct Model: Decodable {
                struct Pricing: Decodable {
                    let prompt: String?
                    let completion: String?
                }
                struct Architecture: Decodable {
                    let output_modalities: [String]?
                }
                let id: String
                let name: String?
                let pricing: Pricing?
                let architecture: Architecture?
            }
            let data: [Model]
        }
        return try JSONDecoder().decode(Listing.self, from: data).data
            // Not for writing notes or transcripts: image generators, the
            // half-price batch endpoints (hours of delay), and "~" aliases
            // that duplicate a listed model.
            .filter { !($0.architecture?.output_modalities ?? []).contains("image") }
            .filter { !$0.id.hasSuffix(":batch") && !$0.id.hasPrefix("~") }
            .map {
                CatalogModel(
                    id: $0.id,
                    name: $0.name ?? $0.id,
                    promptPrice: $0.pricing?.prompt.flatMap(Double.init),
                    completionPrice: $0.pricing?.completion.flatMap(Double.init)
                )
            }
            // Routers such as openrouter/auto list "-1" prices.
            .filter { ($0.promptPrice ?? 0) >= 0 && ($0.completionPrice ?? 0) >= 0 }
            .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    private func apply(_ cache: Cache) {
        transcriptionModels = cache.transcription
        textModels = cache.text
        lastUpdated = cache.fetchedAt
    }

    private func loadCache() {
        guard let data = try? Data(contentsOf: cacheURL),
              let cache = try? JSONDecoder().decode(Cache.self, from: data)
        else { return }
        apply(cache)
    }

    private func save(_ cache: Cache) {
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(cache).write(to: cacheURL, options: .atomic)
    }
}
