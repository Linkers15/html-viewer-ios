import SwiftUI
import WebKit

/// Every action for the open page. Reached from the top bar, or by holding the corner in fullscreen.
struct PageMenu: View {
    @ObservedObject var browser: BrowserModel
    @ObservedObject var tab: Tab
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        quick("Back", "chevron.backward") { tab.webView?.goBack() }.disabled(!tab.canGoBack)
                        quick("Forward", "chevron.forward") { tab.webView?.goForward() }.disabled(!tab.canGoForward)
                        quick("Reload", "arrow.clockwise") { tab.reload() }
                        quick("Tabs", "square.on.square") { browser.sheet = .tabs }
                    }
                    .buttonStyle(.borderless)
                }
                Section {
                    if tab.mode == .fullscreen {
                        row("Show Top Bar", "menubar.rectangle") { finish { browser.setMode(.topBar, for: tab) } }
                    } else {
                        row("Fullscreen", "arrow.up.left.and.arrow.down.right") { finish { browser.setMode(.fullscreen, for: tab) } }
                    }
                    Button(role: .destructive) { browser.quitCurrent() } label: {
                        Label(tab.isLocal ? "Quit File" : "Close Page", systemImage: "xmark.square")
                    }
                }
                Section("Developer") {
                    row("DevTools", "hammer") { browser.sheet = .devTools }
                    row("Edit Source", "chevron.left.forwardslash.chevron.right", action: editSource)
                    Toggle(isOn: Binding(get: { tab.networkBlocked }, set: tab.setNetworkBlocked)) {
                        Label("Block Network", systemImage: "wifi.slash")
                    }
                }
                Section("Page") {
                    row("Find in Page", "magnifyingglass") {
                        finish { tab.webView?.findInteraction?.presentFindNavigator(showingReplace: false) }
                    }
                    if let url = tab.url {
                        let marked = browser.isBookmarked(url)
                        row(marked ? "Remove Bookmark" : "Add Bookmark", marked ? "bookmark.slash" : "bookmark") {
                            browser.toggleBookmark(url, title: tab.displayTitle)
                        }
                    }
                    Toggle(isOn: Binding(get: { tab.desktopSite }, set: { tab.desktopSite = $0; tab.reload() })) {
                        Label("Desktop Site", systemImage: "desktopcomputer")
                    }
                    zoom
                    row("Bookmarks and History", "clock") { browser.sheet = .history }
                }
                Section("Export") {
                    row("Share", "square.and.arrow.up", action: share)
                    row("Save as PDF", "doc.richtext") { Task { await sharePDF() } }
                    row("Save Screenshot", "camera") { Task { await shareScreenshot() } }
                    row("Print", "printer", action: printPage)
                    if !tab.isLocal { row("Save Page to Library", "square.and.arrow.down") { Task { await savePage() } } }
                }
            }
            .navigationTitle(tab.displayTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: icon) }.tint(.primary)
    }

    private func quick(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title3).frame(maxWidth: .infinity, minHeight: 32)
        }
        .accessibilityLabel(title)
    }

    private var zoom: some View {
        let level = tab.webView?.pageZoom ?? 1
        return Stepper {
            Label("Zoom \(Int((level * 100).rounded()))%", systemImage: "textformat.size")
        } onIncrement: {
            tab.webView?.pageZoom = min(3, level + 0.1)
            tab.objectWillChange.send()
        } onDecrement: {
            tab.webView?.pageZoom = max(0.5, level - 0.1)
            tab.objectWillChange.send()
        }
    }

    /// Some actions need the page visible, so they run once the sheet is gone.
    private func finish(_ action: @escaping () -> Void) {
        browser.sheet = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: action)
    }

    private var localFile: URL? { tab.url.flatMap { SiteResponder(registry: .shared).documentFile(for: $0) } }

    private var fileName: String {
        let name = tab.displayTitle.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: " ")
        return name.isEmpty ? "Page" : String(name.prefix(80))
    }

    private func editSource() {
        if let localFile { browser.sheet = .editor(.file(localFile)) } else { browser.sheet = .editor(.page(tab)) }
    }

    private func share() {
        if let localFile { Dialogs.share([localFile]) } else if let url = tab.url { Dialogs.share([url]) }
    }

    private func sharePDF() async {
        guard let webView = tab.webView, let data = try? await webView.pdfData() else { return Toast.shared.show("Could not create the PDF") }
        shareData(data, "\(fileName).pdf")
    }

    private func shareScreenshot() async {
        guard let webView = tab.webView, let image = try? await webView.takeSnapshot(configuration: nil), let data = image.pngData()
        else { return Toast.shared.show("Could not take a screenshot") }
        shareData(data, "\(fileName).png")
    }

    private func shareData(_ data: Data, _ name: String) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        if (try? data.write(to: url)) != nil { Dialogs.share([url]) }
    }

    private func printPage() {
        guard let webView = tab.webView else { return }
        let controller = UIPrintInteractionController.shared
        controller.printFormatter = webView.viewPrintFormatter()
        controller.present(animated: true)
    }

    private func savePage() async {
        guard let html = try? await tab.call("source()", as: String.self) else { return }
        let url = LibraryStore.uniqueURL(for: "\(fileName).html", in: LibraryStore.shared.root)
        do {
            try Data(html.utf8).write(to: url)
            LibraryStore.shared.changed()
            await Dialogs.alert(title: "Saved", message: "\(url.lastPathComponent) is in your library.")
        } catch {
            await Dialogs.alert(title: "Could not save", message: error.localizedDescription)
        }
    }
}

