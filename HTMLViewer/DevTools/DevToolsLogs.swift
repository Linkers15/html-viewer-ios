import Foundation

struct ConsoleEntry: Identifiable {
    enum Level: String, CaseIterable { case log, info, warn, error, debug, input, result }

    let id = UUID()
    var level: Level
    var text: String
    var source = ""
    var date = Date()

    init(level: Level, text: String) {
        self.level = level
        self.text = text
    }

    init?(message: [String: Any]) {
        guard message["kind"] as? String == "log", let text = message["text"] as? String else { return nil }
        level = Level(rawValue: message["level"] as? String ?? "") ?? .log
        self.text = text
        source = message["source"] as? String ?? ""
        if let time = message["time"] as? Double { date = Date(timeIntervalSince1970: time / 1000) }
    }
}

struct NetworkEntry: Identifiable {
    let id = UUID()
    var type: String
    var url: String
    var method = "GET"
    var status = 0
    var duration = 0.0
    var size = 0
    var error = ""
    var requestHeaders: [String: String] = [:]
    var requestBody = ""
    var responseHeaders: [String: String] = [:]
    var responseBody = ""

    var failed: Bool { !error.isEmpty || status >= 400 }

    var name: String {
        guard let parsed = URL(string: url) else { return url }
        let last = parsed.lastPathComponent
        return last.isEmpty || last == "/" ? parsed.host ?? url : last
    }

    static func kind(ofMIME mime: String) -> String {
        for (needle, kind) in [("html", "document"), ("css", "stylesheet"), ("javascript", "script"), ("image", "image"),
                               ("font", "font"), ("json", "json"), ("video", "media"), ("audio", "media")]
        where mime.contains(needle) { return kind }
        return "other"
    }

    /// A command that repeats the request on a computer.
    var curl: String {
        func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        var parts = ["curl", quote(url)]
        if method != "GET" { parts += ["-X", method] }
        for (name, value) in requestHeaders.sorted(by: { $0.key < $1.key }) { parts += ["-H", quote("\(name): \(value)")] }
        if !requestBody.isEmpty { parts += ["--data-raw", quote(requestBody)] }
        return parts.joined(separator: " ")
    }
}

extension NetworkEntry {
    init?(message: [String: Any]) {
        guard message["kind"] as? String == "net", let url = message["url"] as? String else { return nil }
        self.init(type: message["type"] as? String ?? "other", url: url, method: message["method"] as? String ?? "GET",
                  status: message["status"] as? Int ?? 0, duration: message["duration"] as? Double ?? 0,
                  size: message["size"] as? Int ?? 0, error: message["error"] as? String ?? "",
                  requestHeaders: message["requestHeaders"] as? [String: String] ?? [:],
                  requestBody: message["requestBody"] as? String ?? "",
                  responseHeaders: message["responseHeaders"] as? [String: String] ?? [:],
                  responseBody: message["responseBody"] as? String ?? "")
    }
}

extension Array {
    /// Drops the oldest entries until both limits hold. Counting alone is not enough: a page that polls a large
    /// response could otherwise use hundreds of megabytes and get the app killed.
    mutating func trim(count limit: Int, bytes budget: Int, size: (Element) -> Int) {
        var total = 0
        var keep = 0
        for entry in reversed() {
            total += size(entry)
            if keep >= limit || (total > budget && keep > 0) { break }
            keep += 1
        }
        removeFirst(count - keep)
    }
}

/// Logs are separate from Tab so that a chatty page only redraws the open DevTools panel.
@MainActor
final class ConsoleLog: ObservableObject {
    @Published private(set) var entries: [ConsoleEntry] = []

    func append(_ new: [ConsoleEntry]) {
        guard !new.isEmpty else { return }
        entries.append(contentsOf: new)
        entries.trim(count: 2000, bytes: 4_000_000) { $0.text.utf8.count }
    }

    func clear() { entries = [] }
}

@MainActor
final class NetworkLog: ObservableObject {
    @Published private(set) var entries: [NetworkEntry] = []

    func append(_ new: [NetworkEntry]) {
        guard !new.isEmpty else { return }
        entries.append(contentsOf: new)
        entries.trim(count: 1000, bytes: 12_000_000) { $0.responseBody.utf8.count + $0.requestBody.utf8.count }
    }

    func clear() { entries = [] }
}
