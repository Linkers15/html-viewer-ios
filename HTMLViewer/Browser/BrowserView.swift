import SwiftUI

struct BrowserView: View {
    @ObservedObject var browser: BrowserModel

    var body: some View {
        if let tab = browser.current {
            TabContent(browser: browser, tab: tab)
                .sheet(item: $browser.sheet) { sheet in
                    switch sheet {
                    case .menu: PageMenu(browser: browser, tab: browser.current ?? tab)
                    case .tabs: TabGrid(browser: browser)
                    case .devTools: DevToolsView(tab: browser.current ?? tab)
                    case .history: NavigationStack { HistoryView(browser: browser, isSheet: true) }
                    case .editor(let document): EditorView(document: document)
                    }
                }
        }
    }
}

private struct TabContent: View {
    @ObservedObject var browser: BrowserModel
    @ObservedObject var tab: Tab
    @ObservedObject private var settings = AppSettings.shared

    private var isFullscreen: Bool { tab.mode == .fullscreen }
    private var hidesSystemUI: Bool { isFullscreen && browser.isPresented }

    var body: some View {
        VStack(spacing: 0) {
            if !isFullscreen {
                TopBar(browser: browser, tab: tab).id(tab.id)
                if browser.tabs.count > 1 { TabStrip(browser: browser) }
                Divider()
            }
            WebContainer(webView: tab.webView, cornerHoldEnabled: isFullscreen, holdSeconds: settings.cornerHoldSeconds) {
                browser.sheet = .menu
            }
            .overlay { overlay }
            .overlay(alignment: .top) {
                if tab.isLoading, !isFullscreen {
                    ProgressView(value: tab.progress).progressViewStyle(.linear).frame(height: 2)
                }
            }
            .ignoresSafeArea(.container, edges: isFullscreen ? .all : .bottom)
        }
        // Web views move out of the keyboard's way by themselves.
        .ignoresSafeArea(.keyboard)
        .background(Color(.systemBackground).ignoresSafeArea())
        .statusBarHidden(hidesSystemUI)
        .persistentSystemOverlays(hidesSystemUI ? .hidden : .automatic)
        .defersSystemGestures(on: hidesSystemUI ? .top : [])
    }

    @ViewBuilder private var overlay: some View {
        if let error = tab.loadError {
            VStack(spacing: 16) {
                Text("This page did not load").font(.headline)
                Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Try Again") { tab.reload() }.buttonStyle(.borderedProminent)
                // Without a page there is still a way out of fullscreen.
                if isFullscreen { Button("Back to Library") { browser.quitCurrent() } }
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemBackground))
        } else if tab.url == nil {
            StartPage(browser: browser, tab: tab)
        }
    }
}

/// Shown in an empty tab.
private struct StartPage: View {
    @ObservedObject var browser: BrowserModel
    @ObservedObject var tab: Tab

    var body: some View {
        List {
            if !browser.bookmarks.isEmpty { section("Bookmarks", browser.bookmarks) }
            if !browser.history.isEmpty { section("Recent", Array(browser.history.prefix(8))) }
            Button("Open a file from the library") { browser.isPresented = false }
        }
        .listStyle(.insetGrouped)
    }

    private func section(_ title: String, _ links: [PageLink]) -> some View {
        Section(title) {
            ForEach(links) { link in
                Button { tab.load(link.url) } label: { PageLinkRow(link: link) }.tint(.primary)
            }
        }
    }
}