struct TabGrid: View {
    @ObservedObject var browser: BrowserModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 16) {
                    ForEach(browser.tabs) { tab in
                        TabCard(browser: browser, tab: tab, isSelected: tab.id == browser.selectedID)
                    }
                }
                .padding(16)
            }
            .navigationTitle("Tabs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Menu {
                        Button("Reopen Closed Tab", systemImage: "arrow.uturn.backward") { browser.reopenClosed() }
                            .disabled(!browser.canReopen)
                        Button("Close All Tabs", systemImage: "xmark", role: .destructive) { browser.closeAll() }
                    } label: { Label("More", systemImage: "ellipsis.circle") }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        browser.newTab()
                        dismiss()
                    } label: { Label("New Tab", systemImage: "plus") }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .task { await browser.current?.takeSnapshot() }
    }
}

private struct TabCard: View {
    @ObservedObject var browser: BrowserModel
    @ObservedObject var tab: Tab
    var isSelected: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(tab.displayTitle.isEmpty ? "New Tab" : tab.displayTitle).font(.footnote).lineLimit(1)
                Spacer()
                Button { browser.close(tab) } label: { Image(systemName: "xmark").font(.caption.bold()).frame(width: 32, height: 32) }
                    .accessibilityLabel("Close \(tab.displayTitle)")
            }
            .padding(.leading, 10)
            Button {
                browser.select(tab)
                browser.sheet = nil
            } label: {
                Color(.secondarySystemBackground)
                    .frame(height: 190)
                    .overlay(alignment: .top) {
                        if let snapshot = tab.snapshot {
                            Image(uiImage: snapshot).resizable().scaledToFill()
                        } else {
                            Image(systemName: tab.isLocal ? "doc.richtext" : "globe").font(.largeTitle)
                                .foregroundStyle(.tertiary).padding(.top, 70)
                        }
                    }
                    .clipped()
            }
            .accessibilityLabel(tab.displayTitle)
        }
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10)
            .stroke(isSelected ? Color.accentColor : Color(.separator), lineWidth: isSelected ? 2.5 : 1))
    }
}

struct HistoryView: View {
    @ObservedObject var browser: BrowserModel
    var isSheet = false
    @State private var showsBookmarks = true
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var links: [PageLink] {
        let all = showsBookmarks ? browser.bookmarks : browser.history
        return query.isEmpty ? all : all.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.url.absoluteString.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        List {
            Picker("Show", selection: $showsBookmarks) {
                Text("Bookmarks").tag(true)
                Text("History").tag(false)
            }
            .pickerStyle(.segmented)
            .listRowSeparator(.hidden)
            if links.isEmpty {
                Text(showsBookmarks ? "Add pages from the ••• menu while viewing them." : "Pages you visit appear here.")
                    .foregroundStyle(.secondary)
            }
            ForEach(links) { link in
                Button {
                    if isSheet, let tab = browser.current {
                        tab.load(link.url)
                        dismiss()
                    } else {
                        browser.newTab(url: link.url, mode: AppSettings.shared.viewMode(for: link.url))
                    }
                } label: { PageLinkRow(link: link) }
                .tint(.primary)
                .swipeActions {
                    if showsBookmarks {
                        Button("Remove", role: .destructive) { browser.toggleBookmark(link.url, title: link.title) }
                    }
                }
            }
        }
        .listStyle(.plain)
        .searchable(text: $query)
        .navigationTitle(showsBookmarks ? "Bookmarks" : "History")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !showsBookmarks, !browser.history.isEmpty { Button("Clear") { browser.clearHistory() } }
            if isSheet { Button("Done") { dismiss() } }
        }
    }
}
