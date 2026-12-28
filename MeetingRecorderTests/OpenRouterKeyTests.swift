import XCTest
@testable import MeetingRecorder

final class OpenRouterKeyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_798_000_000)
    private let locale = Locale(identifier: "en_US")

    private func summary(_ status: AccountStatus) -> AccountSummary {
        AccountSummary(status, now: now, locale: locale)
    }

    private func signedIn(_ key: OpenRouterKey, minutesAgo: Double = 0) -> AccountSummary {
        summary(.signedIn(key, checkedAt: now.addingTimeInterval(-minutesAgo * 60)))
    }

    // MARK: - OpenRouter's answer

    func testReadsWhatOpenRouterSaysAboutAKey() throws {
        let json = """
            {"data": {"label": "sk-or-v1-abc...123", "limit": 10, "limit_remaining": 9.62, "limit_reset": "monthly",
            "usage": 4.2, "usage_daily": 0, "usage_monthly": 0.38, "is_free_tier": false, "expires_at": null}}
            """
        XCTAssertEqual(
            try OpenRouterKey(answer: Data(json.utf8)),
            OpenRouterKey(usedThisMonth: 0.38, remaining: 9.62, hasNoCredits: false)
        )
    }

    func testAKeyWithoutALimitHasNothingRemaining() throws {
        let json = #"{"data": {"limit": null, "limit_remaining": null, "usage_monthly": 0, "is_free_tier": true}}"#
        XCTAssertEqual(
            try OpenRouterKey(answer: Data(json.utf8)),
            OpenRouterKey(usedThisMonth: 0, remaining: nil, hasNoCredits: true)
        )
    }

    // MARK: - What Settings says

    func testWithoutAKeyThePaneSaysWhatThatMeans() {
        let summary = summary(.signedOut())
        XCTAssertEqual(summary.title, "Not Signed In")
        XCTAssertEqual(summary.detail, "Recordings are kept, but can’t be transcribed.")
        XCTAssertEqual(summary.actions, [.signIn])
        XCTAssertTrue(summary.offersKeyEntry)
    }

    func testAWorkingKeyShowsWhatItSpent() {
        let summary = signedIn(OpenRouterKey(usedThisMonth: 0.38))
        XCTAssertEqual(summary.title, "Signed In")
        XCTAssertEqual(summary.detail, "Key checked just now · $0.38 used this month")
        XCTAssertEqual(summary.mark, .good)
        XCTAssertEqual(summary.actions, [.signOut])
        XCTAssertFalse(summary.offersKeyEntry)
        XCTAssertNil(summary.notice)
    }

    func testTheCheckGetsOlderWhileThePaneIsOpen() {
        let key = OpenRouterKey()
        XCTAssertEqual(signedIn(key, minutesAgo: 1).detail, "Key checked a minute ago")
        XCTAssertEqual(signedIn(key, minutesAgo: 12).detail, "Key checked 12 minutes ago")
        XCTAssertTrue(signedIn(key, minutesAgo: 90).detail.hasPrefix("Key checked at "))
        // A clock that was set back.
        XCTAssertEqual(signedIn(key, minutesAgo: -3).detail, "Key checked just now")
    }

    func testAFewTenthsOfACentAreNotNothing() {
        XCTAssertEqual(
            signedIn(OpenRouterKey(usedThisMonth: 0.004)).detail,
            "Key checked just now · less than $0.01 used this month"
        )
        XCTAssertEqual(signedIn(OpenRouterKey(usedThisMonth: 0)).detail, "Key checked just now")
    }

    func testAnEmptyAccountIsNoticedBeforeAMeetingIs() {
        XCTAssertEqual(signedIn(OpenRouterKey(remaining: 0)).notice?.action, .fix(.changeKeyLimit))
        XCTAssertEqual(signedIn(OpenRouterKey(hasNoCredits: true)).notice?.action, .fix(.addCredits))
        XCTAssertNil(signedIn(OpenRouterKey(remaining: 2)).notice)
    }

    func testARefusedKeyOffersBothWaysToANewOne() {
        let summary = summary(.rejected)
        XCTAssertEqual(summary.title, "Key Not Accepted")
        XCTAssertEqual(summary.mark, .warning)
        XCTAssertEqual(summary.actions, [.signIn])
        XCTAssertTrue(summary.offersKeyEntry)
    }

    func testAKeyThatCouldNotBeCheckedIsNotCalledWrong() {
        let summary = summary(.unchecked(MeetingFailure(.offline)))
        XCTAssertEqual(summary.title, "Key Saved")
        XCTAssertEqual(summary.detail, "It couldn’t be checked because this Mac is offline.")
        XCTAssertNil(summary.mark)
        XCTAssertEqual(summary.actions, [.checkAgain, .signOut])
    }

    func testAFailedSignInSaysWhy() {
        let summary = summary(.signedOut(MeetingFailure(.unreachable)))
        XCTAssertEqual(summary.title, "Couldn’t Sign In")
        XCTAssertEqual(
            summary.detail,
            "OpenRouter couldn’t be reached. Recordings are kept, but can’t be transcribed."
        )
        XCTAssertEqual(summary.actions, [.signIn])
    }

    func testSigningInCanBeCancelled() {
        XCTAssertEqual(summary(.signingIn).actions, [.cancel])
        XCTAssertEqual(summary(.checking).actions, [])
    }
}

