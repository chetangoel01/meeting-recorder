import Foundation

// Asks OpenRouter about keys. Transcripts and notes have clients of their own.
struct OpenRouterClient: Sendable {
    private static let api = URL(string: "https://openrouter.ai/api/v1")!

    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    // Free of charge, and it fails for a key OpenRouter doesn't know.
    // https://openrouter.ai/docs/api/api-reference/api-keys/get-current-key
    func details(of key: String) async throws -> OpenRouterKey {
        var request = URLRequest(url: Self.api.appending(path: "key"))
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return try OpenRouterKey(answer: await answer(to: request))
    }

    // Turns the code a sign-in ended with into a key. A code works once.
    func key(for code: String, from attempt: SignInAttempt) async throws -> String {
        struct Exchange: Encodable {
            let code: String
            let code_verifier: String
            let code_challenge_method = "S256"
        }
        struct Answer: Decodable { let key: String }

        var request = URLRequest(url: Self.api.appending(path: "auth/keys"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Exchange(code: code, code_verifier: attempt.verifier))
        return try JSONDecoder().decode(Answer.self, from: await answer(to: request)).key
    }

    private func answer(to request: URLRequest) async throws -> Data {
        struct Failure: Decodable {
            struct Detail: Decodable { let message: String }
            let error: Detail
        }

        var request = request
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20
        let (data, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw TranscriptionError.invalidResponse }
        guard (200..<300).contains(status) else {
            let message = (try? JSONDecoder().decode(Failure.self, from: data))?.error.message
            throw TranscriptionError.server(statusCode: status, message: message ?? "")
        }
        return data
    }
}
