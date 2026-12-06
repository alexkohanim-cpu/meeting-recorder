import XCTest

final class RecordFlowUITests: XCTestCase {
    func testRecordPauseResumeStop() throws {
        let app = XCUIApplication()
        addUIInterruptionMonitor(withDescription: "Microphone permission") { alert in
            for label in ["Allow", "OK"] where alert.buttons[label].exists {
                alert.buttons[label].tap()
                return true
            }
            return false
        }
        app.launch()
        app.buttons["record"].tap()
        app.tap()  // lets the interruption monitor answer a permission alert, if one shows
        let pause = app.buttons["pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 10), "Recording did not start")
        sleep(3)
        pause.tap()
        XCTAssertTrue(app.buttons["resume"].waitForExistence(timeout: 5))
        sleep(1)
        app.buttons["resume"].tap()
        sleep(3)
        app.buttons["stop"].tap()
        let saved = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Saved 0:0'")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5), "No 'Saved' message after Stop")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
    }
}
