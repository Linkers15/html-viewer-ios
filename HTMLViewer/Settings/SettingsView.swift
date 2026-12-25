import SwiftUI
import WebKit

struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Open files in", selection: $settings.defaultViewMode) {
                        ForEach(ViewMode.allCases) { Text($0.label).tag($0) }
                    }
                    Stepper("Corner hold: \(settings.cornerHoldSeconds.formatted()) s", value: $settings.cornerHoldSeconds, in: 1...5, step: 0.5)
                    Picker("Appearance", selection: $settings.theme) { ForEach(AppTheme.allCases) { Text($0.rawValue).tag($0) } }
                } header: { Text("Viewing") } footer: {
                    Text("In fullscreen, hold the top-right corner of the screen to open the menu. Each file remembers the mode you last used for it.")
                }
                Section("Browser") {
                    Picker("Search with", selection: $settings.searchEngine) { ForEach(SearchEngine.allCases) { Text($0.rawValue).tag($0) } }
                    TextField("New tab address (optional)", text: $settings.homePage)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Toggle("Restore tabs on launch", isOn: $settings.restoreTabs)
                    Toggle("Keep history", isOn: $settings.saveHistory)
                    Toggle("JavaScript", isOn: $settings.javaScript)
                    Toggle("Allow pages to open tabs", isOn: $settings.allowPopups)
                    Toggle("Request desktop sites", isOn: $settings.desktopSite)
                    TextField("Custom user agent (optional)", text: $settings.customUserAgent)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Section {
                    Toggle("Block network for files", isOn: $settings.blockNetworkForFiles)
                    Toggle("Let files call any web API", isOn: $settings.bypassCORS)
                } header: { Text("Network access") } footer: {
                    Text("Blocking applies to newly opened files; use the page menu to change an open one. The second option sends fetch() requests from your files through the app, which skips cross-origin (CORS) checks. Turn it on only for files you trust.")
                }
                Section {
                    Toggle("Record console and network", isOn: $settings.captureDevTools)
                    Toggle("Keep logs between pages", isOn: $settings.preserveLog)
                    Stepper("Editor text size: \(Int(settings.editorFontSize))", value: $settings.editorFontSize, in: 8...28)
                    Picker("Editor indent", selection: $settings.editorTabWidth) {
                        Text("2 spaces").tag(2)
                        Text("4 spaces").tag(4)
                    }
                } header: { Text("Developer") } footer: { Text("Recording changes apply the next time a page loads.") }
                Section("Privacy") {
                    NavigationLink("Notifications") { NotificationSettings() }
                    NavigationLink("Website Data") { WebsiteDataView() }
                    NavigationLink("Crash Reports") { CrashReportList() }
                }
            }
            .navigationTitle("Settings")
        }
        .onChange(of: settings.captureDevTools) { _ in BrowserModel.shared.refreshScripts() }
        .onChange(of: settings.bypassCORS) { _ in BrowserModel.shared.refreshScripts() }
    }
}

private struct NotificationSettings: View {
    @ObservedObject private var service = NotificationService.shared

    var body: some View {
        List {
            Section {
                if service.permissions.isEmpty { Text("No page has asked yet.").foregroundStyle(.secondary) }
                ForEach(service.permissions.sorted { $0.key < $1.key }, id: \.key) { origin, permission in
                    Toggle(service.displayName(for: origin), isOn: Binding(
                        get: { permission == "granted" }, set: { service.set($0 ? "granted" : "denied", for: origin) }))
                        .swipeActions { Button("Forget", role: .destructive) { service.set(nil, for: origin) } }
                }
            } footer: { Text("Changes apply the next time a page loads.") }
            Button("Open iOS Notification Settings") {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
            }
        }
        .navigationTitle("Notifications")
    }
}

private struct CrashReportList: View {
    @State private var reports: [URL] = []

    var body: some View {
        List {
            Section {
                if reports.isEmpty { Text("No crashes recorded.").foregroundStyle(.secondary) }
                ForEach(reports, id: \.self) { url in
                    Button(url.lastPathComponent) { Dialogs.share([url]) }
                        .swipeActions {
                            Button("Delete", role: .destructive) {
                                try? FileManager.default.removeItem(at: url)
                                reports = CrashReporter.reports()
                            }
                        }
                }
            } footer: { Text("Tap a report to share it. Reports stay on this device; some only appear after the app is opened again.") }
        }
        .navigationTitle("Crash Reports")
        .onAppear { reports = CrashReporter.reports() }
    }
}

private struct WebsiteDataView: View {
    @State private var records: [WKWebsiteDataRecord] = []
    @State private var isLoaded = false

    private var store: WKWebsiteDataStore { .default() }

    var body: some View {
        List {
            if isLoaded, records.isEmpty { Text("No website data.").foregroundStyle(.secondary) }
            ForEach(records, id: \.displayName) { record in
                VStack(alignment: .leading) {
                    Text(SiteRegistry.shared.siteName(forHost: record.displayName) ?? record.displayName)
                    Text(record.dataTypes.map(Self.name).sorted().joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                }
                .swipeActions { Button("Delete", role: .destructive) { Task { await remove([record]) } } }
            }
            if !records.isEmpty {
                Button("Delete All Website Data", role: .destructive) {
                    Task {
                        if await Dialogs.confirm(title: "Delete all website data?", message: "This signs you out of websites and clears what your files have stored.",
                                                 action: "Delete", destructive: true) { await remove(records) }
                    }
                }
            }
        }
        .navigationTitle("Website Data")
        .task { await load() }
    }

    private func load() async {
        records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
            .sorted { $0.displayName < $1.displayName }
        isLoaded = true
    }

    private func remove(_ items: [WKWebsiteDataRecord]) async {
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: items)
        await load()
    }

    private static func name(_ type: String) -> String {
        switch type {
        case WKWebsiteDataTypeCookies: return "Cookies"
        case WKWebsiteDataTypeLocalStorage: return "Local storage"
        case WKWebsiteDataTypeSessionStorage: return "Session storage"
        case WKWebsiteDataTypeIndexedDBDatabases: return "IndexedDB"
        case WKWebsiteDataTypeServiceWorkerRegistrations: return "Service workers"
        default: return "Cache"
        }
    }
}
