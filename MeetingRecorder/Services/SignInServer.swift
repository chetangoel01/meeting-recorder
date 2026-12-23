import CryptoKit
import Foundation
import Network

extension SignInAttempt {
    init() {
        let verifier = Self.random()
        self.init(verifier: verifier, challenge: Self.challenge(for: verifier), state: Self.random())
    }

    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    // 32 bytes from the system's cryptographic generator, in the characters
    // that are safe in a web address.
    private static func random() -> String {
        base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// The page on this Mac that OpenRouter sends the browser back to. It answers
// for as long as a sign-in is under way, and only to this Mac.
enum SignInServer {
    private enum Event: Sendable {
        case ready(port: UInt16)
        case answer(SignInAttempt.Answer)
    }

    // The code that ends a sign-in. `open` gets the port once the browser can
    // be sent off. Throws CancellationError when the user says no at
    // OpenRouter, and when the task is cancelled.
    static func code(
        for attempt: SignInAttempt,
        open: @MainActor (_ port: UInt16) -> Void
    ) async throws -> String {
        let parameters = NWParameters.tcp
        // The loopback address itself, so nothing else on the network can
        // connect, and the firewall has nothing to ask about.
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        defer { listener.cancel() }

        let queue = DispatchQueue(label: "com.chetangoel.MeetingRecorder.sign-in")
        let events = AsyncThrowingStream<Event, any Error> { continuation in
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready:
                    if let port = listener?.port { continuation.yield(.ready(port: port.rawValue)) }
                case let .failed(error):
                    continuation.finish(throwing: error)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { connection in
                connection.start(queue: queue)
                receive(from: connection) { request in
                    let answer = attempt.answer(in: request)
                    connection.send(
                        content: Data(answer.response.utf8),
                        isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() }
                    )
                    continuation.yield(.answer(answer))
                }
            }
            listener.start(queue: queue)
        }

        for try await event in events {
            switch event {
            case let .ready(port): await open(port)
            case let .answer(.code(code)): return code
            case .answer(.refused): throw CancellationError()
            case .answer(.unrelated): continue
            }
        }
        throw CancellationError()
    }

    // Collects a request up to the empty line that ends its head. There is
    // nothing of interest after that.
    private static func receive(
        from connection: NWConnection,
        after received: Data = Data(),
        completion: @escaping @Sendable (String) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, isComplete, error in
            let head = received + (data ?? Data())
            let isFinished = isComplete || error != nil || head.count >= 16_384
            if isFinished || head.range(of: Data("\r\n\r\n".utf8)) != nil {
                completion(String(decoding: head, as: UTF8.self))
            } else {
                receive(from: connection, after: head, completion: completion)
            }
        }
    }
}
