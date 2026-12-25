import XCTest

final class PickerDiag: XCTestCase {
    let app = XCUIApplication()
    override func setUp() { continueAfterFailure = false }
    func shot(_ n: String) { let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a) }
    func cell(_ name: String) -> XCUIElement {
        app.cells.matching(NSPredicate(format: "label BEGINSWITH %@ OR identifier BEGINSWITH %@", name, name)).firstMatch
    }

    func run(_ target: String, folder: String, original: Bool, tag: String) {
        app.launchArguments = ["-diagOriginal", original ? "YES" : "NO"]
        app.launch()
        app.buttons["Add"].tap(); app.buttons["Import Files or ZIP"].tap(); sleep(4)
        for step in 0..<9 {
            if cell(target).waitForExistence(timeout: 2) { break }
            if folder == "Welcome", cell("Welcome").exists { cell("Welcome").tap() }
            else if cell("HTML Viewer").exists, folder == "Welcome" { cell("HTML Viewer").tap() }
            else if cell("On My iPhone").exists { cell("On My iPhone").tap() }
            else if app.staticTexts["On My iPhone"].exists, app.staticTexts["Locations"].exists { app.staticTexts["On My iPhone"].tap() }
            else if app.tabBars.buttons["Browse"].exists, step == 0 { app.tabBars.buttons["Browse"].tap() }
            else { app.navigationBars.firstMatch.buttons.firstMatch.tap() }
            sleep(2)
        }
        guard cell(target).exists else { shot("\(tag) lost"); print("DIAG \(tag) NAVIGATION FAILED cells=\(app.cells.allElementsBoundByIndex.map(\.label))"); return }
        cell(target).tap(); sleep(1); shot("\(tag) before")
        let all = app.buttons.matching(NSPredicate(format: "label == 'Open'")).allElementsBoundByIndex
        for b in all { print("DIAG \(tag) open frame=\(b.frame) hittable=\(b.isHittable)") }
        NSLog("PICKDIAG tapping %@", tag)
        if let b = all.last(where: { $0.isHittable }) ?? all.last { b.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        else { print("DIAG \(tag) no open button; closed=\(!app.buttons["Deselect All"].exists)") }
        sleep(5); shot("\(tag) after")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", target + ".html")).firstMatch
        print("DIAG \(tag) pickerOpen=\(app.buttons["Deselect All"].exists) imported=\(row.exists)")
    }

    func test1() { run("second", folder: "Welcome", original: false, tag: "own-copy") }
    func test2() { run("second", folder: "Welcome", original: true, tag: "own-original") }
    func test3() { run("outside", folder: "", original: false, tag: "outside-copy") }
    func test4() { run("outside", folder: "", original: true, tag: "outside-original") }
}