final class SignInAttemptTests: XCTestCase {
    private let attempt = SignInAttempt(verifier: "secret", challenge: "hash", state: "s1")

    func testTheBrowserOpensOpenRouterAndComesBackToThisMac() throws {
        let page = attempt.page(answeringOn: 51423)
        let components = try XCTUnwrap(URLComponents(url: page, resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value) })

        XCTAssertEqual(components.host, "openrouter.ai")
        XCTAssertEqual(components.path, "/auth")
        XCTAssertEqual(items["callback_url"], "http://localhost:51423/signed-in")
        XCTAssertEqual(items["code_challenge"], "hash")
        XCTAssertEqual(items["code_challenge_method"], "S256")
        XCTAssertEqual(items["key_label"], "Meeting Recorder")
        XCTAssertEqual(items["state"], "s1")
        XCTAssertFalse(page.absoluteString.contains("secret"))
    }

    func testTheCodeIsReadFromTheRequest() {
        XCTAssertEqual(
            attempt.answer(in: "GET /signed-in?code=ab%2Fc&state=s1 HTTP/1.1\r\nHost: localhost:51423\r\n\r\n"),
            .code("ab/c")
        )
    }

    func testACodeForAnotherAttemptIsIgnored() {
        XCTAssertEqual(attempt.answer(in: "GET /signed-in?code=abc&state=other HTTP/1.1\r\n\r\n"), .unrelated)
        XCTAssertEqual(attempt.answer(in: "GET /signed-in?code=abc HTTP/1.1\r\n\r\n"), .unrelated)
    }

    func testOtherRequestsAreIgnored() {
        XCTAssertEqual(attempt.answer(in: "GET /favicon.ico HTTP/1.1\r\n\r\n"), .unrelated)
        XCTAssertEqual(attempt.answer(in: "POST /signed-in?code=abc&state=s1 HTTP/1.1\r\n\r\n"), .unrelated)
        XCTAssertEqual(attempt.answer(in: ""), .unrelated)
    }

    func testComingBackWithoutACodeMeansNo() {
        XCTAssertEqual(attempt.answer(in: "GET /signed-in?error=access_denied HTTP/1.1\r\n\r\n"), .refused)
        XCTAssertEqual(attempt.answer(in: "GET /signed-in HTTP/1.1\r\n\r\n"), .refused)
    }

    func testTheBrowserGetsACompleteAnswer() throws {
        for answer in [SignInAttempt.Answer.code("abc"), .refused] {
            let parts = answer.response.components(separatedBy: "\r\n\r\n")
            XCTAssertEqual(parts.count, 2)
            XCTAssertTrue(parts[0].hasPrefix("HTTP/1.1 200 OK\r\n"))
            XCTAssertTrue(parts[0].contains("Content-Length: \(parts[1].utf8.count)"))
            // The code has done its work and isn't shown to anyone.
            XCTAssertFalse(parts[1].contains("abc"))
        }
        XCTAssertTrue(SignInAttempt.Answer.unrelated.response.hasPrefix("HTTP/1.1 404 Not Found\r\n"))
    }
}
