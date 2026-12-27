#if os(macOS)
import AppKit
#endif
import Foundation

// Where the key is kept. The tests keep it in memory.
struct KeyStorage: Sendable {
    let hasKey: @Sendable () -> Bool
    let load: @Sendable () async -> String?
    let save: @Sendable (String) throws -> Void
    let delete: @Sendable () throws -> Void

    static let keychain = KeyStorage(
        hasKey: KeychainStore.hasAPIKey,
        load: KeychainStore.loadAPIKeyInBackground,
        save: KeychainStore.saveAPIKey,
        delete: KeychainStore.deleteAPIKey
    )
}

// The user's account at OpenRouter: signing in, pasting a key, and what
// OpenRouter says about the key that is saved.
@MainActor
final class OpenRouterAccount: ObservableObject {
    enum KeyProblem: LocalizedError {
        case notAccepted

        var errorDescription: String? {
            "OpenRouter doesn’t know this key. Check that all of it was copied."
        }
    }

    @Published private(set) var status: AccountStatus

    // There is a new key, or none any more. True when OpenRouter has just
    // accepted the new one.
    var keyChanged: (_ isAccepted: Bool) -> Void = { _ in }

    // Shows OpenRouter's page. Nil once it has answered.
#if os(macOS)
    var showPage: (URL?) -> Void = { page in
        if let page {
            NSWorkspace.shared.open(page)
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }
#else
    var showPage: (URL?) -> Void = { _ in }
#endif

    private let client: OpenRouterClient
    private let storage: KeyStorage
    // Signing in, or checking the saved key.
    private var work: Task<Void, Never>?
    private var statusBeforeSignIn: AccountStatus?

    init(client: OpenRouterClient = OpenRouterClient(), storage: KeyStorage = .keychain) {
        self.client = client
        self.storage = storage
        status = storage.hasKey() ? .checking : .signedOut()
    }

    var hasKey: Bool { storage.hasKey() }

    // MARK: - Checking the saved key

    // Asks OpenRouter about the saved key, unless it has just said that the
    // key works.
    func refresh() {
        guard work == nil else { return }
        guard hasKey else {
            if case .signedOut = status { return }
            status = .signedOut()
            return
        }
        if case let .signedIn(_, checkedAt) = status, Date.now.timeIntervalSince(checkedAt) < 10 { return }
        checkSavedKey()
    }

    func checkSavedKey() {
        // A key that worked a while ago stays on screen until there is news.
        if case .signedIn = status {} else { status = .checking }
        begin { [storage] in
            // The keychain can refuse to hand it out, or ask for the login
            // password first.
            guard let key = await storage.load(), !key.isEmpty else {
                return .unchecked(MeetingFailure(.other("the keychain didn’t hand it out")))
            }
            return await self.verdict(on: key)
        }
    }

    private func verdict(on key: String) async -> AccountStatus {
        do {
            return .signedIn(try await client.details(of: key), checkedAt: .now)
        } catch {
            let failure = MeetingFailure(error)
            return failure.kind == .keyRejected ? .rejected : .unchecked(failure)
        }
    }

    // MARK: - A new key

    // Saves a pasted key, unless OpenRouter refuses it: a mistake shows here,
    // and not after a meeting. A key that can't be checked right now is
    // saved, because the next meeting may well be online.
    func use(_ pasted: String) async throws {
        let key = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        let verdict = await verdict(on: key)
        guard verdict != .rejected else { throw KeyProblem.notAccepted }
        try adopt(key, verdict)
    }

    // Opens OpenRouter in the browser. The key it sends back goes straight
    // into the keychain.
    func signIn() {
        // For someone who then doesn't go through with it. Why the last
        // attempt failed is old news by then.
        if case .signedOut = status { statusBeforeSignIn = .signedOut() } else { statusBeforeSignIn = status }
        status = .signingIn
        begin { [client] in
            let attempt = SignInAttempt()
            do {
                let code = try await SignInServer.code(for: attempt) { port in
                    self.showPage(attempt.page(answeringOn: port))
                }
                self.status = .checking
                self.showPage(nil)
                let key = try await client.key(for: code, from: attempt)
                try self.adopt(key, await self.verdict(on: key))
                return self.status
            } catch is CancellationError {
                return self.statusBeforeSignIn ?? .signedOut()
            } catch let TranscriptionError.server(status, _) where (400..<500).contains(status) {
                return .signedOut(MeetingFailure(.other("OpenRouter didn’t accept the sign-in")))
            } catch {
                return .signedOut(MeetingFailure(error))
            }
        }
    }

    func cancelSignIn() {
        guard status == .signingIn else { return }
        work?.cancel()
        work = nil
        status = statusBeforeSignIn ?? .signedOut()
    }

    func signOut() {
        work?.cancel()
        work = nil
        try? storage.delete()
        status = hasKey ? status : .signedOut()
        keyChanged(false)
    }

    private func adopt(_ key: String, _ verdict: AccountStatus) throws {
        try storage.save(key)
        status = verdict
        if case .signedIn = verdict { keyChanged(true) } else { keyChanged(false) }
    }

    // One thing at a time. What was cancelled has no say in the outcome.
    private func begin(_ operation: @escaping @MainActor () async -> AccountStatus) {
        work?.cancel()
        work = Task {
            let outcome = await operation()
            guard !Task.isCancelled else { return }
            status = outcome
            work = nil
        }
    }
}
