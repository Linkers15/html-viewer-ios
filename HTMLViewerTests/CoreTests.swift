import XCTest
@testable import HTMLViewer

final class CoreTests: XCTestCase {
    private var folder: URL!
    private var root: URL!
    private var registry: SiteRegistry!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        root = folder.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        registry = SiteRegistry(root: root, store: folder.appendingPathComponent("sites.json"))
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    @discardableResult
    private func write(_ path: String, _ text: String = "x") throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    // MARK: Sites

    func testFolderBecomesSiteRoot() throws {
        let page = try write("My Site/pages/a #1.html")
        let url = try XCTUnwrap(registry.url(forFile: page))
        XCTAssertEqual(url.path(percentEncoded: false), "/pages/a #1.html")
        XCTAssertEqual(registry.file(for: url)?.lastPathComponent, "a #1.html")
        XCTAssertEqual(registry.displayPath(for: url), "My Site/pages/a #1.html")
        // Ids survive a restart, or stored data would be lost.
        let again = SiteRegistry(root: root, store: folder.appendingPathComponent("sites.json"))
        XCTAssertEqual(again.url(forFile: page), url)
    }

    func testSitesAreSeparateOrigins() throws {
        let a = try write("a/index.html"), b = try write("b/index.html"), c = try write("c.html"), d = try write("d.html")
        let hosts = [a, b, c, d].compactMap { registry.url(forFile: $0)?.host }
        XCTAssertEqual(Set(hosts).count, 4)
    }

