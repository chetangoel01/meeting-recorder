import Accelerate
import AVFoundation
import Foundation

struct TranscriptionResult: Sendable {
    let text: String
    let cost: Double?
    // Whisper's own segments, offset from the start of the uploaded audio,
    // when the provider returned timestamps. Empty otherwise.
    var segments: [TimedTranscriptChunk] = []
}

struct TimedTranscriptChunk: Equatable, Sendable {
    let offset: TimeInterval
    let text: String
    // Segment-level entries are sentences of one turn and read as one
    // paragraph; chunk-level entries (and failure markers) stand alone.
    var joinsInline = false
}

struct DualTrackTranscription: Sendable {
    let me: [TimedTranscriptChunk]
    let them: [TimedTranscriptChunk]
    let cost: Double?

    var isEmpty: Bool { me.isEmpty && them.isEmpty }
}

enum TranscriptionError: LocalizedError {
    case invalidResponse
    case server(statusCode: Int, message: String)
    case emptyTranscript
    case couldNotSplitAudio

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "OpenRouter returned an unreadable response."
        case let .server(statusCode, message):
            return "OpenRouter returned \(statusCode): \(message)"
        case .emptyTranscript:
            return "OpenRouter returned an empty transcript."
        case .couldNotSplitAudio:
            return "The recording could not be prepared for transcription."
        }
    }
}

struct TranscriptionClient: Sendable {
    private let session: URLSession
    private let endpoint = URL(string: "https://openrouter.ai/api/v1/audio/transcriptions")!
    private let singleTrackChunkDuration: TimeInterval
    private let trackChunkDuration: TimeInterval
    private let retryDelays: [UInt64]
    private let maxConcurrentRequests: Int

    // Whisper resamples everything to 16 kHz mono before decoding, so chunks
    // are uploaded in that format: several times smaller than the 48 kHz
    // stereo capture, with nothing lost that the model would have used.
    static let uploadSampleRate: Double = 16_000

    // The longest a 429's Retry-After is honored before giving up on a chunk.
    private static let maximumRetryAfter: TimeInterval = 30

    // Speaker turns interleave at chunk granularity when the provider gives
    // no segment timestamps, so per-source tracks use short chunks; the
    // combined fallback keeps long ones to reduce requests.
    init(
        session: URLSession = .shared,
        singleTrackChunkDuration: TimeInterval = 8 * 60,
        trackChunkDuration: TimeInterval = 2 * 60,
        retryDelays: [UInt64] = [0, 2, 5],
        maxConcurrentRequests: Int = 4
    ) {
        self.session = session
        self.singleTrackChunkDuration = singleTrackChunkDuration
        self.trackChunkDuration = trackChunkDuration
        self.retryDelays = retryDelays
        self.maxConcurrentRequests = max(1, maxConcurrentRequests)
    }