struct PageLinkRow: View {
    var link: PageLink

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(link.title).lineLimit(1)
            Text(SiteRegistry.shared.displayPath(for: link.url)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

private struct TopBar: View {
    @ObservedObject var browser: BrowserModel
    @ObservedObject var tab: Tab
    @State private var text = ""
    @FocusState private var isEditing: Bool

    var body: some View {
        HStack(spacing: 2) {
            if !isEditing {
                BarButton("Library", "folder") { browser.isPresented = false }
                BarButton("Back", "chevron.backward") { tab.webView?.goBack() }.disabled(!tab.canGoBack)
                BarButton("Forward", "chevron.forward") { tab.webView?.goForward() }.disabled(!tab.canGoForward)
            }
            addressField
            if isEditing {
                Button("Cancel") { isEditing = false }.padding(.horizontal, 8)
            } else {
                Button { browser.sheet = .tabs } label: {
                    Text("\(browser.tabs.count)")
                        .font(.footnote.bold().monospacedDigit())
                        .frame(minWidth: 22, minHeight: 22)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(lineWidth: 1.5))
                        .frame(width: 38, height: 44)
                }
                .accessibilityLabel("Tabs, \(browser.tabs.count) open")
                .accessibilityIdentifier("tabs")
                BarButton("Menu", "ellipsis.circle") { browser.sheet = .menu }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(.bar)
        .onAppear { text = tab.address }
        .onChange(of: tab.url) { _ in if !isEditing { text = tab.address } }
        .onChange(of: isEditing) { editing in
            text = editing && !tab.isLocal ? tab.url?.absoluteString ?? "" : tab.address
            if editing {
                DispatchQueue.main.async {
                    UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
                }
            }
        }
    }

    private var addressField: some View {
        HStack(spacing: 4) {
            if tab.networkBlocked, !isEditing {
                Image(systemName: "wifi.slash").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Network blocked")
            }
            TextField("Search or enter address", text: $text)
                .focused($isEditing)
                .keyboardType(.webSearch)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .font(.subheadline)
                .accessibilityIdentifier("address")
                .onSubmit {
                    if let url = AddressParser.url(from: text, engine: AppSettings.shared.searchEngine), text != tab.address {
                        tab.load(url)
                    }
                    isEditing = false
                }
            if !isEditing, tab.url != nil {
                Button {
                    if tab.isLoading { tab.webView?.stopLoading() } else { tab.reload() }
                } label: {
                    Image(systemName: tab.isLoading ? "xmark" : "arrow.clockwise").font(.footnote.bold()).frame(width: 30, height: 36)
                }
                .accessibilityLabel(tab.isLoading ? "Stop" : "Reload")
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 2)
        .frame(height: 36)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct BarButton: View {
    var label: String
    var icon: String
    var action: () -> Void

    init(_ label: String, _ icon: String, action: @escaping () -> Void) {
        self.label = label
        self.icon = icon
        self.action = action
    }

    var body: some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: 18)).frame(width: 36, height: 44) }
            .accessibilityLabel(label)
    }
}

private struct TabStrip: View {
    @ObservedObject var browser: BrowserModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 4) {
                    ForEach(browser.tabs) { tab in
                        StripItem(browser: browser, tab: tab, isSelected: tab.id == browser.selectedID).id(tab.id)
                    }
                    Button { browser.newTab() } label: { Image(systemName: "plus").frame(width: 36, height: 32) }
                        .accessibilityLabel("New tab")
                }
                .padding(.horizontal, 8)
            }
            .frame(height: 38)
            .background(.bar)
            .onChange(of: browser.selectedID) { id in withAnimation { proxy.scrollTo(id) } }
        }
    }
}

private struct StripItem: View {
    @ObservedObject var browser: BrowserModel
    @ObservedObject var tab: Tab
    var isSelected: Bool

    var body: some View {
        HStack(spacing: 2) {
            Button { browser.select(tab) } label: {
                Text(tab.displayTitle.isEmpty ? "New Tab" : tab.displayTitle)
                    .font(.footnote).lineLimit(1).padding(.leading, 10).frame(height: 32)
            }
            .tint(.primary)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            Button { browser.close(tab) } label: {
                Image(systemName: "xmark").font(.caption2.bold()).frame(width: 28, height: 32)
            }
            .tint(.secondary)
            .accessibilityLabel("Close \(tab.displayTitle)")
        }
        .frame(maxWidth: 170)
        .background(isSelected ? Color(.tertiarySystemFill) : .clear, in: RoundedRectangle(cornerRadius: 8))
    }
}
