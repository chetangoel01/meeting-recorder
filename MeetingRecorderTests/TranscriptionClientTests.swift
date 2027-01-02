import AVFoundation
import XCTest
@testable import MeetingRecorder

// Runs the single-track path against a stubbed OpenRouter: a 5 s file cut
// into 2 s chunks makes three requests, so one chunk can be failed on its own.
final class TranscriptionClientTests: XCTestCase {
    private var audioURL: URL!

    override func setUpWithError() throws {
        audioURL = FileManager.default.temporaryDirectory
            .appending(path: "transcription-\(UUID().uuidString).m4a")
        do {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 16_000.0,
                AVNumberOfChannelsKey: 1,
            ]
            let file = try AVAudioFile(forWriting: audioURL, settings: settings)
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000 * 5))
            buffer.frameLength = 16_000 * 5
            try file.write(from: buffer)
        }
        StubTranscriptionServer.reset()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: audioURL)
    }

    private func makeClient() -> TranscriptionClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubTranscriptionServer.self]
        return TranscriptionClient(
            session: URLSession(configuration: configuration),
            singleTrackChunkDuration: 2,
            retryDelays: [0, 0, 0],
            // The request-count assertions below depend on chunk order.
            maxConcurrentRequests: 1
        )
    }

    private func writeTone(seconds: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "tone-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000.0,
            AVNumberOfChannelsKey: 2,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let frames = AVAudioFrameCount(48_000 * seconds)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for channel in 0..<2 {
            let samples = try XCTUnwrap(buffer.floatChannelData?[channel])
            for index in 0..<Int(frames) {
                samples[index] = 0.3 * sin(2 * .pi * 440 * Float(index) / 48_000)
            }
        }
        try file.write(from: buffer)
        return url
    }

    private func transcribe() async throws -> TranscriptionResult {
        try await makeClient().transcribe(fileURL: audioURL, apiKey: "key", model: "m", progress: { _ in })
    }

    func testFailedChunkIsMarkedInPlaceAndTheRestKept() async throws {
        // Request order: chunk 0 ok; chunk 1 fails all three attempts; chunk 2 ok.
        StubTranscriptionServer.respond { index in
            (1...3).contains(index) ? .failure(503) : .success("words \(index)")
        }

        let result = try await transcribe()

        XCTAssertEqual(StubTranscriptionServer.requestCount, 5)
        XCTAssertTrue(result.text.contains("words 0"))
        XCTAssertTrue(result.text.contains("words 4"))
        XCTAssertTrue(result.text.contains("_[Transcription failed for 0:02–0:04: OpenRouter returned 503"), result.text)
        XCTAssertEqual(result.cost, 0.002)
    }

    // Three parts of two seconds. A part without times would leave gaps.
    func testOneTrackKeepsItsTimesOnlyWhenAllPartsHaveThem() async throws {
        StubTranscriptionServer.respond { _ in .segments([(0.5, "words")]) }
        let timed = try await transcribe()
        XCTAssertEqual(timed.segments.map(\.offset), [0.5, 2.5, 4.5])

        StubTranscriptionServer.reset()
        StubTranscriptionServer.respond { $0 == 1 ? .success("words") : .segments([(0.5, "words")]) }
        let mixed = try await transcribe()
        XCTAssertEqual(mixed.segments, [])
        XCTAssertEqual(mixed.text, "words\n\nwords\n\nwords")
    }

    func testNothingTranscribedFailsTheRun() async {
        StubTranscriptionServer.respond { _ in .failure(503) }

        do {
            _ = try await transcribe()
            XCTFail("expected the run to fail")
        } catch {
            XCTAssertEqual(StubTranscriptionServer.requestCount, 9)
            XCTAssertTrue(error.localizedDescription.contains("503"))
        }
    }

    func testRequestsThatCannotSucceedAreNotRetried() async {
        StubTranscriptionServer.respond { _ in .failure(413) }

        do {
            _ = try await transcribe()
            XCTFail("expected the run to fail")
        } catch {
            XCTAssertEqual(StubTranscriptionServer.requestCount, 3, "one request per chunk, no retries")
        }
    }

    func testConcurrentRequestsKeepChunkOrderAndCost() async throws {
        StubTranscriptionServer.respond { _ in .success("words") }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubTranscriptionServer.self]
        let client = TranscriptionClient(
            session: URLSession(configuration: configuration),
            singleTrackChunkDuration: 2,
            retryDelays: [0],
            maxConcurrentRequests: 3
        )

        let result = try await client.transcribe(fileURL: audioURL, apiKey: "key", model: "m", progress: { _ in })

        XCTAssertEqual(StubTranscriptionServer.requestCount, 3)
        XCTAssertEqual(result.text, "words\n\nwords\n\nwords")
        XCTAssertEqual(try XCTUnwrap(result.cost), 0.003, accuracy: 1e-9)
    }

    func testDualTrackUsesSegmentTimestamps() async throws {
        let microphone = try writeTone(seconds: 5)
        let system = try writeTone(seconds: 5)
        defer {
            try? FileManager.default.removeItem(at: microphone)
            try? FileManager.default.removeItem(at: system)
        }
        // Request 0 is the microphone track, request 1 the call audio.
        StubTranscriptionServer.respond { index in
            index == 0
                ? .segments([(1, "Hi there.")])
                : .segments([(0, "Hello."), (3, "How are you?")])
        }

        let result = try await makeClient().transcribeDualTrack(
            microphoneURL: microphone,
            systemURL: system,
            apiKey: "key",
            model: "m",
            progress: { _ in }
        )

        XCTAssertEqual(result.me, [TimedTranscriptChunk(offset: 1, text: "Hi there.", joinsInline: true)])
        XCTAssertEqual(result.them, [
            TimedTranscriptChunk(offset: 0, text: "Hello.", joinsInline: true),
            TimedTranscriptChunk(offset: 3, text: "How are you?", joinsInline: true),
        ])
    }

    func testAuthRejectionStopsAfterOneRequest() async {
        StubTranscriptionServer.respond { _ in .failure(401) }

        do {
            _ = try await transcribe()
            XCTFail("expected the run to fail")
        } catch {
            XCTAssertEqual(StubTranscriptionServer.requestCount, 1)
            XCTAssertTrue(error.localizedDescription.contains("401"))
        }
    }
}

private final class StubTranscriptionServer: URLProtocol {
    enum Reply {
        case success(String)
        case segments([(start: Double, text: String)])
        case failure(Int)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var count = 0
    nonisolated(unsafe) private static var plan: @Sendable (Int) -> Reply = { _ in .failure(500) }

    static func reset() {
        lock.withLock {
            count = 0
            plan = { _ in .failure(500) }
        }
    }

    static func respond(_ plan: @escaping @Sendable (Int) -> Reply) {
        lock.withLock { self.plan = plan }
    }

    static var requestCount: Int { lock.withLock { count } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (index, plan) = Self.lock.withLock {
            let index = Self.count
            Self.count += 1
            return (index, Self.plan)
        }
        let status: Int
        let body: String
        switch plan(index) {
        case let .success(text):
            status = 200
            body = #"{"text": "\#(text)", "usage": {"cost": 0.001}}"#
        case let .segments(segments):
            status = 200
            let items = segments.map { #"{"start": \#($0.start), "end": \#($0.start + 1), "text": "\#($0.text)"}"# }
            let text = segments.map(\.text).joined(separator: " ")
            body = #"{"text": "\#(text)", "segments": [\#(items.joined(separator: ","))], "usage": {"cost": 0.001}}"#
        case let .failure(code):
            status = code
            body = #"{"error": {"message": "stubbed failure"}}"#
        }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
