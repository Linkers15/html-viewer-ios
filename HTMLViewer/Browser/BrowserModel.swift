import SwiftUI
import WebKit

struct PageLink: Codable, Identifiable, Hashable {
    var url: URL
    var title: String
    var date = Date()
    var id: String { url.absoluteString + "\(date.timeIntervalSince1970)" }
}

enum BrowserSheet: Identifiable {
    case menu, tabs, devTools, history, editor(EditorDocument)

    var id: String {
        switch self {
        case .menu: return "menu"
        case .tabs: return "tabs"
        case .devTools: return "devTools"
        case .history: return "history"
        case .editor(let document): return "editor-\(document.id)"
        }
    }
}

@MainActor
final class BrowserModel: ObservableObject {
    static let shared = BrowserModel()

    @Published private(set) var tabs: [Tab] = []
    @Published private(set) var selectedID: UUID?
    /// Whether the browser covers the library.
    @Published var isPresented = false
    @Published var sheet: BrowserSheet?
    @Published private(set) var history: [PageLink]
    @Published private(set) var bookmarks: [PageLink]

    private var closed: [Tab.Saved] = []
    private var saveScheduled = false
    private let settings = AppSettings.shared

    private struct Session: Codable {
        var tabs: [Tab.Saved] = []
        var selected = 0
    }

    init() {
        history = JSONFile.load("history.json", default: [])
        bookmarks = JSONFile.load("bookmarks.json", default: [])
        if settings.restoreTabs {
            let session = JSONFile.load("session.json", default: Session())
            tabs = session.tabs.map { Tab(url: $0.url, title: $0.title, mode: $0.mode) }
            if tabs.indices.contains(session.selected) { selectedID = tabs[session.selected].id }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { BrowserModel.shared.freeMemory() }
        }
    }

    var current: Tab? { tabs.first { $0.id == selectedID } }
    var canReopen: Bool { !closed.isEmpty }

    func tab(for webView: WKWebView) -> Tab? { tabs.first { $0.webView === webView } }

    // MARK: Opening

    /// Opens a library file, reusing the tab that already shows it.
    func open(file: URL, mode: ViewMode? = nil) {
        guard let url = SiteRegistry.shared.url(forFile: file) else { return }
        if let mode { settings.setViewMode(mode, for: url) }
        let mode = mode ?? settings.viewMode(for: url)
        if let tab = tabs.first(where: { $0.url == url }) {
            tab.mode = mode
            select(tab)
        } else {
            newTab(url: url, mode: mode)
        }
    }

    func newTab(url: URL? = nil, mode: ViewMode = .topBar) {
        let target = url ?? AddressParser.url(from: settings.homePage, engine: settings.searchEngine)
        let tab = Tab(url: target, title: target?.lastPathComponent ?? "New Tab", mode: mode)
        insert(tab)
        select(tab)
    }

    func openPopup(configuration: WKWebViewConfiguration, url: URL?, from opener: Tab) -> WKWebView {
        let tab = Tab(url: url, mode: opener.mode)
        let view = WebViewFactory.make(popup: configuration)
        tab.attach(view)
        if opener.networkBlocked {
            Task { if let rules = await NetworkBlocker.ruleList() { view.configuration.userContentController.add(rules) } }
        }
        insert(tab)
        select(tab)
        return view
    }

    private func insert(_ tab: Tab) {
        let index = tabs.firstIndex { $0.id == selectedID }.map { $0 + 1 } ?? tabs.count
        tabs.insert(tab, at: index)
    }

    func select(_ tab: Tab) {
        if let current, current !== tab { Task { await current.takeSnapshot() } }
        selectedID = tab.id
        tab.activate()
        isPresented = true
        if tab.mode == .fullscreen { showFullscreenHint() }
        scheduleSave()
    }

    func resume() {
        if let current { select(current) } else { newTab() }
    }

