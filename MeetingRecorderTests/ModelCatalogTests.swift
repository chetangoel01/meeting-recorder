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

    func testLabels() {
        XCTAssertEqual(CostEstimate.dollars(0), "Free")
        XCTAssertEqual(CostEstimate.dollars(0.0004), "<$0.001")
        XCTAssertEqual(CostEstimate.dollars(0.054), "$0.054")
        XCTAssertEqual(CostEstimate.dollars(1.2), "$1.20")
        XCTAssertEqual(CostEstimate.priceLabel(.perSecond(0.0000075)), "$0.027 per hour of audio")
        XCTAssertEqual(CostEstimate.priceLabel(.perToken(prompt: 0.000003, completion: 0.000015)),
                       "$3.00 in · $15.00 out per million tokens")
        XCTAssertEqual(CostEstimate.perMillion(0.000000696), "$0.70")
        XCTAssertEqual(CostEstimate.perMillion(0.00000002), "$0.020")
    }
}
