import Foundation

// What OpenRouter says about a key it accepts.
struct OpenRouterKey: Equatable, Sendable {
    // US dollars spent with the key since the month began.
    var usedThisMonth: Double? = nil
    // What is left of the key's own spending limit. Nil without a limit.
    var remaining: Double? = nil
    // Nobody has bought credits for the account yet.
    var hasNoCredits = false
}

extension OpenRouterKey: Decodable {
    private enum CodingKeys: String, CodingKey {
        case usedThisMonth = "usage_monthly"
        case remaining = "limit_remaining"
        case hasNoCredits = "is_free_tier"
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        usedThisMonth = try values.decodeIfPresent(Double.self, forKey: .usedThisMonth)
        remaining = try values.decodeIfPresent(Double.self, forKey: .remaining)
        hasNoCredits = try values.decodeIfPresent(Bool.self, forKey: .hasNoCredits) ?? false
    }

    init(answer data: Data) throws {
        struct Answer: Decodable { let data: OpenRouterKey }
        self = try JSONDecoder().decode(Answer.self, from: data).data
    }
}

// Where the app stands with OpenRouter.
enum AccountStatus: Equatable, Sendable {
    // Without a key. The failure is why the last attempt to sign in didn't
    // bring one.
    case signedOut(MeetingFailure? = nil)
    // The browser is open at OpenRouter.
    case signingIn
    case checking
    case signedIn(OpenRouterKey, checkedAt: Date)
    // OpenRouter doesn't know the saved key, or doesn't any more.
    case rejected
    // The key is saved, but OpenRouter couldn't be asked about it.
    case unchecked(MeetingFailure)
}

// What Settings says about the account, as plain values: the pane draws it
// and the tests read it.
struct AccountSummary: Equatable, Sendable {
    enum Mark: Equatable, Sendable {
        case working
        case good
        case warning
    }

    enum Action: Equatable, Sendable {
        case signIn
        case cancel
        case signOut
        case checkAgain
        case fix(MeetingFailure.Fix)

        var title: String {
            switch self {
            case .signIn: "Sign In…"
            case .cancel: "Cancel"
            case .signOut: "Sign Out"
            case .checkAgain: "Check Again"
            case let .fix(fix): fix.title
            }
        }
    }

    // Something about the account that will keep the next meeting from being
    // transcribed, although the key itself works.
    struct Notice: Equatable, Sendable {
        let title: String
        let detail: String
        let action: Action
    }

    let title: String
    let detail: String
    var mark: Mark? = nil
    var actions: [Action] = []
    var notice: Notice? = nil
    // Pasting a key is offered wherever signing in is.
    var offersKeyEntry: Bool { actions.contains(.signIn) }

    init(_ status: AccountStatus, now: Date = .now, locale: Locale = .current) {
        switch status {
        case .signedOut(nil):
            title = "Not Signed In"
            detail = "Recordings are kept, but can’t be transcribed."
            actions = [.signIn]
        case let .signedOut(failure?):
            title = "Couldn’t Sign In"
            detail = "\(failure.reason). Recordings are kept, but can’t be transcribed."
            mark = .warning
            actions = [.signIn]
        case .signingIn:
            title = "Signing In…"
            detail = "Continue in your browser."
            mark = .working
            actions = [.cancel]
        case .checking:
            title = "Checking the Key…"
            detail = "Asking OpenRouter whether it works."
            mark = .working
        case let .signedIn(key, checkedAt):
            title = "Signed In"
            detail = [Self.checked(checkedAt, now: now, locale: locale), Self.used(key.usedThisMonth, locale: locale)]
                .compactMap { $0 }
                .joined(separator: " · ")
            mark = .good
            actions = [.signOut]
            notice = Self.notice(about: key)
        case .rejected:
            title = "Key Not Accepted"
            detail = "OpenRouter doesn’t know the saved key. Recordings are kept, but can’t be transcribed."
            mark = .warning
            actions = [.signIn]
        case let .unchecked(failure):
            title = "Key Saved"
            detail = "It couldn’t be checked because \(failure.reasonAfterBecause)."
            actions = [.checkAgain, .signOut]
        }
    }

