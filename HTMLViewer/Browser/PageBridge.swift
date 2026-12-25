import WebKit

/// Answers messages from bridge.js. Pages are untrusted: every request is checked here, not in the script.
@MainActor
final class PageBridge: NSObject, WKScriptMessageHandlerWithReply {
    static let shared = PageBridge()

    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String,
              let webView = message.webView, let tab = BrowserModel.shared.tab(for: webView) else {
            return (nil, "Unknown message")
        }
        let frameOrigin = message.frameInfo.securityOrigin
        let origin = Self.string(for: frameOrigin)

        switch type {
        case "batch":
            tab.receive(body["items"] as? [[String: Any]] ?? [])
            return (nil, nil)
        case "notification.request":
            return (await NotificationService.shared.requestPermission(for: origin), nil)
        case "notification.show":
            guard NotificationService.shared.permissions[origin] == "granted" else { return (nil, "Permission denied") }
            let error = await NotificationService.shared.show(
                id: body["id"] as? String ?? UUID().uuidString, title: body["title"] as? String ?? "",
                body: body["body"] as? String ?? "", silent: body["silent"] as? Bool ?? false,
                delay: body["delay"] as? Double ?? 0, origin: origin, page: tab.url)
            return (nil, error)
        case "notification.close":
            NotificationService.shared.close(id: body["id"] as? String ?? "", origin: origin)
            return (nil, nil)
        case "fetch":
            guard AppSettings.shared.bypassCORS, frameOrigin.protocol == SiteRegistry.scheme else {
                return (nil, "Cross-origin requests through the app are turned off")
            }
            guard !tab.networkBlocked else { return (nil, "The network is blocked for this tab") }
            return await fetch(body)
        default:
            return (nil, "Unknown message")
        }
    }

    static func string(for origin: WKSecurityOrigin) -> String {
        "\(origin.protocol)://\(origin.host)" + (origin.port == 0 ? "" : ":\(origin.port)")
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }()

    private func fetch(_ body: [String: Any]) async -> (Any?, String?) {
        guard let url = (body["url"] as? String).flatMap(URL.init(string:)), ["http", "https"].contains(url.scheme) else {
            return (nil, "Unsupported URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = body["method"] as? String ?? "GET"
        for (name, value) in body["headers"] as? [String: String] ?? [:] { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = (body["body"] as? String).flatMap { Data(base64Encoded: $0) }
        do {
            let (data, response) = try await Self.session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return (nil, "No response") }
            var headers: [String: String] = [:]
            for (name, value) in http.allHeaderFields {
                // The body is already decoded, so these would mislead the page.
                guard let name = name as? String, !["content-encoding", "content-length"].contains(name.lowercased()) else { continue }
                headers[name] = "\(value)"
            }
            return (["status": http.statusCode, "headers": headers, "url": http.url?.absoluteString ?? url.absoluteString,
                     "body": data.base64EncodedString()], nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }
}
