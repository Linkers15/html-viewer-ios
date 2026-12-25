import SwiftUI

enum ViewMode: String, Codable, CaseIterable, Identifiable {
    case topBar, fullscreen
    var id: String { rawValue }
    var label: String { self == .topBar ? "Top bar" : "Fullscreen" }
    var icon: String { self == .topBar ? "menubar.rectangle" : "arrow.up.left.and.arrow.down.right" }
}

enum AppTheme: String, CaseIterable, Identifiable {
    case system = "System", light = "Light", dark = "Dark"
    var id: String { rawValue }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @AppStorage("defaultViewMode") var defaultViewMode = ViewMode.topBar
    @AppStorage("cornerHoldSeconds") var cornerHoldSeconds = 2.0
    @AppStorage("theme") var theme = AppTheme.system
    @AppStorage("searchEngine") var searchEngine = SearchEngine.duckDuckGo
    @AppStorage("homePage") var homePage = ""
    @AppStorage("restoreTabs") var restoreTabs = true
    @AppStorage("saveHistory") var saveHistory = true

    @AppStorage("javaScript") var javaScript = true
    @AppStorage("allowPopups") var allowPopups = true
    @AppStorage("desktopSite") var desktopSite = false
    @AppStorage("customUserAgent") var customUserAgent = ""
    @AppStorage("blockNetworkForFiles") var blockNetworkForFiles = false
    @AppStorage("bypassCORS") var bypassCORS = false
    @AppStorage("captureDevTools") var captureDevTools = true
    @AppStorage("preserveLog") var preserveLog = false

    @AppStorage("editorFontSize") var editorFontSize = 13.0
    @AppStorage("editorTabWidth") var editorTabWidth = 2

    @AppStorage("fullscreenHintShown") var fullscreenHintCount = 0

    // MARK: Per-file view mode

    private let modesKey = "viewModesByFile"

    private func key(for url: URL) -> String? {
        guard url.scheme == SiteRegistry.scheme, let host = url.host else { return nil }
        return host + url.path(percentEncoded: true)
    }

    func viewMode(for url: URL) -> ViewMode {
        guard let key = key(for: url),
              let saved = (UserDefaults.standard.dictionary(forKey: modesKey) as? [String: String])?[key]
        else { return defaultViewMode }
        return ViewMode(rawValue: saved) ?? defaultViewMode
    }

    func setViewMode(_ mode: ViewMode, for url: URL) {
        guard let key = key(for: url) else { return }
        var modes = UserDefaults.standard.dictionary(forKey: modesKey) as? [String: String] ?? [:]
        modes[key] = mode.rawValue
        UserDefaults.standard.set(modes, forKey: modesKey)
    }
}