    private static func notice(about key: OpenRouterKey) -> Notice? {
        if let remaining = key.remaining, remaining <= 0 {
            return Notice(
                title: "Spending Limit Reached",
                detail: "The key can’t pay for another meeting until its limit is higher.",
                action: .fix(.changeKeyLimit)
            )
        }
        if key.hasNoCredits {
            return Notice(
                title: "No Credits Yet",
                detail: "OpenRouter takes the cost of each meeting from your account’s credits.",
                action: .fix(.addCredits)
            )
        }
        return nil
    }

    private static func checked(_ date: Date, now: Date, locale: Locale) -> String {
        switch Int(now.timeIntervalSince(date) / 60) {
        case ...0: "Key checked just now"
        case 1: "Key checked a minute ago"
        case let minutes where minutes < 60: "Key checked \(minutes) minutes ago"
        default: "Key checked at \(date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale)))"
        }
    }

    private static func used(_ amount: Double?, locale: Locale) -> String? {
        guard let amount, amount > 0 else { return nil }
        let style = FloatingPointFormatStyle<Double>.Currency(code: "USD", locale: locale)
            .precision(.fractionLength(2))
        guard amount >= 0.01 else { return "less than \(0.01.formatted(style)) used this month" }
        return "\(amount.formatted(style)) used this month"
    }
}

// One sign-in at OpenRouter, in the browser: OAuth with PKCE. OpenRouter
// sends the browser back to this Mac with a code, and only the attempt that
// asked for it can turn that code into a key.
// https://openrouter.ai/docs/guides/overview/auth/oauth
struct SignInAttempt: Equatable, Sendable {
    // Stays on this Mac until the code is exchanged for the key.
    let verifier: String
    // The verifier's SHA-256, which OpenRouter compares it with.
    let challenge: String
    // Comes back with the code, and tells this attempt's answer from any
    // other request to the same port.
    let state: String

    private static let path = "/signed-in"

    func page(answeringOn port: UInt16) -> URL {
        var components = URLComponents(string: "https://openrouter.ai/auth")!
        components.queryItems = [
            URLQueryItem(name: "callback_url", value: "http://localhost:\(port)\(Self.path)"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            // What the key is called in the user's list at OpenRouter.
            URLQueryItem(name: "key_label", value: "Meeting Recorder"),
            URLQueryItem(name: "state", value: state),
        ]
        return components.url!
    }

    enum Answer: Equatable, Sendable {
        case code(String)
        // Back from OpenRouter without a code: access was denied.
        case refused
        // A request for an icon, or from someone else.
        case unrelated
    }

    // Reads the first line of the browser's request, which looks like
    // "GET /signed-in?code=…&state=… HTTP/1.1".
    func answer(in request: String) -> Answer {
        let line = request.prefix { !$0.isNewline }.split(separator: " ")
        guard line.count == 3, line[0] == "GET",
              let target = URLComponents(string: "http://localhost\(line[1])"),
              target.path == Self.path
        else { return .unrelated }
        func value(_ name: String) -> String? {
            target.queryItems?.first { $0.name == name }?.value
        }
        guard let code = value("code"), !code.isEmpty else { return .refused }
        return value("state") == state ? .code(code) : .unrelated
    }
}

extension SignInAttempt.Answer {
    // What the browser shows once it is back on this Mac.
    var response: String {
        switch self {
        case .code:
            Self.page("You can close this tab", "Meeting Recorder finishes signing in by itself.")
        case .refused:
            Self.page("You aren’t signed in", "You can close this tab and try again in Meeting Recorder.")
        case .unrelated:
            "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
    }

    private static func page(_ title: String, _ text: String) -> String {
        let html = """
            <!doctype html>
            <html lang="en">
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width">
            <title>Meeting Recorder</title>
            <style>
            :root { color-scheme: light dark }
            body { font: 17px/1.5 system-ui; display: grid; place-content: center; min-height: 90vh; text-align: center }
            h1 { font-size: 26px; margin: 0 }
            p { margin: 4px 0; opacity: .65 }
            </style>
            <h1>\(title)</h1>
            <p>\(text)</p>
            </html>
            """
        return """
            HTTP/1.1 200 OK\r
            Content-Type: text/html; charset=utf-8\r
            Content-Length: \(html.utf8.count)\r
            Cache-Control: no-store\r
            Connection: close\r
            \r
            \(html)
            """
    }
}
