import XCTest
@testable import MeetingRecorder

final class ModelCatalogTests: XCTestCase {
    private func model(_ id: String, _ name: String = "", prompt: Double?, completion: Double?) -> CatalogModel {
        CatalogModel(id: id, name: name.isEmpty ? id : name, promptPrice: prompt, completionPrice: completion)
    }

    func testDecodeReadsStringPricesDropsRoutersAndSortsByID() throws {
        let json = """
        {"data": [
          {"id": "openai/whisper-1", "name": "OpenAI: Whisper", "pricing": {"prompt": "0.0001", "completion": "0"}},
          {"id": "openrouter/auto", "name": "Auto Router", "pricing": {"prompt": "-1", "completion": "-1"}},
          {"id": "anthropic/claude-x", "pricing": {"prompt": "0.000003", "completion": "0.000015"}},
          {"id": "google/nano-image", "architecture": {"output_modalities": ["image", "text"]}, "pricing": {"prompt": "0.0000003", "completion": "0.0000025"}},
          {"id": "deepseek/deepseek-v4:batch", "pricing": {"prompt": "0.0000001", "completion": "0.0000002"}},
          {"id": "~anthropic/claude-latest", "pricing": {"prompt": "0.000003", "completion": "0.000015"}}
        ]}
        """
        let models = try ModelCatalog.decode(Data(json.utf8))
        XCTAssertEqual(models.map(\.id), ["anthropic/claude-x", "openai/whisper-1"])
        XCTAssertEqual(models[0].name, "anthropic/claude-x")
        XCTAssertEqual(models[1].promptPrice, 0.0001)
        XCTAssertEqual(models[1].completionPrice, 0)
    }

    func testShortNameAndProvider() {
        let whisper = model("openai/whisper-large-v3", "OpenAI: Whisper Large V3", prompt: nil, completion: nil)
        XCTAssertEqual(whisper.provider, "openai")
        XCTAssertEqual(whisper.shortName, "Whisper Large V3")
        XCTAssertEqual(model("x/y", "Plain", prompt: nil, completion: nil).shortName, "Plain")
        XCTAssertEqual(whisper.providerName, "OpenAI")
        XCTAssertEqual(model("meta-llama/llama-5", "Llama 5", prompt: nil, completion: nil).providerName, "Meta-llama")
        XCTAssertEqual(model("qwen/qwen4", "qwen: Qwen4", prompt: nil, completion: nil).providerName, "Qwen")
    }

    func testTranscriptionPricingClassification() {
        XCTAssertEqual(ModelPricing.transcription(model("a", prompt: 0.0000075, completion: 0)), .perSecond(0.0000075))
        XCTAssertEqual(ModelPricing.transcription(model("b", prompt: 0.0000025, completion: 0.00001)),
                       .perToken(prompt: 0.0000025, completion: 0.00001))
        XCTAssertEqual(ModelPricing.transcription(model("c", prompt: 0, completion: 0)), .free)
        // Per-hour figures listed as per-second are not shown as fact.
        XCTAssertEqual(ModelPricing.transcription(model("d", prompt: 0.1, completion: 0)), .unknown)
        XCTAssertEqual(ModelPricing.transcription(model("e", prompt: nil, completion: nil)), .unknown)
    }

    func testTextPricingClassification() {
        XCTAssertEqual(ModelPricing.text(model("a", prompt: 0.000003, completion: 0.000015)),
                       .perToken(prompt: 0.000003, completion: 0.000015))
        XCTAssertEqual(ModelPricing.text(model("b", prompt: 0, completion: 0)), .free)
        XCTAssertEqual(ModelPricing.text(model("c", prompt: 0.000001, completion: nil)), .unknown)
    }

    func testEstimatesForAnHourLongMeeting() throws {
        // whisper-large-v3: $0.027 an audio hour, two tracks.
        let whisper = try XCTUnwrap(CostEstimate.transcriptionPerMeetingHour(.perSecond(0.0000075)))
        XCTAssertEqual(whisper, 0.054, accuracy: 0.0001)

        // $3 / $15 per million tokens: 13,500 in, 2,000 out.
        let notes = try XCTUnwrap(CostEstimate.notesPerMeetingHour(.perToken(prompt: 0.000003, completion: 0.000015)))
        XCTAssertEqual(notes, 0.0705, accuracy: 0.0001)

        XCTAssertNil(CostEstimate.transcriptionPerMeetingHour(.unknown))
        XCTAssertNil(CostEstimate.notesPerMeetingHour(.perSecond(0.0001)))
        XCTAssertEqual(CostEstimate.notesPerMeetingHour(.free), 0)
    }

    func testTheTotalIsForTranscriptAndNotes() throws {
        let whisper = ModelPricing.perSecond(0.0000075)
        let text = ModelPricing.perToken(prompt: 0.000003, completion: 0.000015)

        XCTAssertEqual(try XCTUnwrap(CostEstimate.oneHourMeeting(transcription: whisper, notes: text)), 0.1245, accuracy: 0.0001)
        // Notes are switched off.
        XCTAssertEqual(try XCTUnwrap(CostEstimate.oneHourMeeting(transcription: whisper, notes: nil)), 0.054, accuracy: 0.0001)
        XCTAssertNil(CostEstimate.oneHourMeeting(transcription: whisper, notes: .unknown))
        XCTAssertNil(CostEstimate.oneHourMeeting(transcription: .unknown, notes: text))
    }

    func testCostsAreRoundedToWhatAnEstimateIsWorth() {
        let locale = Locale(identifier: "en_US")
        XCTAssertEqual(CostEstimate.label(0.0745, locale: locale), "About $0.07")
        XCTAssertEqual(CostEstimate.paid(0.0312, locale: locale), "$0.03")
        XCTAssertEqual(CostEstimate.paid(0.0012, locale: locale), "under $0.01")
        XCTAssertEqual(CostEstimate.paid(0, locale: locale), "$0.00")
        XCTAssertEqual(CostEstimate.label(1.2, locale: locale), "About $1.20")
        XCTAssertEqual(CostEstimate.label(0.0004, locale: locale), "Less than $0.01")
        XCTAssertEqual(CostEstimate.label(0, locale: locale), "Free")

        XCTAssertEqual(CostEstimate.menuLabel(0.054, locale: locale), "About $0.05 per hour of meeting")
        XCTAssertEqual(CostEstimate.menuLabel(0, locale: locale), "Free")
        XCTAssertEqual(CostEstimate.menuLabel(nil, locale: locale), "Price not listed")
    }
}
