import SwiftUI
import WebKit

/// One browser tab. The web view is only created once the tab is shown, and may be dropped to save memory.
@MainActor
final class Tab: NSObject, ObservableObject, Identifiable {
    struct Saved: Codable {
        var url: URL?
        var title: String
        var mode: ViewMode
    }

    let id = UUID()
    let console = ConsoleLog()
    let network = NetworkLog()

    @Published private(set) var webView: WKWebView?
    @Published private(set) var title: String
    @Published private(set) var url: URL?
    @Published private(set) var progress = 0.0
    @Published private(set) var isLoading = false
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var snapshot: UIImage?
    @Published private(set) var loadError: String?
    @Published private(set) var networkBlocked: Bool
    @Published var desktopSite: Bool
    @Published var mode: ViewMode

    private var observations: [NSKeyValueObservation] = []
    private var interactionState: Any?
    private var lastTermination = Date.distantPast

    init(url: URL?, title: String = "New Tab", mode: ViewMode) {
        self.url = url
        self.title = title
        self.mode = mode
        let settings = AppSettings.shared
        desktopSite = settings.desktopSite
        networkBlocked = settings.blockNetworkForFiles && url?.scheme == SiteRegistry.scheme
    }

    var saved: Saved { Saved(url: url, title: title, mode: mode) }
    var isLocal: Bool { url?.scheme == SiteRegistry.scheme }
    var displayTitle: String { title.isEmpty ? address : title }

    var address: String {
        guard let url, url.absoluteString != "about:blank" else { return "" }
        return isLocal ? SiteRegistry.shared.displayPath(for: url) : url.absoluteString
    }

    // MARK: Lifecycle

    func activate() {
        guard webView == nil else { return }
        attach(WebViewFactory.make())
        if let state = interactionState {
            interactionState = nil
            Task {
                await applyNetworkRules()
                webView?.interactionState = state
            }
        } else if let url {
            load(url)
        }
    }

