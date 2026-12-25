import WebKit

/// Builds configured web views, and keeps one warmed up so that opening a file does not wait for a process launch.
@MainActor
enum WebViewFactory {
    static let devToolsWorld = WKContentWorld.world(name: "devtools")

    private static var warm: WKWebView?
    private static let bridgeSource = asset("bridge", "js")
    private static let devToolsSource = asset("devtools", "js")

    static func asset(_ name: String, _ ext: String) -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "WebAssets"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            assertionFailure("Missing \(name).\(ext)")
            return ""
        }
        return text
    }

    static func make() -> WKWebView {
        let view = warm ?? build(configuration())
        warm = nil
        installScripts(in: view)
        prewarm(after: 1)
        return view
    }

    static func make(popup configuration: WKWebViewConfiguration) -> WKWebView {
        // Popups inherit the opener's controller, which would mix up their scripts and content rules.
        configuration.userContentController = contentController()
        let view = build(configuration)
        installScripts(in: view)
        return view
    }

    static func prewarm(after seconds: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            guard warm == nil else { return }
            let view = build(configuration())
            // Any script starts the web content process without adding a history entry.
            view.evaluateJavaScript("0", completionHandler: nil)
            warm = view
        }
    }

    static func dropWarmView() { warm = nil }

    static func installScripts(in view: WKWebView) {
        let settings = AppSettings.shared
        let config: [String: Any] = [
            "capture": settings.captureDevTools,
            "bypassCORS": settings.bypassCORS,
            "permissions": NotificationService.shared.permissions,
        ]
        let json = (try? JSONSerialization.data(withJSONObject: config)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        let controller = view.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(
            source: bridgeSource.replacingOccurrences(of: "/*HV_CONFIG*/{}", with: json),
            injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        controller.addUserScript(WKUserScript(
            source: devToolsSource, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: devToolsWorld))
    }

    private static func contentController() -> WKUserContentController {
        let controller = WKUserContentController()
        controller.addScriptMessageHandler(PageBridge.shared, contentWorld: .page, name: "hv")
        return controller
    }

    private static func configuration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(SiteSchemeHandler.shared, forURLScheme: SiteRegistry.scheme)
        configuration.userContentController = contentController()
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        return configuration
    }

    private static func build(_ configuration: WKWebViewConfiguration) -> WKWebView {
        let view = WKWebView(frame: UIScreen.main.bounds, configuration: configuration)
        view.allowsBackForwardNavigationGestures = true
        view.isFindInteractionEnabled = true
        view.isInspectable = true
        return view
    }
}

/// Compiled content rules used to cut pages off from the network.
@MainActor
enum NetworkBlocker {
    private static var cached: WKContentRuleList?

    static func ruleList() async -> WKContentRuleList? {
        if let cached { return cached }
        let rules = ["^https?://", "^wss?://"].map { filter in
            ["trigger": ["url-filter": filter], "action": ["type": "block"]]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rules) else { return nil }
        cached = try? await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "block-network", encodedContentRuleList: String(decoding: data, as: UTF8.self))
        return cached
    }
}
