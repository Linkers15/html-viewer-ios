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

    func testImportWithFilePicker() {
        tap(app.buttons["Add"])
        tap(app.buttons["Import Files or ZIP"])
        sleep(3)
        shot("12 picker")
        // The library itself is visible in Files, so the sample page can be picked from there.
        let browse = app.tabBars.buttons["Browse"]
        if browse.waitForExistence(timeout: 5) { browse.tap() }
        for name in ["On My iPhone", "HTML Viewer", "Welcome", "second"] {
            let cell = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@ OR identifier BEGINSWITH %@", name, name)).firstMatch
            if cell.waitForExistence(timeout: 8) { cell.tap() }
            sleep(1)
            shot("13 picker \(name)")
        }
        tap(app.buttons["Open"].firstMatch)
        sleep(3)
        shot("14 imported")
        // File rows are buttons, labelled with the name, size and date.
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "second.html")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.webViews.staticTexts["Second page"].waitForExistence(timeout: 10))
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