    func transcribe(
        fileURL: URL,
        apiKey: String,
        model: String,
        language: String? = nil,
        progress: @escaping @MainActor @Sendable (Double) -> Void
    ) async throws -> TranscriptionResult {
        let chunks = try await splitIntoChunks(fileURL, chunkDuration: singleTrackChunkDuration)
        defer { cleanUp(chunks, source: fileURL) }

        var failures = ChunkFailures()
        let results = try await transcribeAll(
            chunks,
            apiKey: apiKey,
            model: model,
            language: language,
            failures: &failures,
            progressBase: 0,
            progressTotal: chunks.count,
            progress: progress
        )
        try failures.throwIfNothingTranscribed(chunkCount: chunks.count)

        var transcriptParts: [String] = []
        var segments: [TimedTranscriptChunk] = []
        var isTimed = true
        var totalCost: Double = 0
        var receivedCost = false
        for (chunk, result) in zip(chunks, results) {
            switch result {
            case let .success(transcription):
                transcriptParts.append(transcription.text)
                segments += transcription.segments.map {
                    TimedTranscriptChunk(offset: chunk.offset + $0.offset, text: $0.text, joinsInline: $0.joinsInline)
                }
                if transcription.segments.isEmpty, !transcription.text.isEmpty { isTimed = false }
                if let cost = transcription.cost {
                    totalCost += cost
                    receivedCost = true
                }
            case let .failure(error):
                let marker = Self.failureMarker(for: chunk, error: error)
                transcriptParts.append(marker)
                segments.append(TimedTranscriptChunk(offset: chunk.offset, text: marker))
            }
        }

        let text = transcriptParts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw TranscriptionError.emptyTranscript }
        return TranscriptionResult(text: text, cost: receivedCost ? totalCost : nil, segments: isTimed ? segments : [])
    }

    // Transcribes the Me and Them tracks as independent timed chunks. Silent
    // chunks are dropped before upload: Whisper reliably hallucinates filler
    // ("Thank you.") on near-silent audio, and the mic track is silent for
    // every stretch where the user is just listening. When the provider
    // returns segment timestamps, each segment keeps its own time, so the
    // two tracks interleave turn by turn instead of chunk by chunk.
    func transcribeDualTrack(
        microphoneURL: URL,
        systemURL: URL,
        apiKey: String,
        model: String,
        language: String? = nil,
        progress: @escaping @MainActor @Sendable (Double) -> Void
    ) async throws -> DualTrackTranscription {
        let microphoneChunks = try await splitIntoChunks(microphoneURL, chunkDuration: trackChunkDuration)
        let systemChunks = try await splitIntoChunks(systemURL, chunkDuration: trackChunkDuration)
        defer {
            cleanUp(microphoneChunks, source: microphoneURL)
            cleanUp(systemChunks, source: systemURL)
        }

        let audibleMicrophone = microphoneChunks.filter { Self.isAudible($0.url) }
        let audibleSystem = systemChunks.filter { Self.isAudible($0.url) }
        let total = audibleMicrophone.count + audibleSystem.count
        guard total > 0 else {
            return DualTrackTranscription(me: [], them: [], cost: nil)
        }

        var failures = ChunkFailures()
        let microphoneResults = try await transcribeAll(
            audibleMicrophone,
            apiKey: apiKey,
            model: model,
            language: language,
            failures: &failures,
            progressBase: 0,
            progressTotal: total,
            progress: progress
        )
        let systemResults = try await transcribeAll(
            audibleSystem,
            apiKey: apiKey,
            model: model,
            language: language,
            failures: &failures,
            progressBase: audibleMicrophone.count,
            progressTotal: total,
            progress: progress
        )
        try failures.throwIfNothingTranscribed(chunkCount: total)

        var totalCost: Double = 0
        var receivedCost = false
        func timed(_ chunks: [AudioChunk], _ results: [Result<TranscriptionResult, any Error>]) -> [TimedTranscriptChunk] {
            var timed: [TimedTranscriptChunk] = []
            for (chunk, result) in zip(chunks, results) {
                switch result {
                case let .success(transcription):
                    if let cost = transcription.cost {
                        totalCost += cost
                        receivedCost = true
                    }
                    if !transcription.segments.isEmpty {
                        timed += transcription.segments.map {
                            TimedTranscriptChunk(offset: chunk.offset + $0.offset, text: $0.text, joinsInline: true)
                        }
                    } else {
                        let text = transcription.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty {
                            timed.append(TimedTranscriptChunk(offset: chunk.offset, text: text))
                        }
                    }
                case let .failure(error):
                    timed.append(TimedTranscriptChunk(offset: chunk.offset, text: Self.failureMarker(for: chunk, error: error)))
                }
            }
            return timed
        }

        let me = timed(audibleMicrophone, microphoneResults)
        let them = timed(audibleSystem, systemResults)
        return DualTrackTranscription(me: me, them: them, cost: receivedCost ? totalCost : nil)
    }

    // Runs up to `maxConcurrentRequests` chunk requests at once and returns
    // the results in chunk order. A failed chunk is recorded and the rest go
    // on; an auth rejection throws, which cancels every request in flight.
    private func transcribeAll(
        _ chunks: [AudioChunk],
        apiKey: String,
        model: String,
        language: String?,
        failures: inout ChunkFailures,
        progressBase: Int,
        progressTotal: Int,
        progress: @escaping @MainActor @Sendable (Double) -> Void
    ) async throws -> [Result<TranscriptionResult, any Error>] {
        guard !chunks.isEmpty else { return [] }
        var results = [Result<TranscriptionResult, any Error>?](repeating: nil, count: chunks.count)
        let limit = maxConcurrentRequests

        try await withThrowingTaskGroup(of: (Int, Result<TranscriptionResult, any Error>).self) { group in
            var next = 0
            var completed = 0
            func request(_ index: Int) -> @Sendable () async -> (Int, Result<TranscriptionResult, any Error>) {
                let url = chunks[index].url
                return {
                    do {
                        return (index, .success(try await self.transcribeChunk(url, apiKey: apiKey, model: model, language: language)))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }

            while next < min(limit, chunks.count) {
                group.addTask(operation: request(next))
                next += 1
            }
            while let finished = try await group.next() {
                let (index, result) = finished
                if case let .failure(error) = result {
                    try Task.checkCancellation()
                    try failures.record(error)
                }
                results[index] = result
                completed += 1
                await progress(Double(progressBase + completed) / Double(max(1, progressTotal)))
                if next < chunks.count {
                    group.addTask(operation: request(next))
                    next += 1
                }
            }
        }
        return results.map { $0 ?? .failure(TranscriptionError.invalidResponse) }
    }

    // Language is pinned when the caller knows it: Whisper detects language
    // from the first ~30 seconds of each upload and applies it to the whole
    // file, so one greeting in another language turns an entire chunk into
    // that language. Segments are requested (verbose_json) so hallucinated
    // filler can be dropped per segment and turns can be timed; providers
    // that reject that format get a plain json retry and a text-level filter.
    private func transcribeChunk(
        _ url: URL,
        apiKey: String,
        model: String,
        language: String?
    ) async throws -> TranscriptionResult {
        let audioData = try Data(contentsOf: url, options: .mappedIfSafe)
        let base64 = audioData.base64EncodedString()
        let pinnedLanguage = language?.trimmingCharacters(in: .whitespacesAndNewlines)

        var lastError: (any Error)?
        var verbose = true
        var retryAfter: TimeInterval?
        for delay in retryDelays {
            let wait = max(TimeInterval(delay), retryAfter ?? 0)
            retryAfter = nil
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
            let requestBody = RequestBody(
                model: model,
                language: (pinnedLanguage?.isEmpty ?? true) ? nil : pinnedLanguage,
                temperature: 0,
                responseFormat: verbose ? "verbose_json" : "json",
                inputAudio: .init(data: base64, format: "m4a")
            )
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Meeting Recorder", forHTTPHeaderField: "X-OpenRouter-Title")
            request.httpBody = try JSONEncoder().encode(requestBody)
            request.timeoutInterval = 120

            do {
                let (data, response) = try await session.data(for: request)
                guard let httpResponse = response as? HTTPURLResponse else {
                    throw TranscriptionError.invalidResponse
                }
                guard (200..<300).contains(httpResponse.statusCode) else {
                    let message = (try? JSONDecoder().decode(ErrorResponse.self, from: data).error.message)
                        ?? String(data: data, encoding: .utf8)
                        ?? "Unknown error"
                    if httpResponse.statusCode == 429 {
                        retryAfter = Self.retryAfter(from: httpResponse)
                    }
                    throw TranscriptionError.server(statusCode: httpResponse.statusCode, message: message)
                }

                let decoded = try JSONDecoder().decode(ResponseBody.self, from: data)
                return Self.result(from: decoded)
            } catch {
                lastError = error
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                    throw error
                }
                if case let TranscriptionError.server(status, _) = error {
                    switch status {
                    case 401, 402:
                        throw error
                    case 400 where verbose:
                        // Only OpenAI-compatible providers accept verbose_json.
                        verbose = false
                    case 400, 404, 413, 422:
                        // The same request will be rejected the same way.
                        throw error
                    default:
                        break
                    }
                } else if error is DecodingError {
                    throw error
                }
            }
        }
        throw lastError ?? TranscriptionError.invalidResponse
    }

    // Turns a decoded response into cleaned text plus timed segments. Timing
    // is kept only when every segment has a start time.
    private static func result(from decoded: ResponseBody) -> TranscriptionResult {
        let cost = decoded.usage?.cost
        guard let segments = decoded.segments, !segments.isEmpty else {
            return TranscriptionResult(text: TranscriptHallucinationFilter.clean(text: decoded.text), cost: cost)
        }
        if segments.allSatisfy({ $0.start != nil }) {
            let timed = TranscriptHallucinationFilter.clean(
                segments.map { TimedTranscriptChunk(offset: $0.start ?? 0, text: $0.text) },
                text: \.text
            ).map {
                TimedTranscriptChunk(
                    offset: $0.offset,
                    text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines),
                    joinsInline: true
                )
            }
            return TranscriptionResult(
                text: timed.map(\.text).joined(separator: " "),
                cost: cost,
                segments: timed
            )
        }
        let text = TranscriptHallucinationFilter.clean(segments: segments.map(\.text)).joined(separator: " ")
        return TranscriptionResult(text: text, cost: cost)
    }

    private static func retryAfter(from response: HTTPURLResponse) -> TimeInterval? {
        guard let value = response.value(forHTTPHeaderField: "Retry-After") else { return nil }
        let seconds: TimeInterval?
        if let number = TimeInterval(value.trimmingCharacters(in: .whitespaces)) {
            seconds = number
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            seconds = formatter.date(from: value).map { $0.timeIntervalSinceNow }
        }
        return seconds.map { min(max(0, $0), maximumRetryAfter) }
    }

    private struct AudioChunk: Sendable {
        let offset: TimeInterval
        let duration: TimeInterval
        let url: URL
    }

    // A chunk that still fails after its retries is recorded in the transcript
    // where its words would have been, and the rest of the meeting goes on:
    // the other chunks are already paid for and the audio is kept, so failing
    // the whole run would only re-buy them on Retry. Two things still fail
    // outright: an auth rejection, which no later chunk will get past, and a
    // run in which nothing at all transcribed, which has nothing worth saving.
    private struct ChunkFailures {
        private(set) var count = 0
        private var lastError: (any Error)?

        mutating func record(_ error: any Error) throws {
            if case let TranscriptionError.server(status, _) = error, status == 401 || status == 402 {
                throw error
            }
            count += 1
            lastError = error
        }

        func throwIfNothingTranscribed(chunkCount: Int) throws {
            if count > 0, count == chunkCount, let lastError { throw lastError }
        }
    }

    private static func failureMarker(for chunk: AudioChunk, error: any Error) -> String {
        let start = TrackTranscriptBuilder.timestamp(chunk.offset)
        let end = TrackTranscriptBuilder.timestamp(chunk.offset + chunk.duration)
        return "_[Transcription failed for \(start)–\(end): \(error.localizedDescription)]_"
    }

    // Every chunk, including a file short enough to be a single chunk, is
    // re-encoded to 16 kHz mono AAC for upload. Imported files can be
    // mp3/wav/etc.; the upload is always m4a.
    private func splitIntoChunks(_ url: URL, chunkDuration: TimeInterval) async throws -> [AudioChunk] {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw TranscriptionError.couldNotSplitAudio }

        var chunks: [AudioChunk] = []
        var offset: TimeInterval = 0
        while offset < duration {
            let outputURL = FileManager.default.temporaryDirectory
                .appending(path: "meeting-recorder-\(UUID().uuidString).m4a")
            let remaining = min(chunkDuration, duration - offset)
            let timeRange = CMTimeRange(
                start: CMTime(seconds: offset, preferredTimescale: 600),
                duration: CMTime(seconds: remaining, preferredTimescale: 600)
            )
            do {
                try await Self.exportUploadChunk(from: asset, timeRange: timeRange, to: outputURL)
            } catch {
                // The compact encode is an optimization; a file it can't read
                // still uploads at its original quality.
                try? FileManager.default.removeItem(at: outputURL)
                do {
                    try await Self.exportPresetChunk(from: asset, timeRange: timeRange, to: outputURL)
                } catch {
                    cleanUp(chunks, source: url)
                    throw TranscriptionError.couldNotSplitAudio
                }
            }
            chunks.append(AudioChunk(offset: offset, duration: remaining, url: outputURL))
            offset += remaining
        }
        return chunks
    }

    static func exportUploadChunk(from asset: AVURLAsset, timeRange: CMTimeRange, to url: URL) async throws {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw TranscriptionError.couldNotSplitAudio
        }
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = timeRange
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: uploadSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw TranscriptionError.couldNotSplitAudio }
        reader.add(output)

        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(url: url, fileType: .m4a)
        let input = AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: AACEncodingSettings.outputSettings(sourceSampleRate: uploadSampleRate, channelCount: 1)
        )
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw TranscriptionError.couldNotSplitAudio }
        writer.add(input)

        guard reader.startReading() else { throw reader.error ?? TranscriptionError.couldNotSplitAudio }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw writer.error ?? TranscriptionError.couldNotSplitAudio
        }
        writer.startSession(atSourceTime: timeRange.start)

        while let buffer = output.copyNextSampleBuffer() {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            guard input.append(buffer) else {
                reader.cancelReading()
                writer.cancelWriting()
                throw writer.error ?? TranscriptionError.couldNotSplitAudio
            }
        }
        guard reader.status == .completed else {
            writer.cancelWriting()
            throw reader.error ?? TranscriptionError.couldNotSplitAudio
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? TranscriptionError.couldNotSplitAudio
        }
    }

    private static func exportPresetChunk(from asset: AVURLAsset, timeRange: CMTimeRange, to url: URL) async throws {
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw TranscriptionError.couldNotSplitAudio
        }
        exporter.timeRange = timeRange
        try await exporter.export(to: url, as: .m4a)
    }

    private func cleanUp(_ chunks: [AudioChunk], source: URL) {
        for chunk in chunks where chunk.url != source {
            try? FileManager.default.removeItem(at: chunk.url)
        }
    }

    // Returns whether any block of the file rises above roughly -50 dBFS RMS.
    // Errors err toward audible so a decode problem never drops real speech.
    static func isAudible(_ url: URL) -> Bool {
        guard let file = try? AVAudioFile(forReading: url) else { return true }
        let format = file.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1 << 16) else {
            return true
        }

        let threshold: Float = 0.003
        while file.framePosition < file.length {
            do {
                try file.read(into: buffer)
            } catch {
                return true
            }
            let frames = Int(buffer.frameLength)
            guard frames > 0, let channels = buffer.floatChannelData else { break }
            for channel in 0..<Int(format.channelCount) {
                let samples = UnsafeBufferPointer(start: channels[channel], count: frames)
                if vDSP.rootMeanSquare(samples) > threshold { return true }
            }
        }
        return false
    }
}

private struct RequestBody: Encodable {
    struct InputAudio: Encodable {
        let data: String
        let format: String
    }

    let model: String
    let language: String?
    let temperature: Double
    let responseFormat: String
    let inputAudio: InputAudio

    enum CodingKeys: String, CodingKey {
        case model
        case language
        case temperature
        case responseFormat = "response_format"
        case inputAudio = "input_audio"
    }
}

private struct ResponseBody: Decodable {
    struct Usage: Decodable {
        let cost: Double?
    }

    struct Segment: Decodable {
        let text: String
        let start: Double?
        let end: Double?
    }

    let text: String
    let usage: Usage?
    let segments: [Segment]?
}

private struct ErrorResponse: Decodable {
    struct APIError: Decodable {
        let message: String
    }

    let error: APIError
}
