import WebKit
import XCTest
@testable import HTMLViewer

/// Loads real pages from the library and checks what they can do.
@MainActor
final class PageTests: XCTestCase {
    private var folder: URL!
    private let browser = BrowserModel.shared

    override func setUp() async throws {
        AppSettings.shared.blockNetworkForFiles = false
        folder = LibraryStore.shared.root.appendingPathComponent("test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        browser.closeAll()
        LibraryStore.shared.delete(folder)
    }

    private func open(_ html: String, files: [String: String] = [:]) async throws -> Tab {
        for (name, text) in files { try Data(text.utf8).write(to: folder.appendingPathComponent(name)) }
        let page = folder.appendingPathComponent("index.html")
        try Data(html.utf8).write(to: page)
        browser.open(file: page)
        let tab = try XCTUnwrap(browser.current)
        try await waitUntil("page load") { tab.webView?.url != nil && !tab.isLoading && tab.progress == 1 }
        return tab
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("Timed out waiting for \(what)")
    }

    private func evaluate(_ code: String, in tab: Tab) async throws -> String {
        let view = try XCTUnwrap(tab.webView)
        return try await view.runAsync("return String(await (async () => { \(code) })())", in: .page) as? String ?? ""
    }

    /// Polls the page itself: WebKit reports loading progress separately from script execution.
    private func waitForScript(_ condition: String, in tab: Tab) async throws {
        for _ in 0..<50 {
            if try await evaluate("return \(condition)", in: tab) == "true" { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let state = try await evaluate("return document.readyState + ' ' + location.href", in: tab)
        XCTFail("\(condition) never became true. Page: \(state). Console: \(tab.console.entries.map(\.text))")
    }

    /// Guards against module scripts that only load some of the time.
    func testModulesLoadEveryTime() async throws {
        for round in 1...25 {
            let tab = try await open("<title>\(round)</title><script type=module src=/app.js></script>",
                                     files: ["app.js": "import { x } from './lib.js'; window.x = x;", "lib.js": "export const x = \(round);"])
            let early = try await evaluate("return document.readyState + ' ' + document.title + ' ' + window.x", in: tab)
            if early != "complete \(round) \(round)" { print("EARLY round \(round): \(early)") }
            try await waitForScript("window.x === \(round)", in: tab)
            browser.close(tab)
        }
    }

    func testModulesFetchCookiesAndStorage() async throws {
        let tab = try await open("<script type=module src=/app.js></script>",
                                 files: ["app.js": "import { x } from './lib.js'; window.x = x;", "lib.js": "export const x = 42;", "d.json": "{\"a\":7}"])
        try await waitForScript("window.x === 42", in: tab)
        let json = try await evaluate("return (await (await fetch('d.json')).json()).a", in: tab)
        XCTAssertEqual(json, "7")
        let cookie = try await evaluate("document.cookie = 'a=1; max-age=60'; document.cookie = 'b=2'; document.cookie = 'b=; max-age=0'; return document.cookie", in: tab)
        XCTAssertEqual(cookie, "a=1")
        _ = try await evaluate("localStorage.setItem('k', 'v')", in: tab)

        let items: [StorageItem] = try await tab.call("storage(kind)", ["kind": "local"])
        XCTAssertEqual(items, [StorageItem(key: "k", value: "v")])
        try await tab.perform("storageSet(kind, key, value)", ["kind": "local", "key": "k", "value": "changed"])
        let changed = try await evaluate("return localStorage.k", in: tab)
        XCTAssertEqual(changed, "changed")
        let cookies: [StorageItem] = try await tab.call("cookies()")
        XCTAssertEqual(cookies, [StorageItem(key: "a", value: "1")])

        try await waitUntil("network log") { tab.network.entries.contains { $0.name == "d.json" && $0.status == 200 } }
    }

    func testIndexedDB() async throws {
        let tab = try await open("<p>db</p>")
        _ = try await evaluate("""
        await new Promise((done, fail) => {
          const r = indexedDB.open('db', 1);
          r.onupgradeneeded = () => r.result.createObjectStore('s');
          r.onerror = () => fail(r.error);
          r.onsuccess = () => { const t = r.result.transaction('s', 'readwrite'); t.objectStore('s').put({ n: 1 }, 'key'); t.oncomplete = () => { r.result.close(); done(); }; };
        });
        """, in: tab)
        let target: [String: Any] = ["name": "db", "store": "s"]
        try await tab.perform("recordPut(name, store, key, value)", target.merging(["key": "\"key\"", "value": "{\"n\":2}"]) { $1 })
        let records: [StorageItem] = try await tab.call("records(name, store)", target)
        XCTAssertEqual(records.count, 1)
        XCTAssertTrue(records[0].value.contains("2"))
        try await tab.perform("recordDelete(name, store, index)", target.merging(["index": 0]) { $1 })
        let left: [StorageItem] = try await tab.call("records(name, store)", target)
        XCTAssertTrue(left.isEmpty)
    }

    func testConsole() async throws {
        let tab = try await open("<script>console.log('hi %d', 5, {a: [1]}); setTimeout(() => { throw new Error('boom') });</script>")
        try await waitUntil("console") {
            tab.console.entries.contains { $0.text.contains("hi 5") && $0.text.contains("a: [ 1 ]") }
                && tab.console.entries.contains { $0.level == .error && $0.text.contains("boom") }
        }
        await tab.run("await Promise.resolve(6) * 7")
        XCTAssertEqual(tab.console.entries.last?.text, "42")
        await tab.run("nope()")
        XCTAssertEqual(tab.console.entries.last?.level, .error)
    }

    func testElements() async throws {
        let tab = try await open("<main id=m><b>one</b></main>")
        let model = ElementsModel(tab: tab)
        await model.reload()
        let main = try XCTUnwrap(model.rows.first { $0.node.name == "main" }?.node)
        await model.toggle(main)
        let bold = try XCTUnwrap(model.rows.first { $0.node.name == "b" }?.node)
        await model.change("setHTML(id, html)", ["id": bold.id, "html": "<i title=t>two</i>"])
        XCTAssertNil(model.error)
        let html = try await evaluate("return document.getElementById('m').innerHTML", in: tab)
        XCTAssertEqual(html, "<i title=\"t\">two</i>")
    }

    func testNetworkBlocking() async throws {
        let tab = try await open("<p>offline</p>")
        tab.setNetworkBlocked(true)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        try await waitUntil("reload") { !tab.isLoading }
        let outside = try await evaluate("try { await fetch('https://example.com/', { mode: 'no-cors' }); return 'reached' } catch (e) { return 'blocked' }", in: tab)
        XCTAssertEqual(outside, "blocked")
        let own = try await evaluate("return (await fetch('/index.html')).status", in: tab)
        XCTAssertEqual(own, "200")
    }

    func testNotificationPermissionIsPerSite() async throws {
        let tab = try await open("<p>n</p>")
        let before = try await evaluate("return Notification.permission", in: tab)
        XCTAssertEqual(before, "default")
        let origin = "site://\(tab.url!.host!)"
        NotificationService.shared.set("granted", for: origin)
        defer { NotificationService.shared.set(nil, for: origin) }
        tab.reload()
        try await Task.sleep(nanoseconds: 500_000_000)
        try await waitUntil("reload") { !tab.isLoading }
        let after = try await evaluate("return Notification.permission", in: tab)
        XCTAssertEqual(after, "granted")
    }

    func testAlertThatIsNeverAnsweredDoesNotCrash() async throws {
        let tab = try await open("<p>alert</p>")
        let view = try XCTUnwrap(tab.webView)
        view.evaluateJavaScript("setTimeout(() => { window.answer = String(confirm('Really?')) })", completionHandler: nil)
        try await waitUntil("alert") { Dialogs.topViewController is UIAlertController }
        // Taken off screen by something else, the way a closing sheet does it.
        Dialogs.topViewController?.presentingViewController?.dismiss(animated: false)
        try await waitForScript("window.answer === 'false'", in: tab)
    }

    func testPopupsOpenInNewTab() async throws {
        let tab = try await open("<p>opener</p>", files: ["two.html": "<title>Two</title>"])
        _ = try await evaluate("window.child = window.open('two.html'); return ''", in: tab)
        try await waitUntil("popup") { self.browser.tabs.count == 2 && self.browser.current?.title == "Two" }
        browser.select(tab)
        _ = try await evaluate("window.child.close()", in: tab)
        try await waitUntil("popup to close") { self.browser.tabs.count == 1 }
    }

    /// Opens, reloads, discards and closes pages while they are still loading.
    func testClosingPagesWhileLoading() async throws {
        let big = String(repeating: "x", count: 6_000_000)
        let page = folder.appendingPathComponent("busy.html")
        try Data("<img src=big.bin><script src=big.bin></script><script>for (let i = 0; i < 20; i++) fetch('big.bin?' + i)</script>".utf8).write(to: page)
        try Data(big.utf8).write(to: folder.appendingPathComponent("big.bin"))
        for round in 0..<30 {
            browser.open(file: page)
            let tab = try XCTUnwrap(browser.current)
            try await Task.sleep(nanoseconds: UInt64(round % 6) * 40_000_000)
            if round % 3 == 0 { tab.reload() }
            if round % 3 == 1 {
                tab.discard()
                tab.activate()
            }
            browser.close(tab)
        }
        XCTAssertTrue(browser.tabs.isEmpty)
    }

    func testViewModeIsRememberedPerFile() async throws {
        let tab = try await open("<p>mode</p>")
        XCTAssertEqual(tab.mode, .topBar)
        browser.setMode(.fullscreen, for: tab)
        browser.close(tab)
        browser.open(file: folder.appendingPathComponent("index.html"))
        XCTAssertEqual(browser.current?.mode, .fullscreen)
    }
}
