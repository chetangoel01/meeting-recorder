import Network
import XCTest
@testable import MeetingRecorder

// The account against a stubbed OpenRouter and a keychain in memory.
@MainActor
final class OpenRouterAccountTests: XCTestCase {
    private let keychain = MemoryKeychain()

    private func client(answering answer: @escaping StubOpenRouter.Answer) -> OpenRouterClient {
        StubOpenRouter.answer = answer
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubOpenRouter.self]
        return OpenRouterClient(session: URLSession(configuration: configuration))
    }

    private func account(answering answer: @escaping StubOpenRouter.Answer) -> OpenRouterAccount {
        OpenRouterAccount(client: client(answering: answer), storage: keychain.storage)
    }

    private func settled(_ account: OpenRouterAccount) async throws -> AccountStatus {
        for _ in 0..<200 where account.status == .checking {
            try await Task.sleep(for: .milliseconds(10))
        }
        return account.status
    }

    func testAKeyOpenRouterRefusesIsNotSaved() async {
        let account = account { _ in (401, #"{"error": {"code": 401, "message": "User not found."}}"#) }
        do {
            try await account.use("sk-or-v1-wrong")
            XCTFail("The key was accepted")
        } catch {
            XCTAssertEqual(error.localizedDescription, "OpenRouter doesn’t know this key. Check that all of it was copied.")
        }
        XCTAssertNil(keychain.key)
        XCTAssertEqual(account.status, .signedOut())
    }

    func testAWorkingKeyIsSavedAndUsed() async throws {
        let account = account { request in
            XCTAssertEqual(request.url?.absoluteString, "https://openrouter.ai/api/v1/key")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-or-v1-right")
            return (200, #"{"data": {"usage_monthly": 0.38, "limit_remaining": null, "is_free_tier": false}}"#)
        }
        var changes: [Bool] = []
        account.keyChanged = { changes.append($0) }

        try await account.use("  sk-or-v1-right\n")

        XCTAssertEqual(keychain.key, "sk-or-v1-right")
        guard case let .signedIn(key, _) = account.status else { return XCTFail("\(account.status)") }
        XCTAssertEqual(key.usedThisMonth, 0.38)
        XCTAssertEqual(changes, [true])
    }

    func testAKeyIsSavedWhileTheMacIsOffline() async throws {
        let account = account { _ in throw URLError(.notConnectedToInternet) }
        var changes: [Bool] = []
        account.keyChanged = { changes.append($0) }

        try await account.use("sk-or-v1-later")

        XCTAssertEqual(keychain.key, "sk-or-v1-later")
        XCTAssertEqual(account.status, .unchecked(MeetingFailure(.offline)))
        XCTAssertEqual(changes, [false])
    }

    func testASavedKeyThatStoppedWorkingIsReported() async throws {
        keychain.key = "sk-or-v1-revoked"
        let account = account { _ in (401, "{}") }
        XCTAssertEqual(account.status, .checking)

        account.refresh()

        let status = try await settled(account)
        XCTAssertEqual(status, .rejected)
        XCTAssertEqual(keychain.key, "sk-or-v1-revoked")
    }

    func testSigningOutRemovesTheKey() async throws {
        keychain.key = "sk-or-v1-right"
        let account = account { _ in (200, #"{"data": {"is_free_tier": false}}"#) }
        account.refresh()
        _ = try await settled(account)

        account.signOut()

        XCTAssertNil(keychain.key)
        XCTAssertEqual(account.status, .signedOut())
    }

    func testTheCodeAndTheSecretBecomeAKey() async throws {
        let attempt = SignInAttempt()
        let client = client { request in
            XCTAssertEqual(request.url?.absoluteString, "https://openrouter.ai/api/v1/auth/keys")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(try request.sentJSON(), [
                "code": "abc",
                "code_verifier": attempt.verifier,
                "code_challenge_method": "S256",
            ])
            return (200, #"{"key": "sk-or-v1-new", "user_id": "user_1"}"#)
        }

        let key = try await client.key(for: "abc", from: attempt)

        XCTAssertEqual(key, "sk-or-v1-new")
    }
}

private extension URLRequest {
    // By the time a protocol sees a request, its body has become a stream.
    func sentJSON() throws -> [String: String] {
        let stream = try XCTUnwrap(httpBodyStream)
        stream.open()
        defer { stream.close() }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: stream) as? [String: String])
    }
}

// The page on this Mac that the browser comes back to, asked over a real
// connection.
final class SignInServerTests: XCTestCase {
    // The example in RFC 7636, appendix B.
    func testTheChallengeIsTheHashOfTheVerifier() {
        XCTAssertEqual(
            SignInAttempt.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        )
    }

    func testEveryAttemptHasItsOwnSecrets() {
        let first = SignInAttempt(), second = SignInAttempt()
        XCTAssertNotEqual(first.verifier, second.verifier)
        XCTAssertNotEqual(first.state, second.state)
        XCTAssertNotEqual(first.verifier, first.state)
        XCTAssertGreaterThanOrEqual(first.verifier.count, 43)
        XCTAssertNil(first.verifier.rangeOfCharacter(from: CharacterSet(charactersIn: "+/=")))
    }

    func testTheCodeArrivesFromTheBrowser() async throws {
        let attempt = SignInAttempt()
        let pages = Pages()

        let code = try await SignInServer.code(for: attempt) { port in
            Task {
                for target in [
                    "/favicon.ico",
                    "/signed-in?code=wrong&state=other",
                    "/signed-in?code=abc&state=\(attempt.state)",
                ] {
                    await pages.add((try? await get(target, port: port)) ?? "")
                }
            }
        }

        XCTAssertEqual(code, "abc")
        let answers = try await pages.all(3)
        XCTAssertTrue(answers[0].hasPrefix("HTTP/1.1 404"))
        XCTAssertTrue(answers[1].hasPrefix("HTTP/1.1 404"))
        XCTAssertTrue(answers[2].hasPrefix("HTTP/1.1 200"))
        XCTAssertTrue(answers[2].hasSuffix("</html>"))
    }

    func testANoAtOpenRouterEndsTheSignIn() async throws {
        do {
            let code = try await SignInServer.code(for: SignInAttempt()) { port in
                Task { try? await get("/signed-in?error=access_denied", port: port) }
            }
            XCTFail("Got \(code)")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testCancellingEndsTheWait() async throws {
        let task = Task { try await SignInServer.code(for: SignInAttempt()) { _ in } }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
    }
}

// What a browser does: one request, and everything that comes back. It asks
// for "localhost", as the address given to OpenRouter does.
private func get(_ target: String, port: UInt16) async throws -> String {
    let connection = NWConnection(host: "localhost", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    defer { connection.cancel() }
    connection.start(queue: .global())
    connection.send(
        content: Data("GET \(target) HTTP/1.1\r\nHost: localhost:\(port)\r\n\r\n".utf8),
        completion: .idempotent
    )
    var answer = Data()
    while true {
        let (data, isComplete): (Data?, Bool) = try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: (data, isComplete))
                }
            }
        }
        answer += data ?? Data()
        if isComplete { return String(decoding: answer, as: UTF8.self) }
    }
}

private actor Pages {
    private var received: [String] = []

    func add(_ page: String) { received.append(page) }

    // The last page can still be on its way when the code is already here.
    func all(_ count: Int) async throws -> [String] {
        for _ in 0..<200 where received.count < count {
            try await Task.sleep(for: .milliseconds(10))
        }
        return received
    }
}

private final class MemoryKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    var key: String? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }

    var storage: KeyStorage {
        KeyStorage(
            hasKey: { self.key != nil },
            load: { self.key },
            save: { self.key = $0 },
            delete: { self.key = nil }
        )
    }
}

private final class StubOpenRouter: URLProtocol, @unchecked Sendable {
    typealias Answer = @Sendable (URLRequest) throws -> (status: Int, body: String)

    nonisolated(unsafe) static var answer: Answer = { _ in (500, "") }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let (status, body) = try Self.answer(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