    func openFromNotification(url: URL?, id: String) {
        guard let url else { return }
        sheet = nil
        if let tab = tabs.first(where: { $0.url == url }) {
            select(tab)
            Task { _ = try? await tab.webView?.runAsync("__hv.clicked(id)", ["id": id], in: .page) }
        } else {
            newTab(url: url, mode: settings.viewMode(for: url))
        }
    }

    // MARK: Closing

    func close(_ tab: Tab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        if tab.url != nil { closed.append(tab.saved) }
        tab.close()
        tabs.remove(at: index)
        if selectedID == tab.id {
            selectedID = nil
            if tabs.isEmpty {
                isPresented = false
                sheet = nil
            } else {
                let next = tabs[min(index, tabs.count - 1)]
                if isPresented { select(next) } else { selectedID = next.id }
            }
        }
        scheduleSave()
    }

    /// Closes the file and returns to the library.
    func quitCurrent() {
        sheet = nil
        isPresented = false
        if let current { close(current) }
    }

    func closeAll() {
        for tab in tabs {
            if tab.url != nil { closed.append(tab.saved) }
            tab.close()
        }
        tabs = []
        selectedID = nil
        sheet = nil
        isPresented = false
        scheduleSave()
    }

    func reopenClosed() {
        guard let saved = closed.popLast() else { return }
        newTab(url: saved.url, mode: saved.mode)
    }

    private func freeMemory() {
        WebViewFactory.dropWarmView()
        for tab in tabs where tab.id != selectedID {
            tab.discard()
            tab.console.clear()
            tab.network.clear()
        }
    }

    // MARK: View mode

    func setMode(_ mode: ViewMode, for tab: Tab) {
        withAnimation(.easeInOut(duration: 0.2)) { tab.mode = mode }
        if let url = tab.url { settings.setViewMode(mode, for: url) }
        if mode == .fullscreen { showFullscreenHint() }
        // Status bar visibility is read from the model, not the tab.
        objectWillChange.send()
        scheduleSave()
    }

    private func showFullscreenHint() {
        guard settings.fullscreenHintCount < 3 else { return }
        settings.fullscreenHintCount += 1
        Toast.shared.show("Hold the top-right corner for options", seconds: 4)
    }

    // MARK: Keeping pages current

    /// Reloads every tab that shows the site this file belongs to.
    func fileChanged(_ file: URL) {
        guard let host = SiteRegistry.shared.url(forFile: file)?.host else { return }
        for tab in tabs where tab.webView != nil && tab.isLocal && tab.url?.host == host { tab.reload() }
    }

    /// Scripts carry settings and permissions, so they are replaced when either changes.
    func refreshScripts() {
        for tab in tabs { if let view = tab.webView { WebViewFactory.installScripts(in: view) } }
    }

    // MARK: History, bookmarks, session

    func recordVisit(_ url: URL, title: String) {
        guard settings.saveHistory, url.scheme != "about", history.first?.url != url else { return }
        history.insert(PageLink(url: url, title: title), at: 0)
        if history.count > 1000 { history.removeLast(history.count - 1000) }
        JSONFile.save(history, to: "history.json")
    }

    func clearHistory() {
        history = []
        JSONFile.save(history, to: "history.json")
    }

    func isBookmarked(_ url: URL?) -> Bool { bookmarks.contains { $0.url == url } }

    func toggleBookmark(_ url: URL, title: String) {
        if let index = bookmarks.firstIndex(where: { $0.url == url }) {
            bookmarks.remove(at: index)
        } else {
            bookmarks.insert(PageLink(url: url, title: title), at: 0)
        }
        JSONFile.save(bookmarks, to: "bookmarks.json")
    }

    func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            self.saveScheduled = false
            let selected = self.tabs.firstIndex { $0.id == self.selectedID } ?? 0
            JSONFile.save(Session(tabs: self.tabs.map(\.saved), selected: selected), to: "session.json")
        }
    }
}
