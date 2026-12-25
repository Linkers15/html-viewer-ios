import XCTest

final class AppFlowTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
        app.launch()
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 15), "\(element) is missing", file: file, line: line)
        element.tap()
    }

    private func openWelcome() {
        tap(app.buttons["Open Welcome"])
        XCTAssertTrue(app.webViews.staticTexts["Welcome to HTML Viewer"].waitForExistence(timeout: 20))
    }

    func testFullscreenCornerHold() {
        shot("1 library")
        openWelcome()
        shot("2 top bar")
        tap(app.buttons["Menu"])
        sleep(1)
        shot("3 menu")
        tap(app.buttons["Fullscreen"])
        XCTAssertTrue(app.buttons["Menu"].waitForNonExistence(timeout: 5))
        sleep(1)
        shot("4 fullscreen")

        let corner = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.06))
        corner.press(forDuration: 0.8)
        XCTAssertFalse(app.buttons["Quit File"].waitForExistence(timeout: 1), "A short press must not open the menu")
        corner.press(forDuration: 2.8)
        sleep(1)
        shot("5 corner menu")
        // Files remember their mode, so put it back for the other tests.
        tap(app.buttons["Show Top Bar"])
        tap(app.buttons["Menu"])
        tap(app.buttons["Quit File"])
        XCTAssertTrue(app.buttons["Open Welcome"].waitForExistence(timeout: 5))
    }

    func testSwipeToDelete() {
        tap(app.buttons["Add"])
        tap(app.buttons["New HTML File"])
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.typeText(XCUIKeyboardKey.delete.rawValue + String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + "swipe.html")
        tap(app.alerts.buttons["Create"])
        XCTAssertTrue(app.textViews["code"].waitForExistence(timeout: 10))
        tap(app.buttons["Close"])

        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "swipe.html")).firstMatch
        for confirm in [false, true] {
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            row.swipeLeft()
            tap(app.buttons["Delete"].firstMatch)
            sleep(2)
            shot("14 delete \(confirm ? "confirm" : "cancel")")
            tap(app.alerts.buttons[confirm ? "Delete" : "Cancel"])
            sleep(2)
            XCTAssertEqual(app.state, .runningForeground, "The app crashed")
        }
        XCTAssertTrue(row.waitForNonExistence(timeout: 10))
        shot("15 deleted")
        XCTAssertTrue(app.buttons["Open Welcome"].exists)
    }

    func testTypingAndScrollingInEditor() {
        openWelcome()
        tap(app.buttons["Menu"])
        tap(app.buttons["Edit Source"])
        let code = app.textViews["code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        code.tap()
        for _ in 0..<4 {
            code.typeText("<b>\n\n  x\n")
            code.swipeUp(velocity: .fast)
            code.swipeDown(velocity: .fast)
        }
        XCTAssertTrue(app.buttons["Save"].isEnabled)
    }

    func testDevToolsAndEditor() {
        openWelcome()
        tap(app.buttons["Menu"])
        tap(app.buttons["DevTools"])
        tap(app.buttons["Console"])
        let input = app.descendants(matching: .any)["console-input"].firstMatch
        tap(input)
        input.typeText("6*7")
        tap(app.buttons["Run"])
        XCTAssertTrue(app.staticTexts["42"].waitForExistence(timeout: 5))
        shot("6 console")
        for (index, panel) in ["Elements", "Network", "Storage"].enumerated() {
            tap(app.buttons[panel])
            sleep(2)
            shot("\(7 + index) \(panel.lowercased())")
        }
        tap(app.buttons["Close DevTools"])

        tap(app.buttons["Menu"])
        tap(app.buttons["Edit Source"])
        let code = app.textViews["code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        sleep(1)
        shot("10 editor")
        code.tap()
        code.typeText("x")
        tap(app.buttons["Save"])
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        tap(app.buttons["Close"])

        tap(app.buttons["tabs"])
        sleep(1)
        shot("11 tabs")
    }
}