    func attach(_ view: WKWebView) {
        view.navigationDelegate = self
        view.uiDelegate = self
        observations = [
            view.observe(\.title) { [weak self] view, _ in MainActor.assumeIsolated { self?.titleChanged(view.title) } },
            view.observe(\.url) { [weak self] view, _ in MainActor.assumeIsolated { self?.urlChanged(view.url) } },
            view.observe(\.estimatedProgress) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.progress = view.estimatedProgress }
            },
            view.observe(\.isLoading) { [weak self] view, _ in MainActor.assumeIsolated { self?.isLoading = view.isLoading } },
            view.observe(\.canGoBack) { [weak self] view, _ in MainActor.assumeIsolated { self?.canGoBack = view.canGoBack } },
            view.observe(\.canGoForward) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.canGoForward = view.canGoForward }
            },
        ]
        let agent = AppSettings.shared.customUserAgent
        view.customUserAgent = agent.isEmpty ? nil : agent
        webView = view
    }

    private func titleChanged(_ value: String?) {
        if let value, !value.isEmpty { title = value }
    }

    private func urlChanged(_ value: URL?) {
        guard let value else { return }
        url = value
        BrowserModel.shared.scheduleSave()
    }

    /// Frees the web content process of a background tab. The page comes back when the tab is selected.
    func discard() {
        guard let webView else { return }
        interactionState = webView.interactionState
        close()
    }

    func close() {
        observations = []
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        isLoading = false
    }

    func takeSnapshot() async {
        guard let webView, webView.window != nil, webView.bounds.width > 0 else { return }
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = 220
        configuration.afterScreenUpdates = false
        snapshot = await webView.snapshotImage(configuration) ?? snapshot
    }

    // MARK: Navigation

    func load(_ target: URL) {
        activateIfNeeded(for: target)
        url = target
        loadError = nil
        Task {
            await applyNetworkRules()
            webView?.load(URLRequest(url: target))
        }
    }

    private func activateIfNeeded(for target: URL) {
        guard webView == nil else { return }
        interactionState = nil
        attach(WebViewFactory.make())
    }

    func reload() {
        loadError = nil
        guard let webView else { return activate() }
        if webView.url == nil, let url { load(url) } else { webView.reload() }
    }

    func setNetworkBlocked(_ blocked: Bool) {
        networkBlocked = blocked
        Task {
            await applyNetworkRules()
            reload()
        }
    }

    private func applyNetworkRules() async {
        guard let controller = webView?.configuration.userContentController else { return }
        guard networkBlocked else { return controller.removeAllContentRuleLists() }
        if let rules = await NetworkBlocker.ruleList() { controller.add(rules) }
    }

    // MARK: DevTools

    func receive(_ items: [[String: Any]]) {
        console.append(items.compactMap(ConsoleEntry.init(message:)))
        network.append(items.compactMap(NetworkEntry.init(message:)))
    }

    struct ScriptError: LocalizedError {
        var errorDescription: String?
    }

    /// Calls a function of devtools.js, for example `call("children(id)", ["id": 3])`.
    func call<T: Decodable>(_ expression: String, _ arguments: [String: Any] = [:], as type: T.Type = T.self) async throws -> T {
        guard let webView else { throw ScriptError(errorDescription: "The page is not loaded.") }
        let result: Any?
        do {
            result = try await webView.runAsync(
                "return JSON.stringify(await __dt.\(expression))", arguments, in: WebViewFactory.devToolsWorld)
        } catch {
            throw ScriptError(errorDescription: Self.message(of: error))
        }
        guard let json = result as? String else { throw ScriptError(errorDescription: "The page returned nothing.") }
        return try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    func perform(_ expression: String, _ arguments: [String: Any] = [:]) async throws {
        _ = try await call(expression, arguments, as: Bool.self)
    }

    /// Runs code typed into the console, in the page's own world.
    func run(_ code: String) async {
        console.append([ConsoleEntry(level: .input, text: code)])
        guard let webView else { return }
        do {
            let result = try await webView.runAsync("return await __hv.run(code)", ["code": code], in: .page)
            console.append([ConsoleEntry(level: .result, text: result as? String ?? "undefined")])
        } catch {
            console.append([ConsoleEntry(level: .error, text: Self.message(of: error))])
        }
    }

    static func message(of error: Error) -> String {
        let text = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? ""
        if text.contains("__dt") || text.contains("__hv") { return "DevTools are not available on this page." }
        (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
    }
}

// MARK: - Navigation delegate

extension Tab: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        preferences.allowsContentJavaScript = AppSettings.shared.javaScript
        preferences.preferredContentMode = desktopSite ? .desktop : .recommended
        if action.shouldPerformDownload { return (.download, preferences) }

        let scheme = action.request.url?.scheme?.lowercased() ?? ""
        if ["http", "https", "about", "blob", "data", "javascript", SiteRegistry.scheme].contains(scheme) {
            return (.allow, preferences)
        }
        // mailto:, tel:, App Store and other apps' links.
        if let url = action.request.url, UIApplication.shared.canOpenURL(url) || action.navigationType == .linkActivated {
            Task {
                if await Dialogs.confirm(title: "Open in another app?", message: url.absoluteString, action: "Open") {
                    await UIApplication.shared.open(url)
                }
            }
        }
        return (.cancel, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        return response.canShowMIMEType && !disposition.lowercased().hasPrefix("attachment") ? .allow : .download
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        DownloadManager.shared.track(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        DownloadManager.shared.track(download)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loadError = nil
        if !AppSettings.shared.preserveLog {
            console.clear()
            network.clear()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView.title?.isEmpty != false { title = url?.lastPathComponent ?? "" }
        if let url { BrowserModel.shared.recordVisit(url, title: displayTitle) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    private func failed(_ error: Error) {
        let error = error as NSError
        // Cancelled, turned into a download, or handed to the media player.
        if error.code == NSURLErrorCancelled || (error.domain == "WebKitErrorDomain" && [102, 204].contains(error.code)) { return }
        loadError = networkBlocked && !isLocal ? "The network is blocked for this tab." : error.localizedDescription
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        console.append([ConsoleEntry(level: .warn, text: "The page's process was stopped, usually for using too much memory.")])
        // Reloading a page that is simply too heavy would go on forever.
        let isRepeated = Date().timeIntervalSince(lastTermination) < 20
        lastTermination = Date()
        if isRepeated { loadError = "This page keeps using too much memory." } else { webView.reload() }
    }
}

// MARK: - UI delegate

extension Tab: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard AppSettings.shared.allowPopups || action.navigationType == .linkActivated else { return nil }
        return BrowserModel.shared.openPopup(configuration: configuration, url: action.request.url, from: self)
    }

    func webViewDidClose(_ webView: WKWebView) { BrowserModel.shared.close(self) }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        await Dialogs.alert(title: displayTitle, message: message)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await Dialogs.confirm(title: displayTitle, message: message)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        await Dialogs.prompt(title: displayTitle, message: prompt, text: defaultText ?? "")
    }
}