    func testCannotLeaveSite() throws {
        try write("secret.txt")
        try write("other/secret.txt")
        let page = try XCTUnwrap(registry.url(forFile: write("site/index.html")))
        let loose = try XCTUnwrap(registry.url(forFile: write("loose.html")))
        let host = try XCTUnwrap(page.host)
        XCTAssertNil(registry.file(for: URL(string: "site://\(host)/%2e%2e/secret.txt")!))
        XCTAssertNil(registry.file(for: URL(string: "site://\(host)/..%2Fsecret.txt")!))
        XCTAssertNil(registry.file(for: URL(string: "site://\(loose.host!)/other/secret.txt")!))
        XCTAssertNil(registry.file(for: URL(string: "site://unknown/index.html")!))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("site/link"), withDestinationURL: root.appendingPathComponent("other"))
        XCTAssertNil(registry.file(for: URL(string: "site://\(host)/link/secret.txt")!))
    }

    func testRenameKeepsOrigin() throws {
        let page = try write("old/index.html")
        let host = registry.url(forFile: page)?.host
        try FileManager.default.moveItem(at: root.appendingPathComponent("old"), to: root.appendingPathComponent("new"))
        registry.moved(from: "old", to: "new")
        XCTAssertEqual(registry.url(forFile: root.appendingPathComponent("new/index.html"))?.host, host)
    }

    func testNestedSiteRoot() throws {
        let page = try write("projects/one/index.html")
        registry.makeSiteRoot(page.deletingLastPathComponent())
        XCTAssertEqual(registry.url(forFile: page)?.path, "/index.html")
    }

    // MARK: Responses

    private func respond(_ url: URL, page: Bool = false, range: String? = nil) -> SiteResponder.Response {
        var request = URLRequest(url: url)
        if page { request.mainDocumentURL = url }
        if let range { request.setValue(range, forHTTPHeaderField: "Range") }
        return SiteResponder(registry: registry).respond(to: request)
    }

    func testResponses() throws {
        let index = try write("site/index.html", "home")
        let script = try write("site/app.js", "0123456789")
        let base = try XCTUnwrap(registry.url(forFile: index))
        let home = URL(string: "/", relativeTo: base)!.absoluteURL
        XCTAssertEqual(String(decoding: respond(home).body, as: UTF8.self), "home")

        let js = respond(registry.url(forFile: script)!)
        XCTAssertEqual(js.headers["Content-Type"], "text/javascript; charset=utf-8")
        let part = respond(registry.url(forFile: script)!, range: "bytes=2-4")
        XCTAssertEqual(part.status, 206)
        XCTAssertEqual(part.headers["Content-Range"], "bytes 2-4/10")
        XCTAssertEqual(String(decoding: part.body, as: UTF8.self), "234")

        let route = URL(string: "/users/4", relativeTo: base)!.absoluteURL
        XCTAssertEqual(respond(route, page: true).status, 200)
        XCTAssertEqual(respond(route).status, 404)
        XCTAssertEqual(respond(URL(string: "/missing.png", relativeTo: base)!.absoluteURL).status, 404)
    }

    func testByteRanges() {
        XCTAssertEqual(SiteResponder.byteRange("bytes=0-", length: 10), 0..<10)
        XCTAssertEqual(SiteResponder.byteRange("bytes=-3", length: 10), 7..<10)
        XCTAssertEqual(SiteResponder.byteRange("bytes=5-99", length: 10), 5..<10)
        XCTAssertNil(SiteResponder.byteRange("bytes=10-", length: 10))
        XCTAssertNil(SiteResponder.byteRange("bytes=4-2", length: 10))
    }

    @MainActor
    func testLogsStayWithinMemoryBudget() {
        let log = NetworkLog()
        let body = String(repeating: "x", count: 200_000)
        for _ in 0..<200 { log.append([NetworkEntry(type: "fetch", url: "https://a.b/", responseBody: body)]) }
        XCTAssertEqual(log.entries.count, 60)
        let console = ConsoleLog()
        console.append((0..<5000).map { ConsoleEntry(level: .log, text: "\($0)") })
        XCTAssertEqual(console.entries.count, 2000)
        XCTAssertEqual(console.entries.last?.text, "4999")
    }

    func testCrashReportIsSaved() throws {
        CrashReporter.save("details", kind: "test")
        let report = try XCTUnwrap(CrashReporter.reports().first { $0.lastPathComponent.hasPrefix("test-") })
        XCTAssertTrue(try String(contentsOf: report, encoding: .utf8).contains("details"))
        try FileManager.default.removeItem(at: report)
    }

    // MARK: ZIP

    func testZipRoundTrip() throws {
        let big = String(repeating: "Hello, archive! ", count: 60_000)
        try write("web/index.html", "<h1>ö</h1>")
        try write("web/assets/big.js", big)
        try write("web/empty.txt", "")
        let archive = folder.appendingPathComponent("web.zip")
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: root.appendingPathComponent("web"), options: .forUploading, error: &error) {
            try? FileManager.default.copyItem(at: $0, to: archive)
        }
        XCTAssertNil(error)
        let target = folder.appendingPathComponent("out")
        try ZipArchive.extract(archive, to: target)
        // The single "web" folder is unwrapped.
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("index.html"), encoding: .utf8), "<h1>ö</h1>")
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("assets/big.js"), encoding: .utf8), big)
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent("empty.txt").path))
    }

    func testZipRejectsGarbage() throws {
        let file = try write("fake.zip", String(repeating: "no", count: 100))
        XCTAssertThrowsError(try ZipArchive.extract(file, to: folder.appendingPathComponent("out")))
    }

    // MARK: Address bar

    func testAddresses() {
        func parse(_ text: String) -> String? { AddressParser.url(from: text, engine: .duckDuckGo)?.absoluteString }
        XCTAssertEqual(parse("example.com/a?b=1"), "https://example.com/a?b=1")
        XCTAssertEqual(parse("localhost:3000"), "http://localhost:3000")
        XCTAssertEqual(parse("192.168.1.5:8080/x"), "http://192.168.1.5:8080/x")
        XCTAssertEqual(parse("http://a.b"), "http://a.b")
        XCTAssertEqual(parse("what is 3.14"), "https://duckduckgo.com/?q=what%20is%203.14")
        XCTAssertEqual(parse("a&b"), "https://duckduckgo.com/?q=a%26b")
        XCTAssertNil(parse("  "))
    }

    // MARK: Highlighting

    func testHighlighting() {
        let source = "<p class=\"a\">if</p><script>const r = /\"/; // note\n</script><style>b{color:#fff}</style>"
        let tokens = SyntaxHighlighter.tokens(in: source, language: .html)
        func kinds(_ text: String) -> [SyntaxHighlighter.Kind] {
            tokens.filter { (source as NSString).substring(with: $0.range) == text }.map(\.kind)
        }
        XCTAssertEqual(kinds("class"), [.attribute])
        XCTAssertEqual(kinds("\"a\""), [.string])
        XCTAssertEqual(kinds("const"), [.keyword])
        XCTAssertEqual(kinds("/\"/"), [.string])
        XCTAssertEqual(kinds("// note"), [.comment])
        XCTAssertEqual(kinds("color"), [.property])
        XCTAssertEqual(kinds("if"), [])
        let end = (source as NSString).length
        XCTAssertTrue(tokens.allSatisfy { NSMaxRange($0.range) <= end })
    }

    func testHighlighterSurvivesBrokenInput() {
        for source in ["<", "<!--", "<script>", "<a b=\"", "'\\", "/*", "/[", "@", "<style>{", "`\\"] {
            for language in [CodeLanguage.html, .css, .javascript, .json] {
                let end = source.utf16.count
                XCTAssertTrue(SyntaxHighlighter.tokens(in: source, language: language).allSatisfy { NSMaxRange($0.range) <= end }, source)
            }
        }
    }

    func testHighlightingSpeed() {
        let source = String(repeating: "<div class=\"row\"><script>const a = 1 + 'b';</script></div>\n", count: 8_000)
        measure { _ = SyntaxHighlighter.tokens(in: source, language: .html) }
    }
}
