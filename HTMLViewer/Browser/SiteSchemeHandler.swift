@preconcurrency import WebKit

/// Serves library files to WebKit. Reading happens off the main thread; WebKit callbacks stay on it.
@MainActor
final class SiteSchemeHandler: NSObject, WKURLSchemeHandler {
    static let shared = SiteSchemeHandler()

    private let queue = DispatchQueue(label: "site-files", qos: .userInitiated, attributes: .concurrent)
    private let responder = SiteResponder(registry: .shared)
    private var active: Set<ObjectIdentifier> = []
    private static let chunkSize = 2_000_000

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        // Only touched on the main thread; the queue merely carries it along.
        nonisolated(unsafe) let task = task
        let id = ObjectIdentifier(task)
        let request = task.request
        let started = Date()
        let responder = responder
        active.insert(id)
        queue.async { [weak webView] in
            let response = responder.respond(to: request)
            DispatchQueue.main.async {
                self.deliver(response, to: task, id: id, request: request)
                if let webView { self.record(response, request: request, started: started, in: webView) }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        active.remove(ObjectIdentifier(task))
    }

    // Calling a task after WebKit stopped it raises an exception, hence the `active` checks.
    private func deliver(_ response: SiteResponder.Response, to task: WKURLSchemeTask, id: ObjectIdentifier, request: URLRequest) {
        guard active.contains(id), let url = request.url,
              let head = HTTPURLResponse(url: url, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: response.headers)
        else { return }
        task.didReceive(head)
        send(response.body, from: 0, to: task, id: id)
    }

    private func send(_ body: Data, from offset: Int, to task: WKURLSchemeTask, id: ObjectIdentifier) {
        guard active.contains(id) else { return }
        let end = min(offset + Self.chunkSize, body.count)
        if end > offset {
            task.didReceive(body.subdata(in: body.startIndex + offset ..< body.startIndex + end))
        }
        if end < body.count {
            DispatchQueue.main.async { self.send(body, from: end, to: task, id: id) }
        } else {
            active.remove(id)
            task.didFinish()
        }
    }

    private func record(_ response: SiteResponder.Response, request: URLRequest, started: Date, in webView: WKWebView) {
        guard AppSettings.shared.captureDevTools, let tab = BrowserModel.shared.tab(for: webView) else { return }
        let type = response.headers["Content-Type"] ?? ""
        let isText = ["text", "json", "xml", "javascript"].contains { type.contains($0) }
        tab.network.append([NetworkEntry(
            type: request.mainDocumentURL == request.url ? "document" : NetworkEntry.kind(ofMIME: type),
            url: request.url?.absoluteString ?? "", method: request.httpMethod ?? "GET", status: response.status,
            duration: Date().timeIntervalSince(started) * 1000, size: response.body.count,
            requestHeaders: request.allHTTPHeaderFields ?? [:], responseHeaders: response.headers,
            responseBody: isText ? String(decoding: response.body.prefix(200_000), as: UTF8.self) : "")])
    }
}
