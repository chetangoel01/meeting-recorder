import XCTest

// From the red button to the notes, with a made-up OpenRouter (see Demo).
@MainActor
final class RecordingUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
    }

    private func launch(_ arguments: String...) {
        app.launchArguments = ["--demo"] + arguments
        app.launch()
    }

    // The microphone is allowed before the tests, but notifications can't be.
    private func answerQuestions() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons["Allow"]
        if allow.waitForExistence(timeout: 5) { allow.tap() }
    }

    // A row reads out its name and then when it was.
    private func meeting(_ name: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
    }

    // The list below the page has the same buttons.
    private func inFront(_ button: String) -> XCUIElement {
        let all = app.buttons.matching(identifier: button)
        return all.allElementsBoundByIndex.first { $0.isHittable } ?? all.firstMatch
    }

    private var elapsed: String { app.buttons["elapsed"].value as? String ?? "" }

    func testARecordingBecomesNotes() {
        launch("--demo-empty")
        XCTAssertTrue(app.staticTexts["No Meetings Yet"].waitForExistence(timeout: 20))
        app.buttons["Start Recording"].tap()

        // The page to write on opens by itself, and the list is below it.
        XCTAssertTrue(app.buttons["Close"].firstMatch.waitForExistence(timeout: 20))
        sleep(2)
        inFront("Close").tap()
        sleep(1)
        let pause = app.buttons["Pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 20))
        sleep(2)
        // The panel has taken the place of the tabs and the button.
        XCTAssertFalse(app.buttons["Search"].isEnabled)
        XCTAssertFalse(app.buttons["Start Recording"].isHittable)
        pause.tap()
        XCTAssertTrue(app.buttons["Resume"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["elapsed"].label, "Paused")
        let paused = elapsed
        XCTAssertNotEqual(paused, "0:00")
        sleep(3)
        XCTAssertEqual(elapsed, paused)
        app.buttons["Resume"].tap()
        XCTAssertTrue(pause.waitForExistence(timeout: 5))

        app.buttons["elapsed"].tap()
        let page = app.textViews["My notes"]
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        page.tap()
        page.typeText("Ask Tom about the copy")
        // Without the keyboard, Stop is as large as Record was.
        app.buttons["Hide Keyboard"].tap()
        sleep(1)
        inFront("Pause").tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH 'Paused'")).firstMatch.waitForExistence(timeout: 5))
        inFront("Resume").tap()
        sleep(1)
        inFront("Stop").tap()
        answerQuestions()

        let row = self.meeting("Onboarding Test Results")
        XCTAssertTrue(row.waitForExistence(timeout: 60))
        XCTAssertTrue(app.buttons["Start Recording"].isHittable)
        XCTAssertTrue(app.buttons["Search"].isHittable)
        row.tap()
        XCTAssertTrue(app.staticTexts["Open questions"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Action items"].exists)
        XCTAssertTrue(app.staticTexts["Ask Tom about the copy"].exists)
        app.buttons["Transcript"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'start with onboarding'")).firstMatch.waitForExistence(timeout: 5))
    }

    func testARecordingSurvivesTheEndOfTheApp() {
        launch("--demo-empty")
        app.buttons["Start Recording"].tap()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 20))
        sleep(5)
        app.terminate()
        launch("--demo-keep")
        XCTAssertTrue(meeting("Onboarding Test Results").waitForExistence(timeout: 60))
    }

    // The page once closed itself together with Settings.
    func testEnteringAKey() {
        launch("--demo-empty", "--demo-signedout")
        app.buttons["More"].tap()
        app.buttons["Settings"].tap()
        app.buttons["Use an API Key Instead…"].tap()
        let field = app.secureTextFields["API Key"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        sleep(2)
        XCTAssertTrue(field.isHittable)
        field.tap()
        field.typeText("demo-key")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Signed In"].waitForExistence(timeout: 10))
        XCTAssertFalse(field.exists)
    }

    // The field takes the place of the red button, which has to come back.
    func testSearching() {
        launch()
        XCTAssertTrue(meeting("Weekly Product Sync").waitForExistence(timeout: 20))
        app.buttons["Search"].tap()
        // Nothing is typed: the simulator's keyboard sometimes stays away.
        XCTAssertTrue(app.descendants(matching: .any)["searchField"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Start Recording"].exists)
        app.buttons["Close"].tap()
        XCTAssertTrue(app.buttons["Start Recording"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Start Recording"].isHittable)
        XCTAssertTrue(meeting("Weekly Product Sync").exists)
    }

    // The box stays ticked in the notes, because it is in the file.
    func testTickingATask() {
        launch()
        XCTAssertTrue(meeting("Weekly Product Sync").waitForExistence(timeout: 20))
        meeting("Weekly Product Sync").tap()
        let task = app.buttons["Set up the test (Tom)"].firstMatch
        XCTAssertTrue(task.waitForExistence(timeout: 10))
        XCTAssertEqual(task.value as? String, "Not done")
        task.tap()
        sleep(1)
        XCTAssertEqual(task.value as? String, "Done")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        sleep(1)
        meeting("Weekly Product Sync").tap()
        XCTAssertTrue(task.waitForExistence(timeout: 10))
        XCTAssertEqual(task.value as? String, "Done")
    }

    func testListening() {
        launch()
        XCTAssertTrue(meeting("Weekly Product Sync").waitForExistence(timeout: 20))
        meeting("Weekly Product Sync").tap()
        let play = app.buttons["Play Recording"]
        XCTAssertTrue(play.waitForExistence(timeout: 10))
        play.tap()
        let pause = app.buttons["Pause Recording"]
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        sleep(2)
        pause.tap()
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        let position = app.descendants(matching: .any)["Position"].firstMatch.value as? String ?? ""
        XCTAssertFalse(position.hasPrefix("0:00"), position)
    }

    func testDays() {
        launch()
        XCTAssertTrue(meeting("Weekly Product Sync").waitForExistence(timeout: 20))
        app.buttons["Days"].tap()
        let before = app.buttons["Week Before"]
        XCTAssertTrue(before.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Week After"].isEnabled)
        before.tap()
        XCTAssertTrue(app.buttons["Week After"].isEnabled)
        app.buttons["Week After"].tap()
        sleep(1)
        let block = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Weekly Product Sync' AND label CONTAINS 'Product'")).allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(block)
        block?.tap()
        XCTAssertTrue(app.staticTexts["Action items"].waitForExistence(timeout: 10))
    }

    func testSettingsAndFolders() {
        launch()
        XCTAssertTrue(meeting("Weekly Product Sync").waitForExistence(timeout: 20))
        app.buttons["More"].tap()
        app.buttons["Folders"].tap()
        app.buttons["Hiring"].tap()
        XCTAssertTrue(meeting("Interview Debrief").waitForExistence(timeout: 5))
        XCTAssertFalse(meeting("Weekly Product Sync").exists)
        app.buttons["More"].tap()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["Signed In"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.switches["Keep Notes in iCloud Drive"].exists || app.swipeUpTo("Keep Notes in iCloud Drive"))
    }
}

private extension XCUIApplication {
    func swipeUpTo(_ toggle: String) -> Bool {
        for _ in 0..<4 {
            swipeUp()
            if switches[toggle].exists { return true }
        }
        return false
    }
}
