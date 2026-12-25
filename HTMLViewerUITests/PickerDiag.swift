import XCTest

final class PickerDiag: XCTestCase {
    let app = XCUIApplication()
    func shot(_ n: String) { let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a) }

    func open(_ path: [String], tag: String, byCoordinate: Bool) {
        app.launch()
        app.buttons["Add"].tap(); app.buttons["Import Files or ZIP"].tap(); sleep(3)
        let b = app.tabBars.buttons["Browse"]; if b.exists { b.tap() }
        for name in path {
            let c = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@ OR identifier BEGINSWITH %@", name, name)).firstMatch
            if c.waitForExistence(timeout: 6) { c.tap() } else { print("DIAG \(tag) no cell \(name)") }
            sleep(1)
        }
        shot("\(tag) before")
        for q in app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Open'")).allElementsBoundByIndex {
            print("DIAG \(tag) button label=\(q.label) id=\(q.identifier) frame=\(q.frame) hittable=\(q.isHittable) enabled=\(q.isEnabled)")
        }
        if byCoordinate {
            let w = app.windows.firstMatch.frame
            app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: w.width - 40, dy: w.height * 0.104)).tap()
        } else { app.buttons["Open"].firstMatch.tap() }
        sleep(4); shot("\(tag) after")
        print("DIAG \(tag) state=\(app.state.rawValue) searchStillThere=\(app.buttons["Deselect All"].exists)")
    }

    func testOwnFileCoordinate() { open(["HTML Viewer", "Welcome", "second"], tag: "own-coord", byCoordinate: true) }
    func testOutsideCoordinate() { open(["On My iPhone", "outside"], tag: "outside-coord", byCoordinate: true) }
    func testOutsideElement() { open(["On My iPhone", "outside"], tag: "outside-elem", byCoordinate: false) }
}
